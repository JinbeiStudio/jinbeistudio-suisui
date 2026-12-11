#!/bin/zsh
# One scored run of the live player on the LG (extended display, nothing else on it): switches to DolbyVision 24 Hz,
# plays <seconds> of a clip through --vo=dvtunnel with the moving debug bar, prints the score, restores HDR10 120 Hz.
# Usage: live-score.sh [seconds] [start] [file] — extra settings come from the environment (SUISUI_*).
here=${0:A:h}; root=${here:h}; dvs=~/Documents/Développement.nosync/jinbeistudio-tv-server/mac-mini/dv-switch
secs=${1:-15}; start=${2:-45}; file=${3:-$HOME/Movies/dv-test/source.mkv}
$dvs/compare/set DolbyVision 24 12 >/dev/null; sleep 3
SUISUI_DEBUG_BAR=${SUISUI_DEBUG_BAR-1} perl -e "alarm $((secs + 25)); exec @ARGV" $root/mpv/${SUISUI_BUILD:-build-dv}/mpv --no-config \
  --msg-level=vo=v --ao=null --display-fps-override=24 --vo=dvtunnel --dvtunnel-cover=$here/${SUISUI_COVER:-blackcover} \
  --dvtunnel-cover-screen=LG --hwdec=${SUISUI_HWDEC:-no} ${=SUISUI_MPV_EXTRA:-} --start=$start --length=$secs "$file" </dev/null 2>&1 | tr '\r' '\n' |
  grep -E "SCORE|HELD|engine [0-9]|refused|rror" | sed 's/^.*\[vo\/dvtunnel\] //'
$dvs/compare/set HDR10_RGBFullRange 60 12 >/dev/null; sleep 2; $dvs/compare/set HDR10_RGBFullRange 120 12 >/dev/null
$here/blackcover 1 LG
