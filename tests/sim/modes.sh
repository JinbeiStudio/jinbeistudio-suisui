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
# The Dolby sound goes first and is held, so the TV wakes up once with both; the ordinary format comes back last.
play air-atmos   air  $H dolbytv "23.976 truehd" "sound mtc+|DolbyVision 23.980|$H|sound lpcm|" &
play air-ddp     air  $H dolbytv "24 eac3" "sound cc+3|DolbyVision 24.000|$H|sound lpcm|" &
play air-aac     air  $H dolbytv "24 aac" "DolbyVision 24.000|$H|" &
play mini-film   mini $H dolbytv 23.976 "DolbyVision 23.980|YCbCr444LimitedRange 120.000|$H|" &
play mini-sdr    mini $S dolbytv 24     "DolbyVision 24.000|$S|" &
wait
bad=($top/*/bad(N))
(( ! $#bad )) || { cat $bad; exit 1; }
# A film whose sound turns out ordinary: only the sound goes back.
export HOME=$top CFFIXED_USER_HOME=$top; print -rn -- $H > $top/mode
SUISUI_SIM=air SUISUI_SIM_DIR=$top $tool dolbytv 24 truehd >/dev/null; SUISUI_SIM=air SUISUI_SIM_DIR=$top $tool sound back >/dev/null
[[ $(cat $top/log) == "sound mtc+|DolbyVision 24.000|sound lpcm|" ]] || { echo "sound back: $(cat $top/log)"; exit 1; }
# The formats held are the ones our mpv patch asks for, or it would change them during the film.
for f in EAC3 TRUEHD; do
  id=$(sed -En "s/^\\+#define CA_FORMAT_$f +('[^']+').*/\\1/p" ${0:A:h}/../../players/mpv/patches/0001-*.patch)
  [[ -n $id ]] && grep -qF "$id" ${0:A:h}/../../core/sound.h || { echo "mpv's $f format ($id) isn't the one held"; exit 1; }
done
# The player crashes: nobody runs back, and the sound still returns.
rm -f $top/log; SUISUI_SIM=air SUISUI_SIM_DIR=$top zsh -c "$tool dolbytv 25 truehd; true" >/dev/null; sleep 0.5
[[ $(cat $top/log) == *"sound lpcm|" ]] || { echo "after a crash: $(cat $top/log)"; exit 1; }
for none in none unplugged; do
  SUISUI_SIM=$none SUISUI_SIM_DIR=$top $tool hdr10 24 >/dev/null 2>&1 && { echo "no TV accepted ($none)"; exit 1; }
done
SUISUI_SIM=mini SUISUI_SIM_DIR=$top $tool info 2>/dev/null | grep -qx "dolbytv yes" || { echo "Mac mini: Dolby Vision not seen"; exit 1; }
echo "MacBook Air and Mac mini with an LG C4: 10 films, right mode each time, desktop mode back, no green picture"
