#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
variant=standard
identity=""
usage() {
    echo 'Usage: ./build.sh [--with-fan-boost] [--developer-id CERTIFICATE_SHA1]' >&2
    exit 2
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --with-fan-boost) variant=boost ;;
        --developer-id)
            [[ $# -ge 2 && "$2" =~ ^[0-9a-fA-F]{40}$ ]] || usage
            identity=$(printf '%s' "$2" | tr '[:lower:]' '[:upper:]')
            shift
            ;;
        *) usage ;;
    esac
    shift
done
out=build
if [[ -n "$identity" ]]; then
    if ! security find-identity -v -p codesigning | grep -F "$identity \"Developer ID Application: " >/dev/null; then
        echo "Requested Developer ID Application identity is unavailable in Keychain." >&2
        exit 1
    fi
    out="build/signed/$variant"
elif [[ "$variant" == boost ]]; then
    out=build/boost
fi
sign_component() {
    if [[ -n "$identity" ]]; then
        codesign --force --sign "$identity" --timestamp --options runtime --identifier "$1" "$2"
    else
        codesign --force --sign - --identifier "$1" "$2"
    fi
}
mkdir -p "$out"
# Start from an empty bundle. Never carry a helper or stale resource into a release.
stage=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -r -- "$stage"' EXIT
app="$stage/Hot Load.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Adapters"
cp Info.plist "$app/Contents/Info.plist"
mkdir -p "$stage/AppIcon.iconset"
swift Tools/Icon.swift "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
cp Docs/Adapters.md LICENSE Guide.txt PRIVACY.md SECURITY.md Registry/engines.json "$app/Contents/Resources/"
cp Adapters/{fleet,hotload,gpucoord,relay,lms_watch,mlx_stream}.py "$app/Contents/Resources/Adapters/"
flags=(-swift-version 5 -O -target arm64-apple-macosx14.0)
if [[ "$variant" == boost ]]; then
    helper="$app/Contents/MacOS/GPUFanBoost"
    swiftc "${flags[@]}" -D FAN_HELPER Sources/{Sensors,FanControl}.swift Helper/*.swift -o "$helper"
    # Sign first. The app pins the final bytes, including the secure timestamp.
    sign_component local.gpucoordinator.boost "$helper"
    digest="$(shasum -a 256 "$helper" | cut -d ' ' -f 1)"
    printf 'let helperDigest = "%s"\n' "$digest" > "$stage/HelperDigest.swift"
    flags+=(-D ENABLE_FAN_BOOST "$stage/HelperDigest.swift")
fi
swiftc "${flags[@]}" Sources/*.swift -o "$app/Contents/MacOS/GPUCoordinator"
sign_component local.gpucoordinator.app "$app"
codesign --verify --deep --strict "$app"
dest="$out/Hot Load.app"
if [[ -e "$dest" || -L "$dest" ]]; then mv "$dest" "$stage/previous.app"; fi
mv "$app" "$dest"
