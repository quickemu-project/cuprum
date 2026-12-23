#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only

set -eu
KIT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=/dev/null
source "$KIT/common.sh"
sw_vers
sysctl kern.bootargs
nvram csr-active-config || :
csrutil status
if [[ -s "$STATE/COMMIT" ]]; then
    echo "Installed commit: $(<"$STATE/COMMIT"), target $(<"$STATE/deployment-target")"
else
    echo 'No installed commit.'
fi
if [[ -f "$JOBS/$FINISH.plist" ]]; then
    echo 'Startup job pending. See /var/log/Cuprum-finish.log.'
fi
for path in "$METAL" "$EXT"/CuprumGPU*.kext; do
    if [[ -d $path ]]; then
        echo "$path"
        codesign --verify --deep --strict "$path" || echo 'Signature verification failed.'
        shasum -a 256 "$path"/Contents/MacOS/*
    fi
done
if [[ -x "$STATE/sysvol.sh" ]]; then
    "$STATE/sysvol.sh" status
elif [[ -d /System/Library/Extensions/CuprumMetal.bundle ]]; then
    echo 'System copy present, no installed repair script.'
else
    echo 'No system copy.'
fi
if [[ -f "$STATE/watch-state" ]]; then
    echo "Update: $(<"$STATE/watch-state")"
fi
if launchctl print "system/$WATCH" >/dev/null 2>&1; then
    echo 'Update watcher loaded.'
else
    echo 'Update watcher not loaded.'
fi
if [[ $(sw_vers -productVersion) == 10.15.* ]]; then
    loaded=$(kextstat)
else
    loaded=$(kmutil showloaded)
    if [[ -f $KC ]]; then
        echo 'Auxiliary collection:'
        kmutil inspect -a x86_64 -A "$KC" | grep -F 'org.quickemu.CuprumGPU' || echo 'No Cuprum entries found.'
    fi
fi
echo 'Loaded extensions:'
grep -F 'org.quickemu.CuprumGPU' <<<"$loaded" || echo 'No Cuprum extensions loaded.'
echo 'Graphics registry:'
# Transport and accelerator are siblings on the PCI device.
for service in CuprumGPU CuprumGPUAccel; do
    ioreg -r -c "$service" -l -w 0 | grep -E 'CuprumGPU|MetalPlugin(Name|ClassName)' || echo "No $service service."
done
