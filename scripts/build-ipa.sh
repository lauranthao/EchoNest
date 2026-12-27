#!/usr/bin/env bash
set -euo pipefail
# EchoNest unsigned IPA for self-signing. Run on macOS with Xcode + XcodeGen.
cd "$(dirname "$0")/../ios"
command -v xcodegen >/dev/null || { echo "xcodegen not found: brew install xcodegen"; exit 1; }
xcodegen generate
rm -rf build Payload EchoNest-0.1.0-build3.ipa
xcodebuild -project EchoNest.xcodeproj -scheme EchoNest -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
APP="build/Build/Products/Release-iphoneos/EchoNest.app"
test -d "$APP"
mkdir Payload
cp -R "$APP" Payload/
zip -qry EchoNest-0.1.0-build3.ipa Payload
rm -rf Payload
echo "IPA: ios/EchoNest-0.1.0-build3.ipa"
