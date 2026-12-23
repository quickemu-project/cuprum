#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# In Recovery: ./stage.sh install|remove '/Volumes/Macintosh HD - Data' [--set-security] [--no-system-volume]

set -eu
KIT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# shellcheck source=/dev/null
source "$KIT/common.sh"
[[ $EUID == 0 && $# -ge 2 ]] || fail "Usage: $0 install|remove '/Volumes/NAME - Data' [--set-security] [--no-system-volume]"
action=$1
volume=$(cd "$2" && pwd -P)
shift 2
case "$action" in
    install)
        for arg in "$@"; do
            case "$arg" in
                --set-security) echo 'OpenCore will relax AMFI and SIP throughout the guest.' ;;
                --no-system-volume) ;;
                *) fail "Unknown option: $arg" ;;
            esac
        done
        if [[ " $* " != *' --no-system-volume '* ]]; then
            echo 'On macOS 14 and later the Safari copy needs authenticated root off and breaks the seal.'
        fi
        ;;
    remove) [[ $# == 0 ]] || fail 'Removal takes no extra options.' ;;
    *) fail 'Specify install or remove.' ;;
esac
[[ $volume == /Volumes/* && -d "$volume/Library/LaunchDaemons" && -d "$volume/Users" ]] || fail 'Choose the mounted Data volume of an installed guest.'
info=$(diskutil info "$volume")
[[ $(awk -F ': *' '/Mount Point:/ {print $2}' <<<"$info") == "$volume" ]] || fail 'Specify the Data mount point.'
device=$(awk '/Device Identifier:/ {print $NF}' <<<"$info")
[[ $device =~ ^disk[0-9]+s[0-9]+$ ]] || fail 'Cannot identify Data device.'
diskutil apfs list | grep -E ": +$device +[(]Data[)]" >/dev/null || fail 'Not an APFS Data volume.'
verify_kit
stage_job "$volume" "$action" "$@"
echo "Scheduled Cuprum $action on $volume. Restart into the installed guest."
echo 'The startup job restarts macOS after success. Check /var/log/Cuprum-finish.log on failure.'
