#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only

set -eu
KIT='/Library/Application Support/Cuprum/kit'
# shellcheck source=/dev/null
source "$KIT/common.sh"
cd /
# Consume the job before changing anything. A failure must never cause a reboot loop.
rm -f "$JOBS/$FINISH.plist"
options=()
while IFS= read -r arg; do
    options+=("$arg")
done <"$STATE/next"
rm "$STATE/next"
case "${options[0]}" in
    install) "$KIT/install.sh" "${options[@]:1}" ;;
    remove) "$KIT/uninstall.sh" ;;
    *) fail 'Invalid startup action.' ;;
esac
if [[ ! -f "$JOBS/$FINISH.plist" ]]; then
    rm -rf "$KIT"
    rm -f "$STATE"/{after-policy,efi-uuid}
    rmdir "$STATE" 2>/dev/null || :
fi

uid=$(stat -f %u /dev/console)
if ((uid >= 501)); then
    answer=$(launchctl asuser "$uid" sudo -u "#$uid" osascript -e \
        'button returned of (display dialog "Cuprum needs a restart. Save open work first." buttons {"Later", "Restart"} default button "Later")')
    [[ $answer == Restart ]] || exit 0
elif ((uid != 0)); then
    echo 'Restart the guest manually.'
    exit 0
fi
[[ $(stat -f %u /dev/console) == "$uid" ]] && shutdown -r now
