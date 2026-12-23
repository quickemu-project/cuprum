#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
if [[ $(uname -s) != Darwin ]]; then
    echo 'Build Cuprum on macOS with Xcode, Python 3 and rustup.' >&2
    exit 1
fi

commit=$(git rev-parse HEAD)
[[ $commit == "${GITHUB_SHA:-$commit}" ]]
export MACOS_MIN=${MACOS_MIN:-13.0}
export RUSTUP_TOOLCHAIN=1.99.1
mesa=https://archive.mesa3d.org/mesa-25.0.7.tar.xz
digest=592272df3cf01e85e7db300c449df5061092574d099da275d19e97ef0510f8a6
upstream=https://github.com/nullmoth/nvidia-macos-driver
revision=87e524ab36f12d17c04626d6cf7fc3bde1cc63e4

mkdir -p build dist
work=$(mktemp -d "$PWD/build/inputs.XXXXXXXX")
export NVSRC="$work/nullmoth" MESA_TARBALL="$work/mesa.tar.xz" MESA_DIR="$work/mesa" CARGO_HOME="$work/cargo"
(cd vendor/nullmoth && shasum -a 256 -c SHA256SUMS)
curl --fail --location --retry 3 --output "$MESA_TARBALL" "$mesa"
printf '%s  %s\n' "$digest" "$MESA_TARBALL" | shasum -a 256 -c -
git init -q "$NVSRC"
git -C "$NVSRC" fetch --depth=1 "$upstream" "$revision"
git -C "$NVSRC" checkout -q --detach FETCH_HEAD
[[ $(git -C "$NVSRC" rev-parse HEAD) == "$revision" ]]
rustup toolchain install "$RUSTUP_TOOLCHAIN" --profile minimal --component rust-src
[[ $(rustc --version) == "rustc $RUSTUP_TOOLCHAIN "* ]]

{
    echo "Cuprum $commit for x86_64 macOS $MACOS_MIN"
    echo "$mesa $digest"
    echo "$upstream translator $revision"
    echo "$upstream headers 9b26f2568be635f99f492371d9d409112d43a1a7"
    sw_vers
    xcodebuild -version
    xcrun --sdk macosx --show-sdk-version
    xcrun clang --version
    rustc -vV
    cargo --version
    python3 --version
    shasum -a 256 mesa/patches/*.patch mesa/requirements.txt packaging/translator/*.patch "$NVSRC"/translator/{wrapper,translator}/Cargo.lock
    tail -n +1 vendor/nullmoth/SHA256SUMS
} >dist/manifest.txt

if [[ $MACOS_MIN != 10.14 ]]; then
    bash tools/build-kexts.sh
fi
bash mesa/build-mesa.sh
"$MESA_DIR/.venv/bin/pip" freeze >>dist/manifest.txt
shasum -a 256 "$MESA_DIR/include/vulkan/vulkan_core.h" >>dist/manifest.txt
bash tools/build-translator.sh
cmp "$NVSRC/translator/wrapper/Cargo.lock" build/translator-src/translator/wrapper/Cargo.lock
bash tools/build-metal.sh
bash tools/package.sh "$commit"
