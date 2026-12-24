#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -eu
KIT=$(cd "$(dirname "${BASH_SOURCE[0]}")/kit" && pwd -P)
# shellcheck source=/dev/null
source "$KIT/common.sh"

volume=$(cd "${3:?missing Installer target}" && pwd -P)
[[ -d "$volume$JOBS" && -d "$volume/Users" && -d "$volume/private/var/db" ]] || fail 'Not an installed macOS target.'
if [[ $volume == / ]]; then
    [[ -d /System/Volumes/Data/Users && -d '/System/Library/CoreServices/Setup Assistant.app' ]] || fail 'Not a live installed system.'
    volume=''
fi
[[ ! -e "$volume/private/var/db/.AppleSetupDone" && ! -e "$volume$STATE/COMMIT" ]] || fail 'Not a fresh installation.'
[[ ! -e "$volume$JOBS/$FINISH.plist" && ! -e "$volume$STATE/next" ]] || fail 'A startup job is already staged.'
stage_job "$volume" first-install
if [[ -z $volume ]]; then
    launchctl bootstrap system "$JOBS/$FINISH.plist"
fi
