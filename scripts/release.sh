#!/bin/bash
# Makes build/Magic-<version>.zip for Apple silicon and Intel. The app finds and installs it once it is part of a GitHub release.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
tag=${1:-v$version}
[[ $tag == "v$version" ]] || { echo "The tag is $tag, but Resources/Info.plist has version $version." >&2; exit 1; }

app=build/Magic.app
rm -rf build/arch build/Magic-*.zip
mkdir -p build/arch
for arch in arm64 x86_64; do
    MAGIC_ARCH=$arch scripts/build.sh >/dev/null
    mv "$app/Contents/MacOS/Magic" "build/arch/$arch"
done
lipo -create build/arch/* -output "$app/Contents/MacOS/Magic"
rm -rf build/arch
codesign --force --sign - "$app" 2>/dev/null
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" "build/Magic-$version.zip"
echo "$PWD/build/Magic-$version.zip"
