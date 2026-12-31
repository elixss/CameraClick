#!/bin/zsh
# build.sh - builds, signs and packs the app with both slices into out/CameraClick.app
#   TEAM=<team id> BID=<bundle id> ./build.sh       SELFTEST=1: with the loopback self test (launch argument "selftest")
cd "$(dirname "$0")"; source tools/sdk.sh; xcodegen generate -q || exit 1
set -o pipefail; DEFS='$(inherited)'; [ -n "$SELFTEST" ] && DEFS="$DEFS CC_SELFTEST=1"
xcodebuild -project CameraClick.xcodeproj -scheme CameraClick -configuration Debug -sdk iphoneos -derivedDataPath build \
  PRODUCT_BUNDLE_IDENTIFIER=${BID:-io.github.elixss.cameraclick} ARCHS=arm64e ONLY_ACTIVE_ARCH=NO ENABLE_DEBUG_DYLIB=NO "GCC_PREPROCESSOR_DEFINITIONS=$DEFS" \
  DEVELOPMENT_TEAM=${TEAM:?set TEAM to your Apple developer team id} -allowProvisioningUpdates build 2>&1 | grep -E " error:|error: |BUILD (SUCCEEDED|FAILED)" || exit 1
tools/make_fat.sh build/Build/Products/Debug-iphoneos/CameraClick.app out
otool -f out/CameraClick.app/CameraClick | grep -q 'cpusubtype 12' || { echo "the arm64e.x1 slice is missing: this would panic an iPhone Duo"; exit 1; }
