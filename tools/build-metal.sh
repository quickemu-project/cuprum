#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."

# Use the ICD inside this bundle, not a loader from the application's environment.
mkdir -p build
export LC_ALL=C
awk '{
    while (match($0, /(^|[^[:alnum:]_])vk[A-Z][[:alnum:]]*[[:space:]]*\(/)) {
        name = substr($0, RSTART, RLENGTH)
        sub(/^[^v]/, "", name)
        sub(/[[:space:]]*\($/, "", name)
        print "CU_VK(" name ")"
        $0 = substr($0, RSTART + RLENGTH)
    }
}' metal/*.[hm] | sort -u >"build/CuprumVulkan.inc.$$"
mv "build/CuprumVulkan.inc.$$" build/CuprumVulkan.inc
if [[ ${1:-} == --headers ]]; then
    exit 0
fi

contents=build/CuprumMetal.bundle/Contents
resources=$contents/Resources
translator=build/translator-src
mkdir -p "$contents/MacOS" "$resources"
xcrun clang -arch x86_64 -mmacosx-version-min="${MACOS_MIN:-13.0}" -O2 -fobjc-arc -fblocks \
    -Wall -Wno-protocol -Wno-incomplete-implementation -Wno-objc-protocol-property-synthesis \
    -Ibuild -Ikext -Ivendor/nullmoth/plugin -I"${MESA_DIR:?}/include" \
    -bundle metal/*.m -framework Foundation -framework Metal -framework IOSurface -framework IOKit \
    -o "$contents/MacOS/CuprumMetal"
cp metal/Info.plist "$contents/"
cp build/libnvmtl_translate.dylib build/libvulkan_virtio.dylib "$resources/"
cp "$translator/translator/LICENSE" "$resources/libnvmtl_translate.LICENSE"
cp "$translator/translator/COPYING" "$resources/libnvmtl_translate.COPYING"
cp "$translator/licenses/translator-rust-crates.txt" packaging/translator/NOTICE metal/warm.txt "$resources/"
for library in "$resources"/*.dylib; do
    codesign --force --sign - "$library"
done
codesign --force --sign - build/CuprumMetal.bundle
codesign --verify --deep --strict build/CuprumMetal.bundle
