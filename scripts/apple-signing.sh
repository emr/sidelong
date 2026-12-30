#!/bin/bash
# Lets the Release workflow sign Sidelong with your Apple Developer account and have Apple notarize it. Run it on the Mac of the
# repository's owner: it needs `gh`, signed in to their account, and asks in windows for the two things only they can get from
# Apple. Run it after scripts/update-key.sh, and again each year, because the certificate is valid for one.
#
# What's secret goes to the GitHub environment "release", which only tags v* can use and only after you approve the run, and to
# your login Keychain, so this Mac can sign too. It's never printed. If you stop halfway, run it again: it goes on with the same
# certificate request.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO=emr/sidelong
FOLDER=~/.sidelong-signing   # has the private key until it's in the Keychain
REQUEST=~/Downloads/Sidelong.certSigningRequest
OPENSSL=/usr/bin/openssl     # macOS's own: the Keychain can't read what newer ones write

# window <text> <button>: goes on once that button is pressed. The other one stops the script.
window() {
  osascript - "$1" "$2" >/dev/null 2>&1 <<'SCRIPT' || { echo "Stopped." >&2; exit 1; }
on run {theText, theButton}
  tell current application to activate
  display dialog theText with title "Sidelong" buttons {"Stop", theButton} default button 2 cancel button 1
end run
SCRIPT
}
# Print what was chosen or typed.
choose() {
  osascript - "$1" 2>/dev/null <<'SCRIPT'
on run {theText}
  tell current application to activate
  POSIX path of (choose file with prompt theText default location (path to downloads folder))
end run
SCRIPT
}
type_in() {
  osascript - "$1" 2>/dev/null <<'SCRIPT'
on run {theText}
  tell current application to activate
  text returned of (display dialog theText with title "Sidelong" default answer "" buttons {"Stop", "Continue"} default button 2 cancel button 1)
end run
SCRIPT
}
tell() {
  echo "$1" >&2
  osascript - "$1" >/dev/null 2>&1 <<'SCRIPT' || true
on run {theText}
  tell current application to activate
  display dialog theText with title "Sidelong" buttons {"OK"} default button 1
end run
SCRIPT
}
fail() { tell "$1"; exit 1; }

xcrun --find notarytool >/dev/null 2>&1 || fail "Install Xcode first."
ENVIRONMENT="repos/$REPO/environments/release"
RULES=$(gh api "$ENVIRONMENT/deployment-branch-policies" --jq '[.branch_policies[] | "\(.type) \(.name)"] | join(", ")') || fail "Sign in first: gh auth login"
APPROVAL=$(gh api "$ENVIRONMENT" --jq 'any(.protection_rules[]; .type == "required_reviewers")')
[[ "$RULES" == "tag v*" && "$APPROVAL" == true ]] || fail "The GitHub environment \"release\" isn't protected: run scripts/update-key.sh first."

umask 077
mkdir -p "$FOLDER"
if [[ ! -s "$FOLDER/request.pem" ]]; then
  "$OPENSSL" req -new -newkey rsa:2048 -nodes -sha256 -subj "/CN=Sidelong" -keyout "$FOLDER/key.pem" -out "$FOLDER/new.pem" 2>/dev/null
  mv "$FOLDER/new.pem" "$FOLDER/request.pem"
fi
cp "$FOLDER/request.pem" "$REQUEST"

window "This lets Sidelong's releases be signed with your Apple Developer account. It needs two things from Apple's website: a certificate and a key. Sign in there as the account's owner." "Start"

# Say what's wrong with the chosen file, or nothing.
certificate_problem() {
  "$OPENSSL" x509 -inform DER -in "$1" -out "$FOLDER/certificate.pem" 2>/dev/null || { echo "That isn't a certificate."; return; }
  "$OPENSSL" x509 -in "$FOLDER/certificate.pem" -noout -subject | grep -q "Developer ID Application" ||
    { echo "That isn't a \"Developer ID Application\" certificate."; return; }
  "$OPENSSL" x509 -in "$FOLDER/certificate.pem" -noout -issuer | grep -q "G2" ||
    { echo "That certificate is from Apple's old authority, which ends in February 2027. Make one with \"G2 Sub-CA\"."; return; }
  [[ "$("$OPENSSL" x509 -in "$FOLDER/certificate.pem" -noout -pubkey)" == "$("$OPENSSL" rsa -in "$FOLDER/key.pem" -pubout 2>/dev/null)" ]] ||
    echo "That certificate was made with another request. Make one with the Sidelong.certSigningRequest that's in your Downloads folder now."
}
key_problem() {
  grep -q "BEGIN PRIVATE KEY" "$1" 2>/dev/null || { echo "That isn't a key from App Store Connect."; return; }
  [[ "$(basename "$1")" =~ ^AuthKey_[A-Z0-9]+[^A-Z0-9].*p8$ ]] || echo "The file should still have the name Apple gave it, such as AuthKey_ABC123DEFG.p8."
}

