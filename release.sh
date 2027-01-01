#!/bin/sh
# ./release.sh   Builds KronPal for download: signed, checked by Apple and packed as a disk image.
#                Publishes nothing. The result is in the build folder.
# Needs a "Developer ID Application" certificate, and once the sign-in for Apple's check:
#   xcrun notarytool store-credentials KronPal --apple-id <email> --team-id <team>
set -eu
cd "$(dirname "$0")"
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
team="${KRONPAL_TEAM:-67FJ7MHN2M}"
profile="${KRONPAL_NOTARY_PROFILE:-KronPal}"
identity="Developer ID Application"

fail() { echo "$1" >&2; exit 1; }
git diff --quiet HEAD || fail "Commit your changes first, so the release matches the code."

build="$PWD/build"
log="$build/release.log"
app="$build/KronPal.app"
rm -rf "$build"
mkdir -p "$build/image"

# Asks Apple to check a file and waits for the answer.
notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$profile" --wait >"$build/notary.txt" 2>&1 || true
  grep -q "status: Accepted" "$build/notary.txt" && return
  cat "$build/notary.txt" >&2
  fail "Apple did not accept $(basename "$1"). For the reasons: xcrun notarytool log <id> --keychain-profile $profile"
}

echo "Building…"
xcodebuild archive -project KronPal.xcodeproj -scheme KronPal -configuration Release \
  -destination "generic/platform=macOS" -archivePath "$build/KronPal.xcarchive" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$team" \
  ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp >"$log" 2>&1 ||
  fail "The build failed. Full log: $log"
ditto "$build/KronPal.xcarchive/Products/Applications/KronPal.app" "$app"
codesign --verify --deep --strict "$app"

echo "Apple is checking the app…"
ditto -c -k --keepParent "$app" "$build/KronPal.zip"
notarize "$build/KronPal.zip"
xcrun stapler staple -q "$app"

version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
image="$build/KronPal-$version.dmg"
ditto "$app" "$build/image/KronPal.app"
ln -s /Applications "$build/image/Applications"
hdiutil create -quiet -volname KronPal -srcfolder "$build/image" -format UDZO "$image"
codesign --sign "$identity" --timestamp "$image"

echo "Apple is checking the disk image…"
notarize "$image"
xcrun stapler staple -q "$image"

# What macOS does when someone opens the download.
spctl --assess --type execute "$app"
spctl --assess --type open --context context:primary-signature "$image"
rm -rf "$build/image" "$build/KronPal.zip" "$build/notary.txt"
echo "Ready: $image"
shasum -a 256 "$image"
