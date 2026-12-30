#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# mpv built with Homebrew's FFmpeg and libplacebo packs the same frame as with CB1's (profile 7's enhancement layer
# included), and mpv without libsuisui still plays, only refusing this output.
# Usage: mpv_any_ffmpeg.sh <mpv> <mpv with Homebrew's FFmpeg> <plain clip> <start s> <clip>
set -uo pipefail
cb1=$1 brew=$2 plain=$3 start=$4 clip=$5
[[ -x $cb1 && -x $brew ]] || { echo "needs both: players/mpv/build.sh, and with MPV_FFMPEG=system"; exit 77; }
[[ -f $clip ]] || { echo "no clip at $clip"; exit 77; }
dir=$(mktemp -d); trap 'rm -rf $dir' EXIT
for w in cb1 brew; do
  ${(P)w} --no-config --vo=dvtunnel --dvtunnel-headless --dvtunnel-dump=$dir/$w.raw --hwdec=no --ao=null --start=$start \
    --length=1 --osd-level=3 --osd-msg3=SUISUI $clip > $dir/$w.log 2>&1
  [[ -s $dir/$w.raw ]] || { echo "$w: no frame packed"; grep dvtunnel $dir/$w.log; exit 1; }
done
cmp -s $dir/cb1.raw $dir/brew.raw || { echo "different frames"; exit 1; }
layers() { sed -nE 's/.*frames \(([0-9]+) with an enhancement layer\).*/\1/p' $dir/$1.log; }
[[ $(layers cb1) == $(layers brew) ]] || { echo "enhancement layers: $(layers cb1) and $(layers brew)"; exit 1; }
# Without the library: a copy of mpv looking for it where it isn't.
cp $brew $dir/mpv
for r in "${(@f)$(otool -l $dir/mpv | sed -nE 's/^ *path (.*) \(offset.*/\1/p')}"; do
  [[ $r == */build ]] && install_name_tool -rpath $r /nonexistent $dir/mpv 2>/dev/null
done
codesign -f -s - $dir/mpv 2>/dev/null
$dir/mpv --no-config --vo=null --ao=null --length=1 $plain > $dir/plain.log 2>&1 || { echo "mpv doesn't start without libsuisui"; tail -3 $dir/plain.log; exit 1; }
said=$($dir/mpv --no-config --vo=dvtunnel --ao=null --length=1 $clip 2>&1)      # fails, as it should
[[ $said == *"libsuisui isn't installed"* ]] || { echo "missing library not reported"; echo $said | tail -3; exit 1; }
echo "same frame with either FFmpeg, $(layers brew) enhancement layers; mpv runs without libsuisui"
