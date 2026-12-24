#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only

set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C SYSTEM_VERSION_COMPAT=0
umask 022
STATE='/Library/Application Support/Cuprum'
EXT=/Library/Extensions
# shellcheck disable=SC2034 # Shared installer, status and removal paths.
METAL=/Library/GPUBundles/CuprumMetal.bundle
# shellcheck disable=SC2034
DISPLAY_PLIST=/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-4914/DisplayProductID-1234
JOBS=/Library/LaunchDaemons
WATCH=org.quickemu.Cuprum.watch
FINISH=org.quickemu.Cuprum.finish
KC=/Library/KernelCollections/AuxiliaryKernelExtensions.kc
APPLE=7C436110-AB2A-4BBB-A880-FE41995C9F82

fail() {
    echo "Cuprum: $*" >&2
    exit 1
}

verify_kit() {
    (cd "$KIT" && shasum -a 256 -c SHA256SUMS >/dev/null)
}

# The Recovery system does not have the target's kernel or cache tools.
# Leave only data and a single-use job for the installed OS.
stage_job() {
    local volume=$1 root="$1$STATE"
    shift
    [[ ! -L "$root" ]] || fail "Unexpected link: $root"
    if [[ -d "$root" ]]; then
        [[ $(stat -f %u "$root") == 0 ]] || fail "Not owned by root: $root"
    fi
    install -d -o root -g wheel -m 755 "$root"
    if [[ $KIT != "$root/kit" ]]; then
        rm -rf "$root/kit"
        rm -f "$root"/{after-policy,efi-uuid}
        ditto --noqtn "$KIT" "$root/kit"
        chown -R root:wheel "$root/kit"
        chmod -R go-w "$root/kit"
        # Recovery can lack shasum. The installed system checks the package kit before use.
        if [[ $1 != first-install ]] || command -v shasum >/dev/null; then
            (cd "$root/kit" && shasum -a 256 -c SHA256SUMS >/dev/null)
        fi
    fi
    printf '%s\n' "$@" >"$root/next"
    install -m 644 -o root -g wheel "$KIT/recovery/$FINISH.plist" "$volume$JOBS/"
}

# EFI partitions mounted by the caller must stay mounted, even on failure.
cleanup() {
    local result=$1 device
    if [[ -n $WORK ]]; then
        rm -rf "$WORK" || result=1
    fi
    for device in $MOUNTED; do
        if ! diskutil unmount "$device"; then
            echo "Could not unmount $device. Check its mount state." >&2
            result=1
        fi
    done
    if ((DRY && result == 0)); then
        echo 'Preview complete. No files changed.'
    fi
    exit "$result"
}

guest_options() {
    [[ $(uname -s) == Darwin && $(uname -m) == x86_64 ]] || fail 'Requires x86_64 macOS.'
    [[ $EUID == 0 ]] || fail 'Run as root inside the guest.'
    VERSION=$(sw_vers -productVersion)
    OC=''
    DRY=0
    SECURITY=0
    SYSTEM_COPY=0
    case "$VERSION" in
        14.* | 15.* | 26.*) SYSTEM_COPY=1 ;;
    esac
    local operation=$1
    shift
    while (($#)); do
        case "$1" in
            --dry-run) DRY=1 ;;
            --oc)
                OC=${2:?Specify the private EFI mount point}; shift
                ;;
            --set-security)
                [[ $operation == install ]] || fail "Unknown option: $1"
                SECURITY=1
                ;;
            --no-system-volume)
                [[ $operation == install ]] || fail "Unknown option: $1"
                SYSTEM_COPY=0
                ;;
            *) fail "Unknown option: $1" ;;
        esac
        shift
    done
    MOUNTED=''
    WORK=''
    trap 'cleanup "$?"' EXIT
    [[ ! -L "$STATE" ]] || fail "Unexpected link: $STATE"
    if [[ -e "$STATE" ]]; then
        [[ $(stat -f %u "$STATE") == 0 ]] || fail "Not owned by root: $STATE"
    fi
    if [[ $VERSION == 10.15.* ]]; then
        [[ -z $OC && $SECURITY == 0 ]] || fail 'Catalina uses native caches only. Set security separately.'
    fi
}

