#!/bin/bash
# Build an ad-hoc signed ZIP in a NEW directory. Never install or publish it.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ $# -ne 1 || $1 != /* ]]; then
    printf 'Usage: %s /absolute/path/to/new-output-directory\n' "$0" >&2
    exit 2
fi
if [[ ! -f LICENSE || ! -s LICENSE ]]; then
    printf 'Missing or empty LICENSE\n' >&2
    exit 1
fi
out="$1"
mkdir "$out"
stage="$(mktemp -d "${TMPDIR:-/tmp}/surge-quota-build.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
plutil -lint Resources/Info.plist
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Resources/Info.plist)
arch=$(uname -m)
name="SurgeQuota-$version-$build-$arch"
binary=SurgeQuota
app="$stage/Surge Quota.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/AppIcon.iconset"
swift build -c release --scratch-path "$stage/build" --product "$binary"
bin=$(swift build -c release --scratch-path "$stage/build" --show-bin-path)
install -m 755 "$bin/$binary" "$app/Contents/MacOS/$binary"
# Drop linker debug records containing local source paths before signing the bundle.
executable="$app/Contents/MacOS/$binary"
if codesign --display "$executable" 2>/dev/null; then
    codesign --remove-signature "$executable"
fi
/usr/bin/strip -S "$executable"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
install -m 644 LICENSE "$app/Contents/Resources/LICENSE"
swift scripts/AppIcon.swift "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --deep "$app"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/$name.zip"
ditto -x -k "$stage/$name.zip" "$stage/verify"
codesign --verify --strict --deep "$stage/verify/Surge Quota.app"
cmp "$app/Contents/MacOS/$binary" "$stage/verify/Surge Quota.app/Contents/MacOS/$binary"
cmp LICENSE "$stage/verify/Surge Quota.app/Contents/Resources/LICENSE"
mv "$stage/$name.zip" "$out/"
cd "$out"
shasum -a 256 "$name.zip" >"$name.zip.sha256"
shasum -a 256 -c "$name.zip.sha256"
printf '%s\n' "$out/$name.zip"
