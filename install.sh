#!/bin/sh
# frame-fixDACsleep has moved into Cornice (https://github.com/kekkodance/cornice).
# This shim forwards legacy install commands directly to the Cornice installer.
set -eu

printf '[frame-fixDACsleep] frame-fixDACsleep is now part of Cornice. Installing Cornice with Fix DAC Sleep enabled...\n'
tmp="$(mktemp -t cornice-install.XXXXXX)"
trap 'rm -f -- "$tmp"' EXIT INT TERM HUP
curl --proto '=https' --tlsv1.2 -fsSL \
    https://raw.githubusercontent.com/kekkodance/cornice/main/install.sh -o "$tmp"
sh "$tmp" --enable fixdacsleep
