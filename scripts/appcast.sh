#!/bin/bash
# Signs the zip of a release build and writes build/appcast.xml, the feed in which installed copies find it.
# Usage: SPARKLE_PRIVATE_KEY=… scripts/appcast.sh <zip> <URL the zip will be downloaded from>
set -euo pipefail
ZIP=$1 URL=$2
cd "$(dirname "$0")/.."

info() { /usr/libexec/PlistBuddy -c "Print :$1" build/Sidelong.app/Contents/Info.plist; }
VERSION=$(info CFBundleShortVersionString)

# On an error this tool can print the key, so its output only goes to the variable.
SIGNATURE=$(printf '%s\n' "$SPARKLE_PRIVATE_KEY" | .build/artifacts/sparkle/Sparkle/bin/sign_update -p --ed-key-file - "$ZIP" 2>/dev/null) \
  || { echo "Couldn't sign $ZIP: is SPARKLE_PRIVATE_KEY the key that scripts/update-key.sh made?" >&2; exit 1; }
# With the public key that's in the app: if they don't belong together, no installed copy would accept the update.
swift scripts/verify-update.swift "$ZIP" "$SIGNATURE" "$(info SUPublicEDKey)"

cat > build/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Sidelong</title>
    <item>
      <title>$VERSION</title>
      <link>https://github.com/emr/sidelong/releases/tag/v$VERSION</link>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$(info CFBundleVersion)</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(info LSMinimumSystemVersion)</sparkle:minimumSystemVersion>
      <enclosure url="$URL" length="$(stat -f %z "$ZIP")" type="application/octet-stream" sparkle:edSignature="$SIGNATURE"/>
    </item>
  </channel>
</rss>
XML
echo "Wrote build/appcast.xml for $VERSION"
