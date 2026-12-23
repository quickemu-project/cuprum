#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd '/Library/Application Support/Cuprum'
exec >>watch.log 2>&1
data=/Library/GPUBundles/CuprumMetal.bundle
system=/System/Library/Extensions/CuprumMetal.bundle
alias_path=/Library/GPUBundles/CuprumMetalSystem.bundle
build=$(sw_vers -buildVersion)
echo "$(date) Checking Cuprum on $build"
[[ -d $data && ! -L $data ]] || exit 1

# The boot name never changes. A registry change applies only to new clients.
if [[ -d $system ]] && diff -qr "$data" "$system" && codesign --verify --deep --strict "$system"; then
    [[ ! -e $alias_path || -L $alias_path ]]
    if [[ $(readlink "$alias_path" || :) != "$system" ]]; then
        ln -sfn "$system" "$alias_path"
    fi
    ./select-metal CuprumMetalSystem
    rm -f watch-state
    exit 0
fi
./select-metal CuprumMetal || exit 1
if [[ -f watch-state ]]; then
    previous=$(<watch-state)
    [[ $previous != "pending=$build" ]] || exit 0
    if [[ ${1:-} != --ask && $previous == "declined=$build" ]]; then
        exit 0
    fi
fi

uid=$(stat -f %u /dev/console)
((uid >= 501)) || exit 0
dialog() {
    [[ $(stat -f %u /dev/console) == "$uid" ]] || return 1
    launchctl asuser "$uid" sudo -u "#$uid" osascript - "$@" <<'APPLESCRIPT'
on run args
    set choices to items 2 thru -1 of args
    set response to display dialog (item 1 of args) with title "Cuprum" buttons choices default button 1 giving up after 3600
    if gave up of response then return ""
    return button returned of response
end run
APPLESCRIPT
}

if ! csrutil authenticated-root status | grep -iq disabled; then
    if [[ ${previous:-} != "warned=$build" || ${1:-} == --ask ]]; then
        reply=$(dialog "Safari hardware WebGL needs a new system copy. Run the Cuprum installer with --set-security to disable authenticated root in this guest. The desktop still uses the retained copy." OK)
        if [[ $reply == OK ]]; then
            echo "warned=$build" >watch-state
        fi
    fi
    exit 0
fi
reply=$(dialog "The Cuprum system copy is missing or outdated on macOS build $build. Reinstall it for Safari hardware WebGL? This creates an unsealed system snapshot. The desktop keeps using the retained copy until restart." 'Not now' Reinstall)
case $reply in
    'Not now') echo "declined=$build" >watch-state ;;
    Reinstall)
        [[ $(stat -f %u /dev/console) == "$uid" ]]
        if ./sysvol.sh install; then
            restart=$(dialog 'Cuprum is ready. Save your work before restarting.' Later Restart)
            if [[ $restart == Restart && $(stat -f %u /dev/console) == "$uid" ]]; then
                shutdown -r now
            fi
        else
            dialog 'Repair failed. Check /Library/Application Support/Cuprum/watch.log before trying again.' OK
            exit 1
        fi
        ;;
esac
