#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# End to end: where chroma samples sit reaches the engine (UHD Blu-ray sites them top-left): the same clip packed as
# top-left and as left must differ. Usage: mpv_chroma.sh <mpv> <top-left clip>. Exit 77 without them.
set -uo pipefail
mpv=$1 clip=$2
[[ -x $mpv ]] || { echo "mpv not built (players/mpv/build.sh)"; exit 77; }
[[ -f $clip ]] || { echo "no clip at $clip"; exit 77; }
dir=$(mktemp -d)
run() { $mpv --no-config --vo=dvtunnel --dvtunnel-headless --dvtunnel-dump=$dir/$1.raw --hwdec=no --ao=null \
          --length=0.3 --osd-level=3 --osd-msg3=X ${2:-} $clip >/dev/null 2>&1; }
run own; run left --vf=format=chroma-location=mpeg2/4/h264   # mpv's name for "left"
[[ -s $dir/own.raw && -s $dir/left.raw ]] || { rm -rf $dir; echo "no frame packed"; exit 1; }
cmp -s $dir/own.raw $dir/left.raw && { rm -rf $dir; echo "chroma location ignored"; exit 1; }
rm -rf $dir
echo "top-left and left give different frames"
