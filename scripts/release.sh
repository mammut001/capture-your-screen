#!/usr/bin/env bash
# Build, sign, notarize and package a release, plus Sparkle's appcast.xml.
#
# Usage: scripts/release.sh            (version comes from MARKETING_VERSION)
#
# Before running: bump MARKETING_VERSION and CURRENT_PROJECT_VERSION in the
# Xcode project and helperVersion in capture-screen-helper/HelperRunner.swift.
# CURRENT_PROJECT_VERSION must grow every release (Sparkle compares it);
# convention: X.Y.Z -> X*10000 + Y*100 + Z (1.4.0 -> 10400).
#
# Needs: Developer ID Application cert, notarytool profile "cooldown-notary",
# Sparkle EdDSA private key in the keychain account "capture-your-screen".
#
# Output in build/rel/: the app zip, the helper binary, appcast.xml.
# Upload all three to the GitHub release; the app reads
# releases/latest/download/appcast.xml.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
REPO_SLUG="mammut001/capture-your-screen"
TEAM="Z5D5N7CU6L"
NOTARY_PROFILE="cooldown-notary"
SPARKLE_ACCOUNT="capture-your-screen"
OUT="$ROOT/build/rel"

rm -rf "$OUT" && mkdir -p "$OUT"
SIGN=(ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY="Developer ID Application"
      CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=$TEAM PROVISIONING_PROFILE_SPECIFIER=""
      ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)

echo "==> Building app"
xcodebuild -project capture-your-screen.xcodeproj -scheme capture-your-screen -configuration Release \
  -derivedDataPath "$OUT/dd" "${SIGN[@]}" build -quiet
echo "==> Building helper"
xcodebuild -project capture-your-screen.xcodeproj -target capture-screen-helper -configuration Release \
  SYMROOT="$OUT/h" "${SIGN[@]}" build -quiet

APP="$OUT/dd/Build/Products/Release/capture-your-screen.app"
HELPER="$OUT/h/Release/capture-screen-helper"
PLIST="$APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")"
[[ "$BUILD" =~ ^[0-9]+$ ]] || { echo "CFBundleVersion must be an integer: $BUILD" >&2; exit 1; }
echo "==> Version $VERSION ($BUILD)"

# Xcode leaves Sparkle's nested helpers with their upstream signature; notarization
# needs them re-signed with our Developer ID + timestamp (inside-out), then the app.
echo "==> Re-signing Sparkle"
IDENTITY="Developer ID Application: DONG PEI ($TEAM)"
SPK="$APP/Contents/Frameworks/Sparkle.framework"
ENT="$OUT/app.entitlements"
codesign -d --entitlements :- "$APP" > "$ENT" 2>/dev/null
CS=(codesign -f -s "$IDENTITY" -o runtime --timestamp)
"${CS[@]}" "$SPK/Versions/B/XPCServices/Installer.xpc"
"${CS[@]}" --preserve-metadata=entitlements "$SPK/Versions/B/XPCServices/Downloader.xpc"
"${CS[@]}" "$SPK/Versions/B/Autoupdate"
"${CS[@]}" "$SPK/Versions/B/Updater.app"
"${CS[@]}" "$SPK"
"${CS[@]}" --entitlements "$ENT" "$APP"
codesign --verify --deep --strict "$APP"

if codesign -d --entitlements - "$APP" 2>&1 | grep -q get-task-allow; then
  echo "get-task-allow entitlement present; refusing to notarize" >&2; exit 1
fi
"$HELPER" --self-test >/dev/null

ZIP="$OUT/capture-your-screen-$VERSION-macos.zip"
HELPER_OUT="$OUT/capture-screen-helper-$VERSION-macos"
cp "$HELPER" "$HELPER_OUT"

echo "==> Notarizing"
ditto -c -k --keepParent "$APP" "$ZIP"
ditto -c -k "$HELPER_OUT" "$OUT/helper.zip"
xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun notarytool submit "$OUT/helper.zip" --keychain-profile "$NOTARY_PROFILE" --wait
rm "$OUT/helper.zip"
xcrun stapler staple "$APP"
rm "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
spctl -a -vv "$APP"

echo "==> Writing appcast.xml"
SIGN_UPDATE="$(find "$OUT/dd/SourcePackages/artifacts" -path '*Sparkle/bin/sign_update' | head -1)"
[[ -x "$SIGN_UPDATE" ]] || { echo "sign_update not found" >&2; exit 1; }
ED_ATTRS="$("$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" "$ZIP")"
URL="https://github.com/$REPO_SLUG/releases/download/v$VERSION/$(basename "$ZIP")"
cat > "$OUT/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Capture Your Screen</title>
    <item>
      <title>Version $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>https://github.com/$REPO_SLUG/releases/tag/v$VERSION</sparkle:releaseNotesLink>
      <enclosure url="$URL" type="application/octet-stream" $ED_ATTRS />
    </item>
  </channel>
</rss>
XML
xmllint --noout "$OUT/appcast.xml"

echo "==> Done"
shasum -a 256 "$ZIP" "$HELPER_OUT"
echo "Upload: $ZIP $HELPER_OUT $OUT/appcast.xml"
