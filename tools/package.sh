#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

commit=${1:?missing source revision}
stage=$(mktemp -d "$PWD/build/package.XXXXXXXX")
kit=$stage/Cuprum-graphics
payload=$kit/payload
mkdir -p "$payload/GPUBundles" "$kit/licenses" "$kit/diagnostics"
cp LICENSE "$kit/"
cp mesa/LICENSE "$kit/licenses/Venus.txt"
cp "$MESA_DIR/docs/license.rst" "$kit/licenses/Mesa.rst"
cp packaging/NOTICE "$kit/"
echo "$commit" >"$kit/COMMIT"
echo "$MACOS_MIN" >"$kit/deployment-target"
cp -R build/CuprumMetal.bundle "$payload/GPUBundles/"

compile() {
    xcrun clang -arch x86_64 "-mmacosx-version-min=$MACOS_MIN" -O2 -Wall -fobjc-arc \
        -framework Foundation -framework IOKit -framework Metal "$1" -o "$2"
    codesign --sign - "$2"
}
compile tools/probe.m "$kit/diagnostics/cuprum-probe"
if [[ $MACOS_MIN == 10.14 ]]; then
    echo 'Mojave user-space preflight only. No kernel driver or installer.' >"$kit/INSTALL.md"
else
    mkdir "$payload"/{OpenCore,Extensions,Support}
    cp -R build/CuprumGPU.kext "$payload/OpenCore/"
    cp -R build/CuprumGPU{Accel,Framebuffer}.kext "$payload/Extensions/"
    mkdir "$kit/recovery"
    cp packaging/recovery/{stage.sh,finish.sh,*.plist} "$kit/recovery/"
    cp packaging/{common.sh,install.sh,status.sh,uninstall.sh,DisplayProductID-1234,sysvol.sh,cuprum-watch.sh,org.quickemu.Cuprum.watch.plist} "$kit/"
    cp docs/INSTALL.md "$kit/"
    chmod 755 "$kit"/*.sh "$kit"/recovery/*.sh
    for script in "$kit"/*.sh "$kit"/recovery/*.sh; do
        bash -n "$script"
    done
    if ((${MACOS_MIN%%.*} >= 13)); then
        compile packaging/select-metal.m "$payload/Support/select-metal"
    fi
fi

project=$PWD
manifest=$PWD/dist/manifest.txt
imports=$PWD/dist/imports.txt
archive=$PWD/dist/Cuprum-graphics-$commit.tar.gz
: >"$imports"
cd "$kit"
# Inspect the staged products, not the intermediate files.
for bundle in payload/*/*.{bundle,kext}; do
    [[ -d $bundle ]] || continue
    codesign --verify --strict "$bundle"
    plutil -lint "$bundle/Contents/Info.plist"
    name=${bundle##*/}
    [[ -x $bundle/Contents/MacOS/${name%.*} ]]
done
for exe in payload/*/*/Contents/{MacOS/*,Resources/*.dylib} diagnostics/* payload/Support/*; do
    [[ -f $exe ]] || continue
    [[ $(lipo -archs "$exe") == x86_64 ]]
    case $exe in
        */Contents/MacOS/*) ;; # Checked with the enclosing bundle.
        *) codesign --verify --strict "$exe" ;;
    esac
    # ld omits LC_BUILD_VERSION on MH_KEXT_BUNDLE. Check every input object instead.
    inputs=("$exe")
    if [[ $exe == *.kext/Contents/MacOS/* ]]; then
        inputs=("../../obj/${exe##*/}"/*.o)
    fi
    echo "$exe" >>"$imports"
    nm -um "$exe" >>"$imports"
    {
        shasum -a 256 "$exe"
        file "$exe"
        otool -l "${inputs[@]}" | awk -v floor="$MACOS_MIN" -v count="${#inputs[@]}" '
            /cmd LC_VERSION_MIN_MACOSX/ {legacy=1}
            $1=="minos" || (legacy && $1=="version") {
                print; legacy=0; seen++
                if ($2 != floor && $2 != floor ".0") bad=1
            }
            $1=="path" {print; if ($2 !~ /^@(loader_path|executable_path)/) bad=1}
            END {exit (bad || seen != count)}'
        otool -L "$exe" | awk -v lib="@rpath/${exe##*/}" '
            {print}
            NR>1 && $1 != lib && $1 !~ /^\/(System\/Library|usr\/lib)\// {exit 1}'
    } >>"$manifest"
done
[[ -z $(find . -type l -print) ]]
find . -type f -print0 | xargs -0 shasum -a 256 >"$stage/sums"
mv "$stage/sums" SHA256SUMS
shasum -a 256 -c SHA256SUMS
COPYFILE_DISABLE=1 tar -czf "$archive" -C "$stage" Cuprum-graphics
if [[ $MACOS_MIN != 10.14 ]]; then
    bash "$project/tools/distribution.sh" "$kit" "$project/dist/Cuprum-$commit.pkg"
fi
