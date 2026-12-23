#!/bin/bash
# Lets an old version of the app update itself from a made-up release, both by relaunching and by quitting.
# Run "scripts/build.sh uitest" first.
#   scripts/updatetest.sh [directory for the pictures] [directory to install into]
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -d build/UITest.app ]] || { echo "Run scripts/build.sh uitest first." >&2; exit 1; }
work=$(cd "$(mktemp -d)" && pwd -P)
folder=${2:-$work/Applications}
app="$folder/Magic Update Test.app"
[[ ! -e $app ]] || { echo "$app exists already." >&2; exit 1; }
pictures=${1:-$work/pictures}
id=app.magic.mac.uitest
finish() { pkill -f "^$app/Contents/MacOS/Magic" || true; rm -rf "$work" "$app"; defaults delete $id 2>/dev/null || true; }
trap finish EXIT
mkdir -p "$folder" "$pictures" "$work/new"
scripts/demo-repo.py "$work/demo"

make_app() { # path, version
    ditto build/UITest.app "$1"
    plutil -replace CFBundleShortVersionString -string "$2" "$1/Contents/Info.plist"
    codesign --force --sign - "$1" 2>/dev/null
}
installed() { plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"; }
make_app "$work/new/Magic.app" 99.0.0
ditto -c -k --keepParent "$work/new/Magic.app" "$work/Magic.zip"
cat > "$work/feed.json" <<EOF
{"tag_name": "v99.0.0", "html_url": "https://example.com", "assets": [{"name": "Magic.zip",
 "browser_download_url": "file://$work/Magic.zip", "digest": "sha256:$(shasum -a 256 "$work/Magic.zip" | cut -d' ' -f1)"}]}
EOF

for way in relaunch quit; do
    defaults delete $id 2>/dev/null || true
    rm -rf "$app"
    make_app "$app" 0.0.1
    MAGIC_UPDATE_FEED=file://$work/feed.json "$app/Contents/MacOS/Magic" "$work/demo/aurora" "$pictures" update $way > "$work/log" 2>&1 &
    pid=$!
    ( sleep 40; kill $pid 2>/dev/null ) >/dev/null 2>&1 &
    watchdog=$!
    wait $pid || true
    pkill -P $watchdog 2>/dev/null || true
    grep FAIL "$work/log" && exit 1
    grep -q relaunching "$work/log" || { echo "FAIL $way: did not get to the update"; cat "$work/log"; exit 1; }
    [[ $(installed) == 99.0.0 ]] || { echo "FAIL $way: version $(installed) is installed"; cat "$work/log"; exit 1; }
    codesign --verify --deep --strict "$app"
    reopened=""
    for i in $(seq 40); do
        reopened=$(defaults read $id reopened 2>/dev/null || true)
        [[ -n $reopened ]] && break
        [[ $way == quit ]] && (( i > 12 )) && break
        sleep 0.25
    done
    if [[ $way == relaunch ]]; then
        [[ $reopened == */aurora ]] || { echo "FAIL the project is not open after the relaunch"; exit 1; }
    else
        [[ -z $reopened ]] || { echo "FAIL quitting opened the app again"; exit 1; }
    fi
    pkill -f "^$app/Contents/MacOS/Magic" || true
    echo "ok   update by $way"
done
echo "Update test passed"
