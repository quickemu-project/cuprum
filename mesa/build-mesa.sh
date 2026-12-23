#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

: "${MESA_DIR:?Expected a new directory for Mesa}"
: "${MESA_TARBALL:?Expected the verified Mesa archive}"
mkdir "$MESA_DIR"
tar -xf "$MESA_TARBALL" --strip-components=1 -C "$MESA_DIR"
[[ $(<"$MESA_DIR/VERSION") == 25.0.7 ]]
GIT_CEILING_DIRECTORIES=$(dirname "$MESA_DIR") git -C "$MESA_DIR" apply "$PWD"/mesa/patches/*.patch

python3 -m venv "$MESA_DIR/.venv"
export PATH="$MESA_DIR/.venv/bin:$PATH"
python3 -m pip install -r mesa/requirements.txt

cross="$MESA_DIR/darwin.ini"
sdk=$(xcrun --sdk macosx --show-sdk-path)
cat >"$cross" <<EOF
[host_machine]
cpu_family = 'x86_64'
cpu = 'x86_64'
system = 'darwin'
kernel = 'xnu'
subsystem = 'macos'
endian = 'little'

[constants]
target = ['-arch', 'x86_64', '-isysroot', '$sdk', '-mmacosx-version-min=${MACOS_MIN:-13.0}']

[binaries]
c = ['clang'] + target
objc = ['clang'] + target
cpp = ['clang++'] + target
ar = 'ar'
strip = 'strip'
EOF

out="$MESA_DIR/out"
optional="$MESA_DIR/src/virtio/vulkan/vn_optional.s"
library="$out/src/virtio/vulkan/libvulkan_virtio.dylib"
touch "$optional"
meson setup "$out" "$MESA_DIR" --cross-file "$cross" --buildtype release \
    -Dplatforms= -Dgallium-drivers= -Dvulkan-drivers=virtio \
    -Dopengl=false -Dshared-glapi=disabled -Dgles1=disabled -Dgles2=disabled \
    -Dgbm=disabled -Degl=disabled -Dglx=disabled -Dllvm=disabled \
    -Dexpat=disabled -Dzstd=disabled -Dlibunwind=disabled -Dvalgrind=disabled
meson compile -C "$out" vulkan_virtio

# Vulkan tables expect absent weak entry points to be NULL. Resolve them
# once at link time instead of making dyld search every client process.
nm -um "$library" | awk '
    /\(undefined\) weak external/ && /dynamically looked up/ {
        printf ".private_extern %s\n%s = 0\n", $4, $4
    }' >"$optional"
if [[ -s $optional ]]; then
    meson compile -C "$out" vulkan_virtio
fi
nm -um "$library" | awk '/\(undefined\)/ && !/\(from / {print; failed = 1} END {exit failed}'

mkdir -p build
cp "$library" build/
codesign --force --sign - build/libvulkan_virtio.dylib
