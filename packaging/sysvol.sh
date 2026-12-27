#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
state='/Library/Application Support/Cuprum'
data=/Library/GPUBundles/CuprumMetal.bundle
alias_path=/Library/GPUBundles/CuprumMetalSystem.bundle
system=/System/Library/Extensions/CuprumMetal.bundle
action=${1:-status}

case $action in
    status)
        csrutil authenticated-root status
        if [[ ! -d $system ]]; then
            echo "No system copy"
        elif diff -qr "$data" "$system"; then
            echo "System copy matches Cuprum"
        else
            echo "System copy differs from Cuprum"
        fi
        exit 0
        ;;
    install | remove) ;;
    *)
        echo "Usage: $0 status|install|remove" >&2; exit 2
        ;;
esac

[[ $EUID == 0 && $(sw_vers -productVersion | cut -d. -f1) -ge 14 ]]
if ! csrutil authenticated-root status | grep -iq disabled; then
    echo 'Authenticated root must be disabled to change the system copy.' >&2
    exit 1
fi
if [[ $action == install ]]; then
    build=$(sw_vers -buildVersion)
    [[ -n $build ]]
    [[ ! -L $data && -x $data/Contents/MacOS/CuprumMetal ]]
    codesign --verify --deep --strict "$data"
    [[ ! -e $alias_path || -L $alias_path ]]
fi
# Only edit the backing volume of the current boot snapshot.
node=$(diskutil info -plist / | plutil -extract DeviceNode raw -o - -)
[[ $node =~ ^(/dev/disk[0-9]+s[0-9]+)s[0-9]+$ ]]
volume=${BASH_REMATCH[1]}
root=$(mktemp -d /System/Volumes/Update/Cuprum.XXXXXXXX)
mounted=false
cleanup() {
    if $mounted; then
        umount "$root" || {
            echo "Unmount failed: $root" >&2; exit 1
        }
    fi
    rmdir "$root"
}
trap cleanup EXIT
mount -t apfs -o nobrowse,rw "$volume" "$root"
mounted=true
target=$root$system
[[ -d $root/System/Library/CoreServices && ! -L $target ]]
if [[ -e $target ]]; then
    [[ $(plutil -extract CFBundleIdentifier raw -o - "$target/Contents/Info.plist") == org.quickemu.CuprumMetal ]]
fi
if [[ $action == install ]]; then
    incoming=$(mktemp -d "$root/System/Library/Extensions/.Cuprum.XXXXXXXX")
    ditto "$data" "$incoming/CuprumMetal.bundle"
    chown -R root:wheel "$incoming"
    chmod -R go-w,a+rX "$incoming"
    codesign --verify --deep --strict "$incoming/CuprumMetal.bundle"
    rm -rf "$target"
    mv "$incoming/CuprumMetal.bundle" "$target"
    rmdir "$incoming"
    ln -sfn "$system" "$alias_path"
else
    rm -rf "$target"
    if [[ -L $alias_path ]]; then
        rm "$alias_path"
    fi
fi
bless --folder "$root/System/Library/CoreServices" --bootefi --create-snapshot
if [[ $action == install ]]; then
    printf 'pending=%s\n' "$build" >"$state/watch-state.new"
    mv "$state/watch-state.new" "$state/watch-state"
fi
echo 'Restart to use the new system snapshot.'