find_oc() {
    local parts device info mount found='' wait=0 uuid
    if [[ -n $OC ]]; then
        [[ -f "$OC/config.plist" ]] || OC="$OC/EFI/OC"
    else
        while [[ -z $found ]]; do
            parts=$(diskutil list | awk '/ EFI / && $NF ~ /^disk[0-9]+s[0-9]+$/ {print $NF}')
            for device in $parts; do
                info=$(diskutil info "$device")
                if [[ -f "$STATE/efi-uuid" && $KIT == "$STATE/kit" ]]; then
                    uuid=$(awk '/Disk \/ Partition UUID:/ {print $NF}' <<<"$info")
                    [[ $uuid == "$(<"$STATE/efi-uuid")" ]] || continue
                fi
                mount=$(awk -F ': *' '/Mount Point:/ {print $2}' <<<"$info")
                if [[ $mount != /* ]]; then
                    if ((DRY)); then
                        diskutil mount readOnly "$device"
                    else
                        diskutil mount "$device"
                    fi
                    MOUNTED="$MOUNTED $device"
                    mount=$(diskutil info "$device" | awk -F ': *' '/Mount Point:/ {print $2}')
                fi
                [[ $mount == /* ]] || fail "No mount point for $device"
                [[ -f "$mount/EFI/OC/config.plist" ]] || continue
                [[ -z $found ]] || fail 'Several OpenCore installations. Specify --oc /Volumes/EFI.'
                found="$mount/EFI/OC"
            done
            if [[ -z $found ]]; then
                [[ $KIT == "$STATE/kit" && $wait -lt 30 ]] || fail 'No OpenCore EFI. Mount it and use --oc /Volumes/EFI.'
                sleep 3
                wait=$((wait + 3))
            fi
        done
        OC=$found
    fi
    [[ -f "$OC/config.plist" ]] || fail "Missing $OC/config.plist"
    plutil -lint "$OC/config.plist"
    /usr/libexec/PlistBuddy -c 'Print :Kernel:Add' "$OC/config.plist" >/dev/null
    echo "Private OpenCore: $OC"
}

edit_plist() {
    /usr/libexec/PlistBuddy -c "$1" "$CONFIG"
}

# https://github.com/acidanthera/OpenCorePkg/blob/master/Docs/Configuration.tex
# NVRAM/Add does not overwrite an existing variable without a Delete entry.
configure_oc() {
    local action=$1 i=0 path field args key list data=AwIAAA==
    CONFIG=$(mktemp "$OC/Cuprum.XXXXXXXX")
    cp "$OC/config.plist" "$CONFIG"
    if [[ $action == security ]]; then
        ((SYSTEM_COPY == 0)) || data=AwoAAA==
        args=$(edit_plist "Print :NVRAM:Add:$APPLE:boot-args")
        args=$(awk '{for (i=1;i<=NF;i++) if ($i !~ /^amfi_get_out_of_my_way=/) printf "%s ",$i}' <<<"$args")
        plutil -replace "NVRAM.Add.$APPLE.boot-args" -string "${args}amfi_get_out_of_my_way=1" "$CONFIG"
        plutil -replace "NVRAM.Add.$APPLE.csr-active-config" -data "$data" "$CONFIG"
        list=":NVRAM:Delete:$APPLE"
        edit_plist "Print $list" >/dev/null 2>&1 || edit_plist "Add $list array"
        for key in boot-args csr-active-config; do
            if ! edit_plist "Print $list" | grep -E "^[[:space:]]*${key}[[:space:]]*$" >/dev/null; then
                edit_plist "Add $list: string $key"
            fi
        done
    else
        while path=$(edit_plist "Print :Kernel:Add:$i:BundlePath" 2>/dev/null); do
            case "$path" in
                CuprumGPU.kext | CuprumGPUAccel.kext | CuprumGPUFramebuffer.kext) edit_plist "Delete :Kernel:Add:$i" ;;
                *) i=$((i + 1)) ;;
            esac
        done
        if [[ $action == install ]]; then
            edit_plist 'Add :Kernel:Add:0 dict'
            for field in 'Arch string x86_64' 'Enabled bool true' 'Comment string Cuprum' \
                'BundlePath string CuprumGPU.kext' 'ExecutablePath string Contents/MacOS/CuprumGPU' \
                'PlistPath string Contents/Info.plist' "MinKernel string $2" 'MaxKernel string ""'; do
                edit_plist "Add :Kernel:Add:0:$field"
            done
        fi
    fi
    plutil -convert xml1 "$CONFIG"
    plutil -lint "$CONFIG"
    cp "$OC/config.plist" "$CONFIG.backup"
    echo "Previous OpenCore configuration: $CONFIG.backup"
    mv -f "$CONFIG" "$OC/config.plist"
}

rebuild_cache() {
    local action=$1 library=/System/Library name inspection kdk=''
    if [[ $VERSION == 10.15.* ]]; then
        touch "$EXT"
        kextcache -invalidate /
        kextcache -update-volume /
        return
    fi
    if [[ $action == remove ]]; then
        local remaining=("$EXT"/*.kext)
        if [[ ! -e ${remaining[0]} ]]; then
            rm -f "$KC"
            return
        fi
    fi
    if [[ $(kmutil help create 2>&1) == *--allow-missing-kdk* ]]; then
        kdk=--allow-missing-kdk
    fi
    mkdir -p "${KC%/*}"
    if [[ -z $WORK ]]; then
        WORK=$(mktemp -d /private/var/run/Cuprum.XXXXXXXX)
    fi
    kmutil create -n aux --volume-root / $kdk --repository "$EXT" \
        --kernel "$library/Kernels/kernel" -B "$library/KernelCollections/BootKernelExtensions.kc" \
        -S "$library/KernelCollections/SystemKernelExtensions.kc" -A "$WORK/new.kc" -z
    inspection=$(kmutil inspect -a x86_64 -A "$WORK/new.kc")
    for name in CuprumGPUFramebuffer CuprumGPUAccel; do
        if grep -E "org[.]quickemu[.]$name([^[:alnum:]]|$)" <<<"$inspection" >/dev/null; then
            [[ $action == install ]] || fail "$name still in the auxiliary collection."
        else
            [[ $action == remove ]] || fail "$name absent from the auxiliary collection."
        fi
    done
    mv -f "$WORK/new.kc" "$KC"
}

stop_watch() {
    if launchctl print "system/$WATCH" >/dev/null 2>&1; then
        launchctl bootout "system/$WATCH"
    fi
    rm -f "$JOBS/$WATCH.plist"
}

remove_system_copy() {
    if [[ -e /System/Library/Extensions/CuprumMetal.bundle || -L /Library/GPUBundles/CuprumMetalSystem.bundle || -e "$STATE/watch-state" ]]; then
        "$KIT/sysvol.sh" remove
    fi
    rm -f "$STATE"/{watch-state,select-metal,cuprum-watch.sh,sysvol.sh}
}
