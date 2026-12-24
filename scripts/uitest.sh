#!/bin/bash
# Runs build/UITest.app on a made-up repository in a temporary directory, never on a real one.
#   scripts/uitest.sh [en | zh-Hant] [directory for the pictures]
set -euo pipefail
cd "$(dirname "$0")/.."
language=${1:-en}
app=$PWD/build/UITest.app/Contents/MacOS/Magic
[[ -x $app ]] || { echo "Run scripts/build.sh uitest first." >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pictures=${2:-$work/pictures}
mkdir -p "$pictures"
pictures=$(cd "$pictures" && pwd)

# A run which was stopped leaves the plug-in enabled. The test has its own settings, those of Magic are not touched.
id=$(plutil -extract CFBundleIdentifier raw build/UITest.app/Contents/Info.plist)
[[ $id != "$(plutil -extract CFBundleIdentifier raw Resources/Info.plist)" ]] || { echo "The test must not use the settings of Magic." >&2; exit 1; }
defaults delete "$id" enabledPlugins 2>/dev/null || true

export GIT_ALLOW_PROTOCOL=file:http
# Never the keychain of whoever runs the test.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0=
scripts/demo-repo.py "$work"
scripts/test-server.py "$work" "$work/port" &
server=$!
trap 'kill "$server" 2>/dev/null; rm -rf "$work"' EXIT

# Off, as the test decides when to fetch. UITEST_ONLY=timer waits for the app to do it with the default setting.
fetch="-fetchMinutes 0"
[[ ${UITEST_ONLY:-} == timer ]] && fetch=
status=0
"$app" "$work/aurora" "$pictures" -AppleLanguages "($language)" -ApplePersistenceIgnoreState YES $fetch > "$work/log" 2>&1 &
pid=$!
( sleep 100; kill "$pid" 2>/dev/null ) &
watchdog=$!
wait "$pid" || status=$?
pkill -P "$watchdog" 2>/dev/null || true
wait "$watchdog" 2>/dev/null || true
grep -E "^(FAIL|note|language)" "$work/log" || true
grep -E "^UI test" "$work/log" || echo "UI test did not finish"
exit "$status"
