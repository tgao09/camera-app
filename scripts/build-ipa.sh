#!/usr/bin/env bash
# Builds an unsigned IPA for Sideloadly. Adapted from HorizonCamera's Scripts/build_unsigned.sh
# (MIT, (c) 2026 Eabusham2, commit ce39bdee44b21397c35e85f545d13683c083e519).
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/generate.sh
mkdir -p build/release
scripts/run-xcodebuild.sh build/logs/device.log -project ProCam.xcodeproj -scheme ProCam -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/DerivedData \
  -IDEBuildingContinueBuildingAfterErrors=YES \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" GIT_COMMIT="$(git rev-parse --short=7 HEAD)" build
app=build/DerivedData/Build/Products/Release-iphoneos/ProCam.app
# Agents read this log but can't download the file, so inspect it here.
plutil -p "$app/Info.plist"
lipo -info "$app/ProCam"
[ -f "$app/default.metallib" ] || echo "::warning::no compiled shaders in the app"
rm -rf build/package && mkdir -p build/package/Payload
ditto "$app" build/package/Payload/ProCam.app
rm -rf build/package/Payload/ProCam.app/_CodeSignature build/package/Payload/ProCam.app/embedded.mobileprovision
rm -f build/release/*
(cd build/package && zip -qry ../release/ProCam-unsigned.ipa Payload)
(cd build/DerivedData/Build/Products/Release-iphoneos && zip -qry "$OLDPWD/build/release/ProCam.dSYM.zip" ProCam.app.dSYM)
printf '{"commit":"%s","run":"%s","xcode":"%s"}\n' "$(git rev-parse HEAD)" "${GITHUB_RUN_NUMBER:-local}" \
  "$(xcodebuild -version | tr '\n' ' ')" > build/release/build-info.json
(cd build/release && shasum -a 256 ProCam-unsigned.ipa | tee ProCam-unsigned.ipa.sha256)
unzip -l build/release/ProCam-unsigned.ipa
