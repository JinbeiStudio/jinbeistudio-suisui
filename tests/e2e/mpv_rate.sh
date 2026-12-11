#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# End to end: a film at its own frame rate on a (simulated) screen at a given refresh, with mpv's display sync, as
# Kodi's "sync playback to display". Usage: mpv_rate.sh <mpv> <clip> <refresh Hz> <frames per refresh> [passthrough]
#   passthrough: sound sent on as E-AC-3 (Atmos-style), with the video sync suisui.lua picks then (display-vdrop)
#   frames per refresh 1: each frame shown once (film rate = refresh); 2.5: a 24 fps film at 60 Hz (3:2)
# Checks the measured refresh, that no frame is skipped, and how often each frame is shown. Exit 77 without mpv/clip.
set -uo pipefail
mpv=$1 clip=$2 hz=$3 per=$4 pass=${5:-}
sync=(--video-sync=display-resample)
[[ $pass == passthrough ]] && sync=(--video-sync=display-vdrop --audio-spdif=eac3)
[[ -x $mpv ]] || { echo "mpv not built (players/mpv/build.sh)"; exit 77; }
[[ -f $clip ]] || { echo "no clip at $clip"; exit 77; }
# mpv's own estimate of the display rate comes from the output's timing (vo get_vsync): it must match the screen.
probe=$(mktemp).lua
echo 'mp.add_timeout(2.5, function() print("estimated-display-fps " .. (mp.get_property("estimated-display-fps") or "none") .. " sync " .. mp.get_property("display-sync-active", "no")) end)' > $probe
log=$($mpv --no-config --vo=dvtunnel --dvtunnel-headless --dvtunnel-refresh=$hz $sync --script=$probe \
      --hwdec=no --ao=null --length=3 $clip 2>&1)
score=$(echo $log | sed -nE 's/.*SCORE held ([0-9]+) of ([0-9]+) swaps; refresh ([0-9.]+) Hz; repeated ([0-9]+), skipped ([0-9]+).*/\1 \2 \3 \4 \5/p')
rm -f $probe
estimated=$(echo $log | sed -nE 's/.*estimated-display-fps ([0-9.]+).*/\1/p')
echo $log | grep -q "sync yes" || { echo "mpv's display sync isn't active"; exit 1; }
packed=$(echo $log | sed -nE 's/.*engine .* ms per frame .*, ([0-9]+) frames .*/\1/p')
[[ -n $score && -n $packed ]] || { echo "no figures: playback didn't reach the display"; echo $log | tail -5; exit 1; }
read held swaps measured repeats skipped <<< $score
echo "$packed frames on $swaps refreshes at $measured Hz (mpv estimates ${estimated:-none}); repeated $repeats, skipped $skipped"
[[ -n $estimated ]] && python3 -c "import sys; e,h=map(float,sys.argv[1:]); assert abs(e-h)/h < 0.01, f'mpv estimates {e} Hz for a {h} Hz screen'" $estimated $hz || { [[ -n $estimated ]] && exit 1; echo "mpv gave no display estimate"; exit 1; }
python3 - $hz $measured $per $packed $swaps $skipped $repeats <<'PY' || exit 1
import sys
hz, measured, per, packed, swaps, skipped, repeats = map(float, sys.argv[1:])
assert abs(measured - hz) / hz < 0.005, f"measured refresh {measured} Hz, expected {hz}"
assert skipped == 0, f"{skipped:.0f} frames skipped"
assert packed > 0
ratio = swaps / packed
assert abs(ratio - per) < 0.15, f"{ratio:.2f} refreshes per frame, expected {per}"
if per == 1: assert repeats <= 6, f"{repeats:.0f} frames shown twice"
PY
