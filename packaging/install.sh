#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# sudo ./install.sh [--dry-run] [--oc /Volumes/EFI] [--set-security] [--no-system-volume]

set -eu
KIT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=/dev/null
source "$KIT/common.sh"
guest_options install "$@"
verify_kit
target=$(<"$KIT/deployment-target")
case "$target:$VERSION" in
    10.15:10.15.* | 11.0:11.* | 12.0:12.* | 13.0:13.* | 13.0:14.* | 13.0:15.* | 13.0:26.*) ;;
    *) fail "Kit for $target cannot install on macOS $VERSION." ;;
esac
pci=$(ioreg -r -c IOPCIDevice -d 1 -w 0 -l)
[[ $pci != *pci1af4,1110* ]] || fail 'Remove the unsupported video device before installing.'
awk '/\+-o / {vendor=device=0}
    /"vendor-id" = <f41a0000>/ {vendor=1}
    /"device-id" = <50100000>/ {device=1}
    vendor && device {found=1}
    END {exit !found}' <<<"$pci" || fail 'No virtio-gpu PCI device (1af4:1050).'

payload=$KIT/payload
for bundle in "$payload"/{OpenCore/CuprumGPU.kext,Extensions/CuprumGPU{Framebuffer,Accel}.kext,GPUBundles/CuprumMetal.bundle}; do
    codesign --verify --strict "$bundle"
done
expected=0x203
if ((SYSTEM_COPY)); then
    expected=0xA03
    echo 'Safari WebGL requires disabling authenticated root. The new system snapshot breaks the seal.'
    [[ -x "$payload/Support/select-metal" ]] || fail 'Missing Metal selector.'
fi
echo "macOS $VERSION. Cuprum needs relaxed AMFI and SIP ($expected) throughout the guest."
echo 'Keep a stopped backup of the guest, private OpenCore disk and firmware together.'
csr=$(csrutil status)
boot=$(sysctl -n kern.bootargs)
ready=1
if [[ $csr == *'Kext Signing:'* || $csr != *'System Integrity Protection status: disabled.'* ]]; then
    [[ $csr == *'Kext Signing: disabled'* && $csr == *'Filesystem Protections: disabled'* ]] || ready=0
fi
[[ " $boot " == *' amfi_get_out_of_my_way=1 '* ]] || ready=0
if ((SYSTEM_COPY)) && [[ $(csrutil authenticated-root status) != *disabled* ]]; then
    ready=0
fi

if [[ $target == 10.15 ]]; then
    ((ready)) || fail 'Configure SIP and AMFI before installing on Catalina.'
    echo 'Check native linkage, then install all three extensions in /Library/Extensions and rebuild boot caches.'
else
    find_oc
    if ((SECURITY)); then
        echo "Set OpenCore SIP to $expected and add amfi_get_out_of_my_way=1."
        if [[ $KIT == "$STATE/kit" && -e "$STATE/after-policy" ]]; then
            ((ready)) || fail 'Boot policy did not take effect. Check the selected OpenCore disk.'
        else
            if ((SYSTEM_COPY == 0)) && [[ -e /System/Library/Extensions/CuprumMetal.bundle ]]; then
                fail 'Remove the system copy before changing authenticated root. A modified snapshot needs a seal repair.'
            fi
            if ((DRY == 0)); then
                configure_oc security
            fi
        fi
    elif ((ready == 0)); then
        fail 'Review the guest security changes and use --set-security to apply them.'
    fi
    if ((ready == 0)); then
        echo 'First pass: change security and stage a startup job. Restart manually.'
        echo 'The job installs the OpenCore transport, auxiliary extensions and Metal driver, then restarts again.'
        if ((DRY == 0)); then
            options=(install --set-security)
            ((SYSTEM_COPY)) || options+=(--no-system-volume)
            uuid=$(diskutil info "${OC%/EFI/OC}" | awk '/Disk \/ Partition UUID:/ {print $NF}')
            stage_job '' "${options[@]}"
            touch "$STATE/after-policy"
            if [[ -n $uuid ]]; then
                printf '%s\n' "$uuid" >"$STATE/efi-uuid"
            fi
        fi
        exit 0
    fi
    echo 'Inject CuprumGPU.kext in OpenCore and rebuild the auxiliary collection with the framebuffer and accelerator.'
fi
echo "Install the retained Metal driver at $METAL."
if ((SYSTEM_COPY)); then
    echo 'Install the system copy and the update watcher.'
else
    echo 'Do not install a system copy. Remove an earlier system copy and watcher if present.'
fi
((DRY == 0)) || exit 0

