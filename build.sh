#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
output="$PWD/build"
archive="$output/NTFS-Finder-macOS-arm64.zip"
identity=${NTFSFINDER_SIGN_IDENTITY:--}
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --install ) ]]; then
    printf '%s\n' 'Usage: ./build.sh [--install]' >&2
    exit 2
fi

stage=$(/usr/bin/mktemp -d /tmp/ntfs-finder-build.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/NTFS Finder.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$output"
python3 Scripts/validate-localizations.py
/bin/bash Formatter/build-mkntfs.sh "$stage/mkntfs-build" "$bundle"
/bin/cp -RX Sources Formatter Info.plist "$stage/"

/usr/bin/xcrun --sdk macosx swiftc -swift-version 6 -O -warnings-as-errors \
    -target arm64-apple-macos27.0 -framework DiskArbitration -framework IOKit \
    "$stage/Sources/FormatTarget.swift" "$stage/Formatter/main.swift" -o "$bundle/Contents/MacOS/NTFSFormatHelper"
sign_options=(--timestamp=none)
if [[ "$identity" != - ]]; then sign_options=(--options runtime --timestamp); fi
sign() {
    /usr/bin/codesign --force --sign "$identity" "${sign_options[@]}" "$@"
}
requirement() {
    if [[ "$identity" == - ]]; then
        # Ad-hoc signatures have no signing identity. Pin the binary itself.
        local hash
        hash=$(/usr/bin/codesign -d --verbose=4 "$1" 2>&1 | /usr/bin/awk -F= '/^CDHash=/{print $2}')
        [[ "$hash" =~ ^[0-9a-f]{40}$ ]]
        printf 'cdhash H"%s"' "$hash"
    else
        # Xcode can re-sign nested executables on notarized export. A
        # Developer ID requirement ties them to the same team and identifiers.
        /usr/bin/codesign -d -r- "$1" 2>&1 | /usr/bin/sed -n 's/^designated => //p'
    fi
}

sign --identifier com.yokki-vans.ntfsfinder.format-helper "$bundle/Contents/MacOS/NTFSFormatHelper"
sign --identifier com.yokki-vans.ntfsfinder.mkntfs "$bundle/Contents/MacOS/mkntfs"
helper_requirement=$(requirement "$bundle/Contents/MacOS/NTFSFormatHelper")
mkntfs_requirement=$(requirement "$bundle/Contents/MacOS/mkntfs")
[[ -n "$helper_requirement" && -n "$mkntfs_requirement" ]]
/usr/bin/codesign --verify --strict -R="$helper_requirement" "$bundle/Contents/MacOS/NTFSFormatHelper"
/usr/bin/codesign --verify --strict -R="$mkntfs_requirement" "$bundle/Contents/MacOS/mkntfs"
python3 - "$helper_requirement" "$mkntfs_requirement" > "$stage/Sources/HelperRequirements.swift" <<'PY'
import json, sys
print('enum HelperRequirements {')
print('    static let formatter = ' + json.dumps(sys.argv[1]))
print('    static let mkntfs = ' + json.dumps(sys.argv[2]))
print('}')
PY

/usr/bin/xcrun --sdk macosx swiftc -swift-version 6 -O -warnings-as-errors \
    -target arm64-apple-macos27.0 \
    -framework AppKit -framework SwiftUI -framework DiskArbitration -framework IOKit -framework FSKit \
    "$stage"/Sources/*.swift -o "$bundle/Contents/MacOS/NTFSFinder"
/bin/cp "$stage/Info.plist" "$bundle/Contents/Info.plist"
/bin/cp -X LICENSE "$bundle/Contents/Resources/NTFS-Finder-LICENSE.txt"
python3 - "$bundle/Contents/Resources" <<'PY'
import json, shutil, sys
from pathlib import Path
resources = Path('Resources')
destination = Path(sys.argv[1])
for locale, language in json.loads((resources / 'locales.json').read_text()).items():
    shutil.copytree(resources / f'{language}.lproj', destination / f'{locale}.lproj')
PY
/usr/bin/xcrun --sdk macosx swift Scripts/make-icon.swift "$stage/NTFSFinder.iconset"
/usr/bin/iconutil -c icns "$stage/NTFSFinder.iconset" -o "$bundle/Contents/Resources/NTFSFinder.icns"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
/usr/bin/xattr -cr "$bundle"
sign "$bundle"
/usr/bin/codesign --verify --strict --deep "$bundle"

/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$bundle" "$stage/NTFS-Finder.zip"
/bin/mv -f "$stage/NTFS-Finder.zip" "$archive"
printf '%s\n' "$archive"

if [[ ${1:-} == --install ]]; then
    app='/Applications/NTFS Finder.app'
    if [[ -e "$app" ]]; then
        case $(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist") in
            com.yokki-vans.ntfsfinder|local.ntfsfinder.volumes) ;;
            *) printf '%s\n' "Another app exists at $app" >&2; exit 1 ;;
        esac
    fi
    /usr/bin/ditto --noextattr "$bundle" "$app"
    /usr/bin/codesign --verify --strict --deep "$app"
    printf '%s\n' "$app"
fi
