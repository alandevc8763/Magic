#!/bin/bash
# Builds Magic and installs it, from this folder or, when piped into bash, from GitHub.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: install.sh [--lang en|zh-Hant|system] [--prefix DIRECTORY]

  --lang    Language of the app. A new installation is in English; an update
            keeps the language you chose. "system" follows the language of macOS.
  --prefix  Where to put Magic.app. Default: /Applications, or ~/Applications
            if you may not write there.
EOF
}
fail() { echo "Error: $*" >&2; exit 1; }

bundle_id=app.magic.mac
repository=https://github.com/alandevc8763/Magic.git
language=""
prefix=""
while (($#)); do
    case $1 in
    --lang) language=${2:-}; shift 2 || fail "--lang needs a value" ;;
    --prefix) prefix=${2:-}; [[ -n $prefix ]] || fail "--prefix needs a directory"; shift 2 ;;
    -h | --help) usage; exit ;;
    *) usage >&2; fail "unknown option $1" ;;
    esac
    [[ -z $language || $language == en || $language == zh-Hant || $language == system ]] || fail "unknown language $language"
done

[[ $(uname) == Darwin ]] || fail "Magic runs on macOS only."
(($(sw_vers -productVersion | cut -d. -f1) >= 14)) || fail "Magic needs macOS 14 or newer."
xcrun --find swiftc >/dev/null 2>&1 || fail "The Command Line Tools are missing. Install them with: xcode-select --install"

if [[ -z $prefix ]]; then
    prefix=/Applications
    [[ -w $prefix ]] || prefix=$HOME/Applications
fi
mkdir -p "$prefix"
prefix=$(cd "$prefix" && pwd)
target=$prefix/Magic.app
if [[ -e $target ]]; then
    [[ $(defaults read "$target/Contents/Info" CFBundleIdentifier 2>/dev/null) == "$bundle_id" ]] \
        || fail "$target is a different app. Choose another place with --prefix."
    if pgrep -f "^$target/Contents/MacOS/Magic" >/dev/null; then fail "Magic is running. Quit it and try again."; fi
fi

source=$(cd "$(dirname "${BASH_SOURCE[0]:-/}")" && pwd)
if [[ ! -f $source/scripts/build.sh ]]; then
    source=$(mktemp -d)
    trap 'rm -rf "$source"' EXIT
    echo "Downloading Magic…"
    git clone -q --depth 1 "$repository" "$source"
fi

echo "Building Magic…"
built=$("$source/scripts/build.sh")

# The new app is complete before the old one goes away.
staged=$prefix/.Magic.app.new
rm -rf "$staged"
ditto "$built" "$staged"
rm -rf "$target"
mv "$staged" "$target"

if [[ $language == system ]]; then
    defaults delete "$bundle_id" AppleLanguages 2>/dev/null || true
elif [[ -n $language ]]; then
    defaults write "$bundle_id" AppleLanguages -array "$language"
elif ! defaults read "$bundle_id" installed >/dev/null 2>&1; then
    defaults write "$bundle_id" AppleLanguages -array en
fi
defaults write "$bundle_id" installed -bool true

echo "Installed $target"
echo "Change the language any time in Magic > Settings > General."
