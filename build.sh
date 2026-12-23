#!/bin/bash
# Builds Sidelong.app into ./build. Pass --install to copy it to ~/Applications and launch it.
set -euo pipefail
cd "$(dirname "$0")"

NAME=Sidelong
VERSION=$(cat VERSION)
# Your own build settings, e.g. SIGN_IDENTITY="My Local Signing". Not in git.
if [[ -f build.local.env ]]; then source build.local.env; fi

swift build -c release
APP=build/$NAME.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp .build/release/$NAME "$APP/Contents/MacOS/"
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
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x $NAME 2>/dev/null || true
  # Wait (up to 5 s) for the old copy to exit; opening while it's still quitting fails with error -600.
  for _ in {1..25}; do pgrep -x $NAME >/dev/null || break; sleep 0.2; done
  rm -rf ~/Applications/$NAME.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/$NAME.app
  echo "Installed to ~/Applications/$NAME.app"
fi
