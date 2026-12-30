#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# suisui-mode on a simulated LG C4, from a MacBook Air and a Mac mini: the TV takes the video's mode at its rate, comes
# back to its own afterwards, isn't switched for nothing, and never shows the Mac mini's green picture.
# Usage: modes.sh <suisui-mode linked with sim_modes.m>
set -uo pipefail
tool=$1 top=$(mktemp -d); trap 'rm -rf $top' EXIT
play() { # name mac desktop command rate expected-log
  local dir=$top/$1; mkdir -p $dir
  print -rn -- $3 > $dir/mode
  for c in "$4 $5" back; do
    HOME=$dir CFFIXED_USER_HOME=$dir SUISUI_SIM=$2 SUISUI_SIM_DIR=$dir $tool ${=c} > $dir/said 2>&1 ||
      { echo "$1: $c failed: $(cat $dir/said)" > $dir/bad; return; }
  done
  local log=$(cat $dir/log 2>/dev/null) now=$(cat $dir/mode)
  [[ $log == $6 ]] || echo "$1: switched $log, expected $6" > $dir/bad
  [[ $now == $3 ]] || echo "$1: the TV stayed in $now instead of $3" >> $dir/bad
}
H="HDR10_RGBFullRange 120.000" S="RGBFullRange 60.000"
play air-film    air  $H dolbytv 23.976 "DolbyVision 23.980|$H|" &
play air-50      air  $H dolbytv 25     "DolbyVision 25.000|$H|" &
play air-lldv    air  $H dolby   24     "DolbyVisionLowLatency 24.000|$H|" &
play air-hdr10   air  $S hdr10   24     "HDR10_RGBFullRange 24.000|$S|" &
play air-same    air  $H hdr10   120    "" &
play mini-film   mini $H dolbytv 23.976 "DolbyVision 23.980|YCbCr444LimitedRange 120.000|$H|" &
play mini-sdr    mini $S dolbytv 24     "DolbyVision 24.000|$S|" &
wait
bad=($top/*/bad(N))
(( ! $#bad )) || { cat $bad; exit 1; }
SUISUI_SIM=none SUISUI_SIM_DIR=$top HOME=$top CFFIXED_USER_HOME=$top $tool dolbytv 24 >/dev/null 2>&1 && { echo "no TV accepted"; exit 1; }
echo "MacBook Air and Mac mini with an LG C4: 7 films, right mode each time, desktop mode back, no green picture"
