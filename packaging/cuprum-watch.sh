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
[[ -n $build ]]
echo "$(date) Checking Cuprum on $build"
[[ -d $data && ! -L $data ]] || exit 1
previous=
if [[ -f watch-state ]]; then
    previous=$(<watch-state)
fi
record() {
    printf '%s=%s\n' "$1" "$build" >watch-state.new
    mv watch-state.new watch-state
}

# The boot name never changes. A registry change applies only to new clients.
comparison=1
if [[ -d $system ]]; then
    comparison=0
    diff -qr "$data" "$system" || comparison=$?
fi
if ((comparison == 0)) && codesign --verify --deep --strict "$system"; then
    [[ ! -e $alias_path || -L $alias_path ]]
    if [[ $(readlink "$alias_path" || :) != "$system" ]]; then
        ln -sfn "$system" "$alias_path"
    fi
    ./select-metal CuprumMetalSystem
    if [[ $previous != "ready=$build" ]]; then
        record ready
    fi
    exit 0
fi
./select-metal CuprumMetal
if ((comparison != 1)); then
    echo 'Cannot verify the system copy. Skipping repair.'
    exit 1
fi

# Only repair installations that used a system copy on an earlier build.
# A failed attempt must not prevent repair on the next macOS update.
case $previous in
    ready=?* | attempted=?* | pending=?*)
        [[ ${previous#*=} != "$build" ]] || exit 0
        ;;
    *) exit 0 ;;
esac
if ! csrutil authenticated-root status | grep -iq disabled; then
    echo 'Skipping Safari repair: cannot confirm authenticated root is disabled.'
    exit 0
fi

# Claim the attempt before changing the volume. sysvol.sh records pending
# after blessing the snapshot. A failed or interrupted repair must not loop.
record attempted
echo "Restoring the Safari system copy after the update to $build."
if ! ./sysvol.sh install; then
    echo 'System copy repair failed. The desktop is using the retained copy.'
    exit 1
fi
