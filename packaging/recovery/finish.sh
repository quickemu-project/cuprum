#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only

set -eu
KIT='/Library/Application Support/Cuprum/kit'
# shellcheck source=/dev/null
source "$KIT/common.sh"
cd /

before_account() {
    [[ ! -e /var/db/.AppleSetupDone ]] || return 1
    dscl . -list /Users UniqueID | awk '
        $1 == "root" && $2 == 0 {root=1}
        $2 >= 501 {account=1}
        END {exit (!root || account)}'
}

safe_restart() {
    local owner pid elapsed
    before_account || return 1
    [[ ! -d '/macOS Install Data' ]] || return 1
    ps -axww -o comm= | awk -F/ '
        $NF ~ /^(installer|Installer|InstallAssistant|OSInstaller|startosinstall|Installer Progress)$/ {busy=1}
        END {exit (!NR || busy)}' || return 1
    owner=$(stat -f %Su /dev/console) || return 1
    case "$owner" in
        root)
            if pgrep -x 'Setup Assistant' >/dev/null; then
                return 1
            else
                [[ $? == 1 ]] || return 1
            fi
            ;;
        _mbsetupuser)
            pid=$(pgrep -x -u "$owner" 'Setup Assistant') || return 1
            [[ $pid =~ ^[0-9]+$ ]] || return 1
            elapsed=$(ps -p "$pid" -o etime=) || return 1
            # ps rounds down to seconds. Any input since Setup Assistant started vetoes a restart.
            ioreg -r -c IOHIDSystem -d 1 -w 0 -l | awk -v age="$elapsed" '
                BEGIN {
                    sub(/^ +/, "", age)
                    if (age !~ /^([0-9]+:)?[0-9]+:[0-9]+$/) exit 1
                    n=split(age, t, ":")
                    for (i=1; i<=n; i++) seconds=60*seconds+t[i]
                }
                /"HIDIdleTime" = / && $NF ~ /^[0-9]+$/ {idle=$NF; count++}
                END {exit (count != 1 || idle/1000000000 < seconds+1)}' || return 1
            [[ $(pgrep -x -u "$owner" 'Setup Assistant') == "$pid" ]] || return 1
            ;;
        *) return 1 ;;
    esac
    [[ $(stat -f %Su /dev/console) == "$owner" ]]
}

# Consume the job before changing anything. A failure must never cause a reboot loop.
rm -f "$JOBS/$FINISH.plist"
options=()
while IFS= read -r arg; do
    options+=("$arg")
done <"$STATE/next"
rm "$STATE/next"
case "${options[0]}" in
    first-install)
        trap 'rm -rf "$KIT"' EXIT
        before_account || fail 'Cannot confirm an unconfigured guest.'
        boot=$(sysctl -n kern.bootargs)
        [[ " $boot " != *' cuprumoff=1 '* ]] || fail 'Cuprum is disabled.'
        "$KIT/install.sh"
        trap - EXIT
        ;;
    install) "$KIT/install.sh" "${options[@]:1}" ;;
    remove) "$KIT/uninstall.sh" ;;
    *) fail 'Invalid startup action.' ;;
esac
if [[ ! -f "$JOBS/$FINISH.plist" ]]; then
    rm -rf "$KIT"
    rm -f "$STATE"/{after-policy,efi-uuid}
    rmdir "$STATE" 2>/dev/null || :
fi

if [[ ${options[0]} == first-install ]]; then
    if safe_restart; then
        shutdown -r now
    else
        echo 'Automatic restart deferred. Cuprum will load at the next restart.'
    fi
    exit 0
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
