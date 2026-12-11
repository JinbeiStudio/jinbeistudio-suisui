#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# End to end: while paused, an on-screen message must reach the TV (the paused frame is packed again with it, into a
# free surface), and a pause with nothing new must pack nothing. Usage: mpv_pause.sh <mpv> <clip>. Exit 77 without them.
set -uo pipefail
mpv=$1 clip=$2
[[ -x $mpv ]] || { echo "mpv not built (players/mpv/build.sh)"; exit 77; }
[[ -f $clip ]] || { echo "no clip at $clip"; exit 77; }
dir=$(mktemp -d)
packed() { # message or not -> frames packed
  cat > $dir/pause.lua <<LUA
mp.add_timeout(1.0, function() if "$1" == "yes" then mp.osd_message("PAUSED", 5) end end)
mp.add_timeout(1.8, function() mp.command("quit") end)
LUA
  # Paused from the first frame, so both runs pack the same frames before the message (no timing involved).
  $mpv --no-config --vo=dvtunnel --dvtunnel-headless --hwdec=no --ao=null --pause --script=$dir/pause.lua $clip 2>&1 |
    sed -nE 's/.*engine .* ms per frame .*, ([0-9]+) frames .*/\1/p'
}
quiet=$(packed no) message=$(packed yes)
rm -rf $dir
[[ -n $quiet && -n $message ]] || { echo "no figures: playback didn't reach the engine"; exit 1; }
echo "packed $quiet frames with a quiet pause, $message with a message while paused"
(( message > quiet )) || { echo "the message while paused never reached the TV"; exit 1; }
(( message - quiet <= 3 )) || { echo "a still picture was packed again and again"; exit 1; }
