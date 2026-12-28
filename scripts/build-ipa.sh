#!/usr/bin/env bash
set -euo pipefail
# EchoNest unsigned IPA for self-signing. Run on macOS with Xcode + XcodeGen.
cd "$(dirname "$0")/../ios"
command -v xcodegen >/dev/null || { echo "xcodegen not found: brew install xcodegen"; exit 1; }
# Version/build come from project.yml only; never hard-code them here, or a
# version bump silently ships a mislabelled IPA.
parse_setting() {
  sed -n "s/^[[:space:]]*$1:[[:space:]]*\"\{0,1\}\([0-9][0-9.]*\)\"\{0,1\}.*/\1/p" project.yml | head -n 1
}
VERSION="$(parse_setting MARKETING_VERSION)"
BUILD="$(parse_setting CURRENT_PROJECT_VERSION)"
if [ -z "$VERSION" ] || [ -z "$BUILD" ]; then
  echo "PACKAGE_CHECK_FAILED project.yml version/build parse expected=non-empty actual=version='$VERSION' build='$BUILD'"
  exit 1
fi
IPA_NAME="EchoNest-$VERSION-build$BUILD.ipa"
echo "Building EchoNest $VERSION build $BUILD"
xcodegen generate
rm -rf build Payload "$IPA_NAME"
xcodebuild -project EchoNest.xcodeproj -scheme EchoNest -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
APP="build/Build/Products/Release-iphoneos/EchoNest.app"
test -d "$APP"
# Fail the build instead of shipping a broken package: the hand-written
# Info.plist must reach the app (version, launch screen, background audio)
# and the compiled icon must be present.
PLIST="$APP/Info.plist"
# Every assertion prints what it expected and what it got, so a failed
# package check never dies silently after BUILD SUCCEEDED.
check_eq() {
  local key="$1" expected="$2" actual
  actual="$(/usr/libexec/PlistBuddy -c "Print :$key" "$PLIST" 2>/dev/null || echo '<missing>')"
  if [ "$actual" != "$expected" ]; then
    echo "PACKAGE_CHECK_FAILED $key expected=$expected actual=$actual"
    exit 1
  fi
  echo "package check ok: $key=$actual"
}
check_contains() {
  local key="$1" needle="$2" actual
  actual="$(/usr/libexec/PlistBuddy -c "Print :$key" "$PLIST" 2>/dev/null || echo '<missing>')"
  if ! printf '%s' "$actual" | grep -q "$needle"; then
    echo "PACKAGE_CHECK_FAILED $key expected to contain=$needle actual=$actual"
    exit 1
  fi
  echo "package check ok: $key contains $needle"
}
check_exists() {
  local key="$1"
  if ! /usr/libexec/PlistBuddy -c "Print :$key" "$PLIST" >/dev/null 2>&1; then
    echo "PACKAGE_CHECK_FAILED $key expected=present actual=<missing>"
    exit 1
  fi
  echo "package check ok: $key present"
}
check_eq CFBundleShortVersionString "$VERSION"
check_eq CFBundleVersion "$BUILD"
check_eq CFBundleDisplayName "EchoNest"
check_exists UILaunchScreen
check_contains UIBackgroundModes audio
check_contains CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName AppIcon
check_eq NSAppTransportSecurity:NSAllowsArbitraryLoads "true"
check_exists NSLocalNetworkUsageDescription
if [ ! -f "$APP/PrivacyInfo.xcprivacy" ]; then
  echo "PACKAGE_CHECK_FAILED PrivacyInfo.xcprivacy expected=present actual=<missing>"
  exit 1
fi
echo "package check ok: PrivacyInfo.xcprivacy present"
if [ ! -f "$APP/Assets.car" ]; then
  echo "PACKAGE_CHECK_FAILED Assets.car expected=present actual=<missing>"
  exit 1
fi
echo "package check ok: Assets.car present"
if ! ls "$APP"/AppIcon*.png >/dev/null 2>&1; then
  echo "PACKAGE_CHECK_FAILED AppIcon*.png expected=present actual=<missing>"
  exit 1
fi
echo "package check ok: AppIcon*.png present"
echo "PACKAGE_OK version=$VERSION build=$BUILD icon=AppIcon launch=UILaunchScreen background=audio"
mkdir Payload
cp -R "$APP" Payload/
zip -qry "$IPA_NAME" Payload
rm -rf Payload
echo "IPA: ios/$IPA_NAME"
