#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

minimum=${MACOS_MIN:-13.0}
case "$minimum" in
    10.15) era=1015 ;;
    11.* | 12.* | 13.* | 14.* | 15.* | 26.*) era=${minimum%%.*}00 ;;
    *)
        echo "Unsupported macOS kernel target: $minimum" >&2
        exit 1
        ;;
esac

sdk=$(xcrun --sdk macosx --show-sdk-path)
target=(-arch x86_64 -isysroot "$sdk" "-mmacosx-version-min=$minimum" -nostdlib)
kernel=(-mkernel -fno-common -fno-builtin -nostdinc -O2 -Wall -Wno-deprecated-declarations
    -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT
    -I"$sdk/System/Library/Frameworks/Kernel.framework/Headers" -Ikext)
if [[ $era == 1015 ]]; then
    kernel+=(-DCUPRUM_CATALINA)
fi

for name in CuprumGPU CuprumGPUFramebuffer CuprumGPUAccel; do
    src=kext/$name
    obj=build/obj/$name
    bundle=build/$name.kext
    mkdir -p "$obj" "$bundle/Contents/MacOS"
    plist=$bundle/Contents/Info.plist
    cp "$src/Info.plist" "$plist"
    flags=("${target[@]}" "${kernel[@]}" -I"$src")
    if [[ $name == CuprumGPUAccel ]]; then
        headers=vendor/nullmoth/kexts
        accel=$headers/NVRM/accel
        python3 tools/forward.py "$era" <"$accel/tahoe_fwd.h" >"$obj/CuprumForward.h"
        flags+=(-DNM_TAHOE -DNM_ERA="$era" -I"$obj" -I"$accel" -I"$accel/re"
            -I"$accel/iofam" -I"$headers/NVRMAGDC")
    elif [[ $name == CuprumGPUFramebuffer && $era == 1015 ]]; then
        plutil -replace IOKitPersonalities.CuprumGPUFramebufferAppleParavirt.IOClass \
            -string CuprumGPUFramebufferAMD "$plist"
    fi
    plutil -lint "$plist"

    objects=()
    for file in "$src"/*.cpp "$src"/*.c; do
        object=$obj/${file##*/}.o
        case "$file" in
            *.cpp) compiler=(clang++ -std=gnu++17 -fapple-kext -fno-rtti -fno-exceptions) ;;
            *.c) compiler=(clang -std=gnu11) ;;
        esac
        xcrun "${compiler[@]}" "${flags[@]}" -c "$file" -o "$object"
        objects+=("$object")
    done
    xcrun clang++ "${target[@]}" -Wl,-kext,-no_data_const "${objects[@]}" \
        -lkmod -lkmodc++ -lcc_kext -o "$bundle/Contents/MacOS/$name"
    codesign --force --sign - "$bundle"
    codesign --verify "$bundle"
done
