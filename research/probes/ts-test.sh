#!/bin/zsh
# Compares swaps without and with macOS/tvOS's compositor timing (kind 1 = target presentation time), on the LG as an
# extended display: first the bare one-surface loop (dvswap), then the live player (live-score.sh, moving debug bar).
here=${0:A:h}; dvs=~/Documents/Développement.nosync/jinbeistudio-tv-server/mac-mini/dv-switch
f1=${1:-/tmp/suisui-f1.bgra}
[[ -f $f1 ]] || head -c 33177600 ~/Movies/dv-test/tunnel/lotr-45s.bgra > $f1
$here/blackcover 60 LG & cover=$!; sleep 1
$dvs/compare/set DolbyVision 24 12 >/dev/null; sleep 3
for v in base ca; do
  printf "dvswap %-5s held: " $v
  env WAIT=1 ${${v:#base}:+TS=ca} perl -e 'alarm 25; exec @ARGV' $here/dvswap $f1 12 2>&1 | grep -c HELD
done
kill $cover 2>/dev/null
$dvs/compare/set HDR10_RGBFullRange 60 12 >/dev/null; sleep 2; $dvs/compare/set HDR10_RGBFullRange 120 12 >/dev/null
for v in off on; do printf "player timestamps %-3s: " $v; SUISUI_TS=$v $here/live-score.sh 15 | grep SCORE; done
