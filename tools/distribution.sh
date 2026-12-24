#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

kit=${1:?missing staged kit}
package=${2:?missing output package}
work=$(mktemp -d "${TMPDIR:-/tmp}/Cuprum.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# Keep the kit private to Installer. Only postinstall publishes the startup job.
mkdir "$work/scripts"
cp -R "$kit" "$work/scripts/kit"
install -m 755 "$(dirname "$0")/../packaging/recovery/postinstall.sh" "$work/scripts/postinstall"
pkgbuild --nopayload --scripts "$work/scripts" --identifier org.quickemu.Cuprum.graphics \
    --version 1 "$work/Graphics.pkg"
productbuild --package "$work/Graphics.pkg" "$package"

pkgutil --expand-full "$package" "$work/expanded"
[[ -s $work/expanded/Distribution ]]
scripts=$work/expanded/Graphics.pkg/Scripts
cmp "$work/scripts/postinstall" "$scripts/postinstall"
cmp "$kit/SHA256SUMS" "$scripts/kit/SHA256SUMS"
(cd "$scripts/kit" && shasum -a 256 -c SHA256SUMS)
