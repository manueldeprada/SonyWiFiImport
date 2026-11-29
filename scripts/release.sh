#!/bin/zsh
# Archives Sony Wi-Fi Import, signs it with Developer ID, notarizes it and
# packages a zip and a disk image in dist/.
#
# Notarization uses the Apple account signed in to Xcode. To use a notarytool
# keychain profile instead, set NOTARY_PROFILE (see `xcrun notarytool store-credentials`).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)
NAME="Sony Wi-Fi Import"
WORK=build/release
ARCHIVE="$WORK/SonyWiFiImport.xcarchive"
rm -rf "$WORK"
mkdir -p "$WORK" dist

xcodegen generate
xcodebuild test -project SonyWiFiImport.xcodeproj -scheme SonyWiFiImport -derivedDataPath .build/xcode -allowProvisioningUpdates -quiet
xcodebuild archive -project SonyWiFiImport.xcodeproj -scheme SonyWiFiImport -configuration Release \
  -archivePath "$ARCHIVE" -derivedDataPath .build/xcode -allowProvisioningUpdates -quiet

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist scripts/ExportOptions.plist \
    -exportPath "$WORK/export" -allowProvisioningUpdates -quiet
  APP="$WORK/export/$NAME.app"
  ditto -c -k --keepParent "$APP" "$WORK/notarize.zip"
  xcrun notarytool submit "$WORK/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
else
  # Upload to Apple's notary service with the Xcode account, then wait for the stapled app.
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist scripts/ExportOptions-Notarize.plist \
    -exportPath "$WORK/upload" -allowProvisioningUpdates -quiet
  echo "Submitted for notarization; waiting for Apple…"
  for attempt in {1..60}; do
    if xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$WORK/export" -quiet 2>/dev/null; then
      break
    fi
    if (( attempt == 60 )); then
      echo "Notarization did not finish within 30 minutes." >&2
      exit 1
    fi
    /bin/sleep 30
  done
  APP="$WORK/export/$NAME.app"
fi

codesign --verify --deep --strict "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute "$APP"

ZIP="dist/SonyWiFiImport-$VERSION.zip"
DMG="dist/SonyWiFiImport-$VERSION.dmg"
rm -f "$ZIP" "$DMG"
ditto -c -k --keepParent "$APP" "$ZIP"
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
echo "Built $ZIP and $DMG"
