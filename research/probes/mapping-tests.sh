#!/bin/zsh
# Measures how fast the display chip takes swaps that alternate between 8 different surfaces (the player's ring),
# with each mapping experiment. Mac on the LG; switches to DolbyVision 24 Hz and back to HDR10 120 Hz at the end.
set -u
here=${0:A:h}; dvs=~/Documents/Développement.nosync/jinbeistudio-tv-server/mac-mini/dv-switch
f8=${1:-/tmp/suisui-f8.bgra}
[[ -f $f8 ]] || head -c $((8*33177600)) ~/Movies/dv-test/tunnel/lotr-45s.bgra > $f8
$dvs/compare/set DolbyVision 24 12 >/dev/null; sleep 3
$here/blackcover 120 LG & cover=$!; sleep 2
run() { printf "%-28s" "$1:"; shift; env WAIT=1 "$@" perl -e 'alarm 25; exec @ARGV' $here/dvswap $f8 5 2>&1 | grep -E 'frames in' ; }
run "baseline (8 surfaces)"
run "prealloc+prefetch" PREALLOC=1
run "use count" USECOUNT=1
run "fenced swaps" FENCE=1
run "all three" PREALLOC=1 USECOUNT=1 FENCE=1
kill $cover 2>/dev/null
$dvs/compare/set HDR10_RGBFullRange 60 12 >/dev/null; sleep 2; $dvs/compare/set HDR10_RGBFullRange 120 12 >/dev/null
echo "restored HDR10 120 Hz"
