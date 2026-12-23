#!/bin/bash
# Builds with swiftc directly: SwiftPM needs a full Xcode, this needs the Command Line Tools only.
#   scripts/build.sh          build/Magic.app
#   scripts/build.sh check    build/CoreTests, the tests of the core
#   scripts/build.sh uitest   build/UITest.app, see scripts/uitest.sh
#   scripts/build.sh strings  build/strings, the localizable strings the compiler finds in the sources
set -euo pipefail
cd "$(dirname "$0")/.."
target=${1:-app}
modules=build/modules
flags=(-swift-version 5 -O -target "${MAGIC_ARCH:-$(uname -m)}-apple-macos14.0")
if [[ $target == strings ]]; then
    modules=build/strings
    rm -rf "$modules"
    flags+=(-Onone -emit-localized-strings -emit-localized-strings-path "$modules")
fi
mkdir -p "$modules"

swiftc "${flags[@]}" -parse-as-library -module-name GitCore -emit-module -emit-module-path "$modules/GitCore.swiftmodule" \
    -emit-library -static -o "$modules/libGitCore.a" Sources/GitCore/*.swift
link=(-I "$modules" -L "$modules" -lGitCore)

case $target in
check)
    swiftc "${flags[@]}" "${link[@]}" -o build/CoreTests Tests/CoreTests.swift
    exit ;;
strings)
    swiftc "${flags[@]}" "${link[@]}" -parse-as-library -module-name Magic -o "$modules/Magic" Sources/Magic/*/*.swift
    exit ;;
esac

app=build/Magic.app
sources=(Sources/Magic/*/*.swift)
if [[ $target == uitest ]]; then
    app=build/UITest.app
    flags+=(-D UITEST)
    sources+=(Tests/UITest.swift)
fi
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp -R Resources/*.lproj Resources/AppIcon.icns "$app/Contents/Resources/"
swiftc "${flags[@]}" "${link[@]}" -parse-as-library -module-name Magic -o "$app/Contents/MacOS/Magic" "${sources[@]}"
# Its own settings, so that a test never touches those of the app.
[[ $target == uitest ]] && plutil -replace CFBundleIdentifier -string app.magic.mac.uitest "$app/Contents/Info.plist"
codesign --force --sign - "$app" 2>/dev/null
echo "$PWD/$app"
