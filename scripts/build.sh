#!/bin/zsh
# Build Glance.app (arm64, optimized, stripped) into build/, optionally install.
#   scripts/build.sh            build only
#   scripts/build.sh install    build, copy to /Applications, register, make default viewer
set -euo pipefail
cd "${0:A:h}/.."
APP=build/Glance.app
rm -rf build && mkdir -p $APP/Contents/MacOS $APP/Contents/Resources build/Glance.iconset

swiftc -O -wmo -swift-version 5 -target arm64-apple-macos14.0 \
  Sources/*.swift -o $APP/Contents/MacOS/Glance
strip -x $APP/Contents/MacOS/Glance
cp Info.plist $APP/Contents/

swiftc -O scripts/icon.swift -o build/icon-gen
build/icon-gen build/Glance.iconset
iconutil -c icns build/Glance.iconset -o $APP/Contents/Resources/Glance.icns

# Optional stable signing identity so macOS remembers folder-access grants across rebuilds:
#   GLANCE_SIGN_ID=<identity or SHA-1>  GLANCE_KEYCHAIN=<path>  GLANCE_KEYCHAIN_PASSWORD=<pw>
# Without it the app is signed ad hoc, which works fine on the machine that built it.
if [[ -n ${GLANCE_SIGN_ID:-} ]]; then
  KC_ARGS=()
  if [[ -n ${GLANCE_KEYCHAIN:-} ]]; then
    [[ -n ${GLANCE_KEYCHAIN_PASSWORD:-} ]] && security unlock-keychain -p "$GLANCE_KEYCHAIN_PASSWORD" "$GLANCE_KEYCHAIN"
    KC_ARGS=(--keychain "$GLANCE_KEYCHAIN")
  fi
  codesign --force --options runtime "${KC_ARGS[@]}" -s "$GLANCE_SIGN_ID" $APP
else
  codesign --force -s - $APP
fi

du -sh $APP
if [[ ${1:-} == install ]]; then
  pkill -x Glance || true
  rm -rf /Applications/Glance.app
  cp -R $APP /Applications/
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Glance.app
  /Applications/Glance.app/Contents/MacOS/Glance --set-default
fi