open "https://developer.apple.com/account/resources/certificates/add"
problem=
while :; do
  window "${problem:+$problem

}1 of 2: the certificate

On Apple's page in your browser, choose \"Developer ID Application\" and, if it asks, \"G2 Sub-CA\". Upload Sidelong.certSigningRequest from your Downloads folder, and download the certificate. Then choose it here." "Choose Certificate…"
  certificate=$(choose "The certificate you downloaded, such as developerID_application.cer") || continue
  problem=$(certificate_problem "$certificate")
  [[ -n "$problem" ]] || break
done
# The certificate that Apple's own was signed with, because a runner may not have it.
curl -fsSL --proto '=https' https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer | "$OPENSSL" x509 -inform DER -out "$FOLDER/apple.pem" ||
  fail "Couldn't download Apple's own certificate. Try again later."

open "https://appstoreconnect.apple.com/access/integrations/api"
while :; do
  window "${problem:+$problem

}2 of 2: the key for notarizing

On Apple's page in your browser, choose Team Keys and generate a key with the role \"Developer\". If it says \"Request Access\" first, do that. Download the key: Apple only offers that once. Then choose it here." "Choose Key…"
  key=$(choose "The key you downloaded, such as AuthKey_ABC123DEFG.p8") || continue
  problem=$(key_problem "$key")
  [[ -z "$problem" ]] || continue
  KEY_ID=$(basename "$key"); KEY_ID=${KEY_ID#AuthKey_}; KEY_ID=${KEY_ID%%[^A-Z0-9]*}
  ISSUER_ID=$(type_in "Paste the Issuer ID. It's on the same page, above the list of keys.") || { echo "Stopped." >&2; exit 1; }
  ISSUER_ID=${ISSUER_ID//[[:space:]]/}
  [[ "$ISSUER_ID" =~ ^[0-9a-fA-F-]{36}$ ]] || { problem="That isn't an Issuer ID: it looks like 12345678-90ab-cdef-1234-567890abcdef."; continue; }
  # Asks Apple whether the key works, too.
  answer=$(xcrun notarytool store-credentials sidelong-notary --key "$key" --key-id "$KEY_ID" --issuer "$ISSUER_ID" 2>&1) && break
  problem="Apple didn't accept that key. Check that it's a team key and that the Issuer ID is right. A new key can take a few minutes to work. Apple said: $(tail -n 2 <<< "$answer")"
done

PASSWORD=$("$OPENSSL" rand -hex 24); export PASSWORD
"$OPENSSL" pkcs12 -export -inkey "$FOLDER/key.pem" -in "$FOLDER/certificate.pem" -certfile "$FOLDER/apple.pem" -name "Sidelong releases" \
  -passout env:PASSWORD -out "$FOLDER/certificate.p12"

secret() { gh secret set "$1" --repo "$REPO" --env release >/dev/null || fail "Couldn't store $1 at GitHub. Try again: it goes on with the same certificate."; }
base64 < "$FOLDER/certificate.p12" | secret DEVELOPER_ID_CERTIFICATE
printf %s "$PASSWORD" | secret DEVELOPER_ID_PASSWORD
secret NOTARY_KEY < "$key"
printf %s "$KEY_ID" | secret NOTARY_KEY_ID
printf %s "$ISSUER_ID" | secret NOTARY_ISSUER_ID

# Last, and it may be there already: a second run after one that stopped here has the same key.
if ! problem=$(security import "$FOLDER/certificate.p12" -k ~/Library/Keychains/login.keychain-db -P "$PASSWORD" -T /usr/bin/codesign 2>&1); then
  [[ "$problem" == *"already exists"* ]] || fail "Couldn't put the certificate into the Keychain: $problem"
fi

rm -rf "$FOLDER" "$REQUEST"
tell "Done. GitHub and your Keychain have both now, so you can delete the two downloaded files."
