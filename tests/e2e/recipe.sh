#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# The AIOStreams recipe's package on a simulated LG C4 (tests/sim/), laid over their published libraries as an app does:
# a film plays TV-led from a MacBook Air M1 and a Mac mini M4, the TV accepts every frame, and it gets its mode back,
# also when the app dies mid-film. Usage: recipe.sh <suisui-addon-aiostreams folder> <clip>. Exit 77: not packaged.
set -uo pipefail
kit=$1 clip=$2 here=${0:A:h}
theirs=${AIOSTREAMS_LIBS:-$HOME/Library/Caches/suisui/aiostreams-libs}/out/$(cat $kit/AIOSTREAMS_LIBS 2>/dev/null)/lib
[[ -f $kit/lib/libmpv.2.dylib && -d $theirs ]] || { echo "no package (players/mpv/aiostreams/package.sh)"; exit 77; }
dir=$(mktemp -d); trap 'rm -rf $dir' EXIT
mkdir $dir/lib; cp $theirs/*.dylib $dir/lib/; cp -f $kit/lib/* $dir/lib/
$here/../sim/swap_in.sh $dir/lib || exit 1
clang -O1 -I$here/../../players/mpv/mpv/include -o $dir/play $here/recipe_play.c $dir/lib/libmpv.2.dylib \
  -Wl,-rpath,$dir/lib || exit 1
desktop="HDR10_RGBFullRange 120.000"
play() { # name mac how expected-modes expected-controller
  local d=$dir/$1; mkdir $d; print -rn -- $desktop > $d/mode
  HOME=$d CFFIXED_USER_HOME=$d SUISUI_SIM=$2 SUISUI_SIM_DIR=$d $dir/play $clip $kit/suisui.lua $dir/lib/suisui-mode $3 \
    > $d/said 2>&1 || echo "$1: the player failed" >> $d/bad
  if grep -q "no Vulkan device" $d/said; then touch $dir/no-gpu; return; fi
  for i in {1..40}; do [[ $(cat $d/mode) == $desktop ]] && break; sleep 0.1; done     # the cover restores a dead app's
  typeset -A f; for kv in $(cat $d/figures 2>/dev/null); do f[${kv%%=*}]=${kv#*=}; done
  echo "$1: $(cat $d/figures 2>/dev/null)"
  (( ${f[frames]:-0} >= 20 )) || echo "$1: ${f[frames]:-0} frames reached the TV" >> $d/bad
  # The last frame is kept up while the TV changes mode, so one may come too late.
  (( ${f[rejected]:-9} == 0 && ${f[refused]:-9} <= 1 && ${f[wrong_mode]:-9} <= 1 )) || echo "$1: frames the TV refused" >> $d/bad
  [[ ${f[controller]:-} == $5 ]] || echo "$1: wrong display controller" >> $d/bad
  [[ $(cat $d/log 2>/dev/null) == $4 ]] || echo "$1: modes $(cat $d/log 2>/dev/null), expected $4" >> $d/bad
  [[ ! -f $d/bad ]] || tail -5 $d/said >> $d/bad
}
back="$desktop|"
play air      air  end "DolbyVision 24.000|$back" 1 &
play air-dies air  die "DolbyVision 24.000|$back" 1 &
wait
play mini     mini end "DolbyVision 24.000|YCbCr444LimitedRange 120.000|$back" 0
# A TV left in its own mode takes nothing: otherwise this test would prove nothing.
mkdir $dir/still; print -rn -- $desktop > $dir/still/mode
HOME=$dir/still CFFIXED_USER_HOME=$dir/still SUISUI_SIM=air SUISUI_SIM_DIR=$dir/still $dir/play $clip $kit/suisui.lua \
  /usr/bin/true end >/dev/null 2>&1
grep -q "^frames=0 " $dir/still/figures 2>/dev/null || [[ -f $dir/no-gpu ]] || { echo "frames shown outside Dolby Vision"; exit 1; }
[[ ! -f $dir/no-gpu ]] || { echo "no GPU here"; exit 77; }
bad=($dir/*/bad(N)); (( ! $#bad )) || { cat $bad; exit 1; }
echo "played TV-led on both simulated Macs; the TV got its mode back, app killed included"
