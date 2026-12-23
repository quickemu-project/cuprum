#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# sudo ./uninstall.sh [--dry-run] [--oc /Volumes/EFI]

set -eu
KIT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=/dev/null
source "$KIT/common.sh"
guest_options remove "$@"
names=(CuprumGPUAccel CuprumGPUFramebuffer)
if [[ $VERSION == 10.15.* ]]; then
    names+=(CuprumGPU)
    echo 'Remove all three extensions and update native boot caches.'
else
    find_oc
    echo 'Remove the OpenCore transport, framebuffer and accelerator. Rebuild the auxiliary collection.'
fi
echo "Remove $METAL, Cuprum startup jobs and the installed scripts."
if [[ -e /System/Library/Extensions/CuprumMetal.bundle || -L /Library/GPUBundles/CuprumMetalSystem.bundle ]]; then
    echo 'Remove the system copy with a new snapshot. This does not restore a seal.'
fi
echo 'Keep security settings and OpenCore backups. Restore the original guest set separately to restore the original policy.'
((DRY == 0)) || exit 0

stop_watch
remove_system_copy
if [[ $VERSION != 10.15.* ]]; then
    configure_oc remove
    rm -rf "$OC/Kexts/CuprumGPU.kext"
fi
rebuild=0
for name in "${names[@]}"; do
    if [[ -d "$EXT/$name.kext" ]]; then
        rm -rf "$EXT/$name.kext"
        rebuild=1
    fi
done
if ((rebuild)) || [[ -f "$STATE/COMMIT" ]]; then
    rebuild_cache remove
fi
rm -rf "$METAL"
if cmp -s "$STATE/DisplayProductID-1234" "$DISPLAY_PLIST"; then
    rm -f "$DISPLAY_PLIST"
fi
rm -f "$STATE"/{COMMIT,SHA256SUMS,deployment-target,DisplayProductID-1234,watch.log,common.sh,status.sh,uninstall.sh}
if [[ $KIT != "$STATE/kit" ]]; then
    rm -f "$JOBS/$FINISH.plist" "$STATE"/{next,after-policy,efi-uuid}
    rm -rf "$STATE/kit"
    rmdir "$STATE" 2>/dev/null || :
fi
echo 'Restart to return to the firmware display.'