WORK=$(mktemp -d /private/var/run/Cuprum.XXXXXXXX)
names=(CuprumGPUAccel CuprumGPUFramebuffer)
src="$payload/Extensions"
if [[ $target == 10.15 ]]; then
    names+=(CuprumGPU)
    # Catalina checks ownership before linking, even for a private prelinked kernel.
    src="$WORK/kexts"
    mkdir "$WORK/symbols" "$src"
    for bundle in "$payload"/{OpenCore/CuprumGPU.kext,Extensions/CuprumGPU{Framebuffer,Accel}.kext}; do
        ditto --noqtn "$bundle" "$src/${bundle##*/}"
    done
    chown -R root:wheel "$src"
    chmod -R a+rX,go-w "$src"
    kextcache -c "$WORK/prelinkedkernel" -arch x86_64 -K /System/Library/Kernels/kernel \
        -t -uncompressed -symbols "$WORK/symbols" -b org.quickemu.CuprumGPU \
        -b org.quickemu.CuprumGPUAccel -b org.quickemu.CuprumGPUFramebuffer \
        /System/Library/Extensions "$EXT" "$src"
    for name in "${names[@]}"; do
        [[ -s "$WORK/symbols/org.quickemu.$name.sym" ]] || fail "Missing native link for $name."
    done
fi

install -d -o root -g wheel -m 755 "$STATE"
mkdir -p "${METAL%/*}" "$EXT"
stop_watch
rm -f "$STATE/COMMIT"
install -m 755 -o root -g wheel "$KIT"/{status,uninstall,common}.sh "$STATE/"
install -m 644 -o root -g wheel "$KIT"/{SHA256SUMS,deployment-target} "$STATE/"
ditto --noqtn "$payload/GPUBundles/CuprumMetal.bundle" "$WORK/CuprumMetal.bundle"
chown -R root:wheel "$WORK/CuprumMetal.bundle"
chmod -R a+rX,go-w "$WORK/CuprumMetal.bundle"
if [[ -e $METAL || -L $METAL ]]; then
    mv "$METAL" "$WORK/previous.bundle"
fi
mv "$WORK/CuprumMetal.bundle" "$METAL"
if ((SYSTEM_COPY)); then
    install -m 755 -o root -g wheel "$KIT"/{sysvol,cuprum-watch}.sh "$payload/Support/select-metal" "$STATE/"
    "$STATE/sysvol.sh" install
    install -m 644 -o root -g wheel "$KIT/$WATCH.plist" "$JOBS/"
else
    remove_system_copy
fi

if [[ $target != 10.15 ]]; then
    if [[ ! -e $DISPLAY_PLIST ]] || cmp -s "$KIT/DisplayProductID-1234" "$DISPLAY_PLIST"; then
        mkdir -p "${DISPLAY_PLIST%/*}"
        install -m 644 -o root -g wheel "$KIT/DisplayProductID-1234" "$DISPLAY_PLIST"
        cp "$DISPLAY_PLIST" "$STATE/DisplayProductID-1234"
    else
        echo "Keeping existing display override: $DISPLAY_PLIST"
    fi
    mkdir -p "$OC/Kexts"
    rm -rf "$OC/Kexts/CuprumGPU.kext"
    COPYFILE_DISABLE=1 cp -R "$payload/OpenCore/CuprumGPU.kext" "$OC/Kexts/"
    configure_oc install "$((${target%%.*} + 9)).0.0"
fi

# Never leave new extensions for macOS to collect after a failed build.
rollback_extensions() {
    local result=$? name
    for name in "${names[@]}"; do
        if [[ -e "$WORK/$name.save" || -e "$WORK/$name.new" ]]; then
            rm -rf "$EXT/$name.kext"
            if [[ -e "$WORK/$name.save" ]]; then
                mv "$WORK/$name.save" "$EXT/$name.kext"
            fi
        fi
    done
    cleanup "$result"
}
trap rollback_extensions EXIT
for name in "${names[@]}"; do
    if [[ -e "$EXT/$name.kext" ]]; then
        mv "$EXT/$name.kext" "$WORK/$name.save"
    else
        touch "$WORK/$name.new"
    fi
    ditto --noqtn "$src/$name.kext" "$EXT/$name.kext"
    chown -R root:wheel "$EXT/$name.kext"
    chmod -R a+rX,go-w "$EXT/$name.kext"
done
rebuild_cache install
trap 'cleanup "$?"' EXIT
install -m 644 -o root -g wheel "$KIT/COMMIT" "$STATE/"
# A panic during the restart must not lose the new kernel collection.
sync
# sync can return early. F_FULLFSYNC (51) waits until the disk holds the file.
files=("$STATE/COMMIT")
[[ $target == 10.15 ]] || files=("$KC" "${files[@]}")
perl -e 'for (@ARGV) { open(F, "<", $_) && fcntl(F, 51, 0) or die "$_: $!\n" }' "${files[@]}"
echo 'Cuprum installed. Restart to load the driver.'
