#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# End to end: the Mac's video decoder (hwdec=videotoolbox-copy) must give the TV exactly the same frames as software
# decoding (HEVC decoding is exact), the enhancement layer included. Usage: mpv_hwdec.sh <mpv> <clip> <start s> [el]
# Exit 77 without mpv, the clip or a hardware decoder.
set -uo pipefail
mpv=$1 clip=$2 start=$3 el=${4:-}
[[ -x $mpv ]] || { echo "mpv not built (players/mpv/build.sh)"; exit 77; }
[[ -f $clip ]] || { echo "no clip at $clip"; exit 77; }
dir=$(mktemp -d)
run() { $mpv --no-config --vo=dvtunnel --dvtunnel-headless --dvtunnel-dump=$dir/$1.raw --hwdec=$1 --ao=null \
          --start=$start --length=0.5 --osd-level=3 --osd-msg3=X $clip 2>&1; }
sw=$(run no) hw=$(run videotoolbox-copy)
echo $hw | grep -q "Using hardware decoding" || { rm -rf $dir; echo "no hardware decoder here"; exit 77; }
layers() { echo $1 | sed -nE 's/.*\(([0-9]+) with an enhancement layer\).*/\1/p'; }
echo "software: $(layers $sw) frames with their layer; hardware: $(layers $hw)"
[[ -s $dir/no.raw && -s $dir/videotoolbox-copy.raw ]] || { rm -rf $dir; echo "no frame packed"; exit 1; }
cmp -s $dir/no.raw $dir/videotoolbox-copy.raw || { rm -rf $dir; echo "hardware-decoded frames differ"; exit 1; }
rm -rf $dir
if [[ $el == el ]]; then
  (( $(layers $hw) > 0 && $(layers $hw) == $(layers $sw) )) || { echo "the enhancement layer was lost"; exit 1; }
fi
echo "identical frames"
