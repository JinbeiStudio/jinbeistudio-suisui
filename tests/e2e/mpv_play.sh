#!/bin/zsh
# End to end: the patched mpv plays a Dolby Vision clip through --vo=dvtunnel with the display headless, and every
# frame must reach the engine and be packed. Usage: mpv_play.sh <mpv> <clip> <seconds> [osd|el]
#   osd: an on-screen message must travel as an overlay into a packed frame
#   el:  every frame must carry its profile 7 enhancement layer
# Exit 77 when mpv or the clip isn't there. MIT licence.
set -uo pipefail
mpv=$1 clip=$2 secs=$3 mode=${4:-}
[[ -x $mpv ]] || { echo "mpv not built (players/mpv/build.sh)"; exit 77; }
[[ -f $clip ]] || { echo "no clip at $clip"; exit 77; }
dump=$(mktemp -u).raw
args=(--no-config --vo=dvtunnel --dvtunnel-headless --dvtunnel-dump=$dump --hwdec=no --ao=null --length=$secs)
[[ $mode == osd ]] && args+=(--osd-level=3 --osd-msg3=SUISUI)
log=$($mpv $args $clip 2>&1)
echo $log | grep -E "dvtunnel|Suisui" | grep -v "^AV:"
frames=$(echo $log | sed -nE 's/.*engine .* ms per frame .*, ([0-9]+) frames \(([0-9]+) with an enhancement layer\).*/\1 \2/p')
want=$(( secs * 24 - 1 ))
[[ -n $frames ]] || { echo "no engine figures: playback didn't reach the engine"; exit 1; }
read packed with_el <<< $frames
(( packed >= want )) || { echo "only $packed frames packed, expected at least $want"; exit 1; }
echo $log | grep -q "refused" && { echo "the engine refused frames"; exit 1; }
if [[ $mode == osd ]]; then
  [[ -s $dump ]] || { echo "no packed frame carried the on-screen message"; exit 1; }
  rm -f $dump
fi
if [[ $mode == el ]]; then
  (( with_el == packed )) || { echo "$with_el of $packed frames had their enhancement layer"; exit 1; }
fi
echo "$packed frames packed${with_el:+, $with_el with an enhancement layer}"
