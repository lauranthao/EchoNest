#!/usr/bin/env bash
set -euo pipefail
# EchoNest unsigned IPA for self-signing. Run on macOS with Xcode + XcodeGen.
cd "$(dirname "$0")/../ios"
command -v xcodegen >/dev/null || { echo "xcodegen not found: brew install xcodegen"; exit 1; }
xcodegen generate
rm -rf build Payload EchoNest-0.1.0-build10.ipa
xcodebuild -project EchoNest.xcodeproj -scheme EchoNest -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
APP="build/Build/Products/Release-iphoneos/EchoNest.app"
test -d "$APP"
# Fail the build instead of shipping a broken package: the hand-written
# Info.plist must reach the app (version, launch screen, background audio)
# and the compiled icon must be present.
PLIST="$APP/Info.plist"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")" = "0.1.0" ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")" = "7" ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$PLIST")" = "EchoNest" ]
/usr/libexec/PlistBuddy -c 'Print :UILaunchScreen' "$PLIST" >/dev/null
/usr/libexec/PlistBuddy -c 'Print :UIBackgroundModes' "$PLIST" | grep -q audio
/usr/libexec/PlistBuddy -c 'Print :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName' "$PLIST" | grep -q AppIcon
test -f "$APP/Assets.car"
ls "$APP"/AppIcon*.png >/dev/null
echo "PACKAGE_OK version=0.1.0 build=10 icon=AppIcon launch=UILaunchScreen background=audio"
mkdir Payload
cp -R "$APP" Payload/
zip -qry EchoNest-0.1.0-build10.ipa Payload
rm -rf Payload
echo "IPA: ios/EchoNest-0.1.0-build10.ipa"
