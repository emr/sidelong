#!/bin/bash
# Builds Sidelong.app into ./build. Pass --install to copy it to ~/Applications and launch it, or to
# /Applications if Sidelong is there, for every account of this Mac.
# RELEASE=1 makes the build for the Releases page, the only one that updates itself (docs/releasing.md).
# UNIVERSAL=1 builds for both Apple silicon and Intel, as RELEASE=1 does. Otherwise it's only for the kind of Mac you build on.
# SCRATCH is the folder the compiler works in, .build by default.
set -euo pipefail
cd "$(dirname "$0")"

NAME=Sidelong
VERSION=$(cat VERSION)
# Your own build settings, e.g. SIGN_IDENTITY="My Local Signing". Not in git.
# One on the command line comes first.
given=${SIGN_IDENTITY:-}
if [[ -f build.local.env ]]; then source build.local.env; fi
SIGN_IDENTITY=${given:-${SIGN_IDENTITY:-}}

UPDATES=
if [[ -n "${RELEASE:-}" ]]; then
  # The public half of the key that signs updates. The app refuses an update signed with any other.
  KEY=$(cat Resources/update-key.txt 2>/dev/null) || { echo "No Resources/update-key.txt: run scripts/update-key.sh first" >&2; exit 1; }
  UPDATES="<key>SUFeedURL</key><string>https://github.com/emr/sidelong/releases/latest/download/appcast.xml</string>
  <key>SUPublicEDKey</key><string>$KEY</string>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAllowsAutomaticUpdates</key><false/>"
fi

ARCHS=$(uname -m)
if [[ -n "${RELEASE:-}${UNIVERSAL:-}" ]]; then ARCHS="arm64 x86_64"; fi
SCRATCH=${SCRATCH:-.build}
# Both kinds at once, and so each in a folder of its own.
folder() { if [[ "$1" == "${ARCHS%% *}" ]]; then echo "$SCRATCH"; else echo "$SCRATCH/$1"; fi; }
# A new Sparkle is downloaded first, because two builds would get in each other's way.
if [[ "$ARCHS" == *" "* ]]; then swift package --scratch-path "$SCRATCH" resolve; fi
BUILDS=()
for arch in $ARCHS; do
  swift build -c release --arch "$arch" --scratch-path "$(folder "$arch")" &
  BUILDS+=($!)
done
failed=
for build in "${BUILDS[@]}"; do wait "$build" || failed=1; done
if [[ -n "$failed" ]]; then exit 1; fi
BINARIES=()
for arch in $ARCHS; do
  BIN=$(swift build -c release --arch "$arch" --scratch-path "$(folder "$arch")" --show-bin-path)
  BINARIES+=("$BIN/$NAME")
done
APP=build/$NAME.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/$NAME"
# Sparkle installs updates (App/Updater.swift). Its XPC services are only for sandboxed apps, its headers only for building.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
cp -R "$BIN/Sparkle.framework" "$SPARKLE"   # already for both
for part in XPCServices Headers PrivateHeaders Modules; do rm -rf "$SPARKLE/$part" "$SPARKLE/Versions/B/$part"; done
cp "$SCRATCH/artifacts/sparkle/Sparkle/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
cp Resources/LobeIcons-LICENSE.txt "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Sidelong</string>
  <key>CFBundleDisplayName</key><string>Sidelong</string>
  <key>CFBundleIdentifier</key><string>io.github.emr.sidelong</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Sidelong looks for the other computers of your desk and talks to its agent on them.</string>
  <key>NSBonjourServices</key><array><string>_sidelong._tcp</string><string>_sidelong-agent._tcp</string></array>
  $UPDATES
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>io.github.emr.sidelong</string>
      <!-- sidelong://<module id>/<path>, e.g. Deskflow's enter/exit commands; see App/URLRouter.swift -->
      <key>CFBundleURLSchemes</key><array><string>sidelong</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST
# A stable identity (SIGN_IDENTITY, a code signing certificate in your Keychain) keeps macOS permissions such as Input
# Monitoring across rebuilds; an ad-hoc signature changes with every build, so macOS treats each build as a new app.
SIGN=(--force --sign "${SIGN_IDENTITY:--}")
# What Apple asks for to notarize an app (scripts/notarize.sh): the hardened runtime and a timestamp.
if [[ "${SIGN_IDENTITY:-}" == "Developer ID Application"* ]]; then SIGN+=(--options runtime --timestamp); fi
# From the inside out: each signature covers what's in it.
for part in "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app" "$SPARKLE" "$APP"; do
  codesign "${SIGN[@]}" "$part"
done
codesign --verify --deep --strict "$APP"
lipo "$APP/Contents/MacOS/$NAME" -verify_arch $ARCHS
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  # In /Applications if Sidelong is there, else only for this account.
  TO=~/Applications
  if [[ -d /Applications/$NAME.app ]]; then TO=/Applications; fi
  mkdir -p "$TO"
  if [[ ! -w "$TO" || ( -e "$TO/$NAME.app" && ! -w "$TO/$NAME.app" ) ]]; then
    echo "Another account installed $TO/$NAME.app. Install from there." >&2; exit 1
  fi
  # Only this account's. In the others it restarts by itself (App/NewCopy.swift).
  pkill -U "$UID" -x $NAME 2>/dev/null || true
  # Wait (up to 5 s) for the old copy to exit; opening while it's still quitting fails with error -600.
  for _ in {1..25}; do pgrep -U "$UID" -x $NAME >/dev/null || break; sleep 0.2; done
  rm -rf "$TO/$NAME.app"
  cp -R "$APP" "$TO/"
  open "$TO/$NAME.app"
  echo "Installed to $TO/$NAME.app"
fi
