#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

src=build/translator-src
target=x86_64-apple-darwin
library=libnvmtl_translate.dylib

rm -rf "$src"
mkdir -p "$src"
git -C "$NVSRC" archive HEAD translator licenses/translator-rust-crates.txt | tar -xf - -C "$src"
for patch in packaging/translator/*.patch; do
    git apply --directory="$src" "$patch"
done

# Build std for the guest deployment target, not the runner's macOS release.
export MACOSX_DEPLOYMENT_TARGET=${MACOS_MIN:-13.0}
export CARGO_TARGET_DIR="$PWD/build/translator-target"
printf -v CARGO_ENCODED_RUSTFLAGS '%s\037%s\037%s' \
    "--remap-path-prefix=$HOME=/home" \
    "--remap-path-prefix=$CARGO_HOME=/cargo" \
    "--remap-path-prefix=$PWD/$src=/src"
export CARGO_ENCODED_RUSTFLAGS
RUSTC_BOOTSTRAP=1 cargo build --manifest-path "$src/translator/wrapper/Cargo.toml" \
    --target "$target" --release --locked -Z build-std=std,panic_abort

cp "$CARGO_TARGET_DIR/$target/release/$library" build/
install_name_tool -id "@rpath/$library" "build/$library"
codesign --force --sign - "build/$library"
