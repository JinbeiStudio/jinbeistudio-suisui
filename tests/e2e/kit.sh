#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# End to end for a packaged libmpv kit (players/mpv/package.sh): an app-like program plays through it, loading only the
# kit's own libraries. Usage: kit.sh <kit folder> <clip>. Exit 77 without a kit.
set -uo pipefail
kit=$1 clip=$2
[[ -d $kit/lib ]] || { echo "no kit (players/mpv/package.sh)"; exit 77; }
dir=$(mktemp -d)
clang -O1 -I$kit/include -o $dir/kit_play ${0:A:h}/kit_play.c $kit/lib/libmpv.2.dylib -Wl,-rpath,${kit:A}/lib || exit 1
log=$($dir/kit_play $clip $dir/frame.raw 2>&1)
r=$?
echo $log | tail -5
# No usable GPU (some CI machines): the kit can't be verified here, which is a skip, not a pass.
if (( r )) && echo $log | grep -q "no Vulkan device"; then echo "no GPU here"; r=77; fi
rm -rf $dir
exit $r
