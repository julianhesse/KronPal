#!/bin/sh
# ./test.sh      Quick tests, no windows. Enough for most changes.
# ./test.sh iphone  The iPhone app, in a simulator.
# ./test.sh all  Also clicks, drags and scrolls in real windows. Leave the Mac alone meanwhile,
#                and unlocked. Tests that scroll up and down or glide are skipped otherwise.
cd "$(dirname "$0")" || exit 1
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
destination="platform=macOS"
case "$1" in
  "") scheme="KronPal"; awake="" ;;
  # Animations pause while the display is off, so keep it on.
  all) scheme="KronPal All Tests"; awake="caffeinate -d" ;;
  iphone) scheme="KronPal iPhone"; awake=""; destination="platform=iOS Simulator,name=${2:-iPhone 18 Pro}" ;;
  *) echo "Usage: ./test.sh [all | iphone [simulator]]"; exit 2 ;;
esac
log=$(mktemp)
$awake xcodebuild test -project KronPal.xcodeproj -scheme "$scheme" -destination "$destination" >"$log" 2>&1
status=$?
grep -E "\.swift:[0-9]+(:[0-9]+)?: error:|xcodebuild: error" "$log" | sort -u
grep -E "Executed [0-9]+ test" "$log" | tail -1
if [ $status -eq 0 ]; then echo "Passed"; rm "$log"; else echo "Failed. Full log: $log"; fi
exit $status
