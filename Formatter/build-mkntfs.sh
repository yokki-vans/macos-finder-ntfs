#!/bin/bash
set -euo pipefail

work=$1
bundle=$2
version=2026.7.7
source="ntfs-3g_ntfsprogs-$version.tgz"
digest=d67b769025d32860549d35c2147e45024d172f81c540d750390ce3602c059dab

mkdir -p "$work" "$bundle/Contents/Resources"
cd "$work"
/usr/bin/curl -fsSL --retry 2 "https://download.tuxera.com/opensource/$source" -o "$source"
printf '%s  %s\n' "$digest" "$source" | /usr/bin/shasum -a 256 -c
/usr/bin/tar -xzf "$source"
cd "ntfs-3g-$version"

sdk=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)
export CC="$(/usr/bin/xcrun --sdk macosx --find clang)"
export CFLAGS="-O2 -arch arm64 -isysroot $sdk -mmacosx-version-min=27.0"
export LDFLAGS="-arch arm64 -isysroot $sdk -mmacosx-version-min=27.0"
export ac_cv_header_libintl_h=no
if ! command -v pkg-config >/dev/null 2>&1; then
    cat > "$work/pkg-config" <<'SHIM'
#!/bin/sh
case "$1" in
    --version) echo 1.0 ;;
    --atleast-pkgconfig-version) exit 0 ;;
    *) exit 1 ;;
esac
SHIM
    chmod +x "$work/pkg-config"
    export PKG_CONFIG="$work/pkg-config"
fi
if ! /bin/bash ./configure --disable-ntfs-3g --enable-ntfsprogs --disable-shared --enable-static \
    --disable-nfconv --disable-ldconfig --disable-plugins --disable-posix-acls \
    --disable-xattr-mappings --with-uuid --without-hd > "$work/configure.log" 2>&1; then
    tail -60 "$work/configure.log" >&2
    exit 1
fi

jobs=$(/usr/sbin/sysctl -n hw.ncpu)
if ! (make -j"$jobs" -C libntfs-3g && make -j"$jobs" -C ntfsprogs mkntfs) > "$work/make.log" 2>&1; then
    tail -60 "$work/make.log" >&2
    exit 1
fi
/usr/bin/install -m 755 ntfsprogs/mkntfs "$bundle/Contents/MacOS/mkntfs"
/bin/cp "$work/$source" "$bundle/Contents/Resources/$source"
if [[ -f COPYING ]]; then /bin/cp COPYING "$bundle/Contents/Resources/NTFS-3G-LICENSE.txt"; fi
