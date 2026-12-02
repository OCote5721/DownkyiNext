#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$project/../.." && pwd)"
temp="$root/tmp"
mkdir -p "$temp"
if ! LC_ALL=C /usr/bin/grep -q '^[ -~]*$' <<< "$temp"; then
    # Swift can fail when its temporary path contains non-ASCII characters.
    digest="$(printf '%s' "$temp" | /usr/bin/shasum -a 256)"
    short_path="/private/tmp/downkyi-swift-$UID-${digest:0:20}"
    if [[ ! -e "$short_path" && ! -L "$short_path" ]]; then
        ln -s "$temp" "$short_path" || [[ -L "$short_path" ]]
    fi
    if [[ ! -L "$short_path" || "$(readlink "$short_path")" != "$temp" ]]; then
        echo "无法使用 Swift 的临时目录别名 $short_path" >&2
        exit 1
    fi
    temp="$short_path"
fi
temp="$temp/mac-build"
mkdir -p "$temp/swift-tmp" "$temp/swift-cache"
export TMPDIR="$temp/swift-tmp"
export CLANG_MODULE_CACHE_PATH="$temp/swift-cache"

options=(
    --build-system native
    --package-path "$project"
    --scratch-path "$temp/swift-build"
    --cache-path "$temp/swift-cache"
    --config-path "$temp/swift-config"
    --security-path "$temp/swift-security"
    --disable-sandbox
)

if [[ "${1:-}" == "test" ]]; then
    cd "$root"
    swift test "${options[@]}"
    exit
fi

if [[ $# != 0 ]]; then
    echo "用法：$0 [test]" >&2
    exit 2
fi

swift build "${options[@]}" --configuration release --product DownKyiMac -Xswiftc -gnone
binary_dir="$(swift build "${options[@]}" --configuration release --show-bin-path)"
stage="$(mktemp -d "$temp/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/DownKyiNext.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$binary_dir/DownKyiMac" "$bundle/Contents/MacOS/DownKyiMac"
cp "$project/Info.plist" "$bundle/Contents/Info.plist"
cp "$project/Resources/DownKyi.icns" "$bundle/Contents/Resources/DownKyi.icns"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"

mkdir -p "$root/release"
destination="$root/release/DownKyiNext.app"
if [[ -e "$destination" ]]; then
    mv "$destination" "$stage/previous.app"
fi
if ! mv "$bundle" "$destination"; then
    if [[ -e "$stage/previous.app" ]]; then
        mv "$stage/previous.app" "$destination"
    fi
    exit 1
fi
echo "$destination"
