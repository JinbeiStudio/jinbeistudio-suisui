#!/bin/zsh
# End to end: players/mpv/suisui.lua sends a Dolby Vision film to --vo=dvtunnel on its own, switches the TV's mode at
# the film's frame rate before the first frame and back after it, and leaves other files alone. The mode program is a
# stand-in that only records its arguments. Usage: mpv_script.sh <mpv> <dv clip> <non-dv clip>. MIT licence.
set -uo pipefail
mpv=$1 dv=$2 plain=$3
[[ -x $mpv ]] || { echo "mpv not built (players/mpv/build.sh)"; exit 77; }
[[ -f $dv && -f $plain ]] || { echo "clips missing"; exit 77; }
dir=$(mktemp -d)
printf '#!/bin/sh\necho "$*" >> %s/modes\n' $dir > $dir/mode && chmod +x $dir/mode
script=${0:A:h:h:h}/players/mpv/suisui.lua
run() { $mpv --no-config --script=$script --script-opts=suisui-mode=$dir/mode --dvtunnel-headless \
          --ao=null --vo=null --length=1 $1 2>&1; }
log=$(run $dv)
echo $log | grep -q "Dolby Vision tunnel output" || { echo "the film didn't go to the dvtunnel output"; echo $log | tail -5; exit 1; }
[[ "$(cat $dir/modes)" == $'dolbytv 24.000\nback' ]] || { echo "mode switches: $(cat $dir/modes | tr '\n' '|')"; exit 1; }
rm -f $dir/modes
# Sound passed through: the script picks display-vdrop, as display-resample can't resample it.
eac3=${dv:h}/p81-2160-eac3.mkv
if [[ -f $eac3 ]]; then
  log=$($mpv --no-config --script=$script --script-opts=suisui-mode=$dir/mode --dvtunnel-headless --ao=null --vo=null \
        --audio-spdif=eac3 --length=1 --msg-level=cplayer=v $eac3 2>&1)
  echo $log | grep -q 'video-sync="display-vdrop"' || { echo "passthrough kept display-resample"; exit 1; }
  rm -f $dir/modes
fi
log=$(run $plain)
echo $log | grep -q "Dolby Vision tunnel output" && { echo "a file without Dolby Vision went to the dvtunnel output"; exit 1; }
[[ ! -f $dir/modes ]] || { echo "the mode was switched for a file without Dolby Vision"; exit 1; }
rm -rf $dir
echo "film TV-led with the switch and the switch back; plain file untouched"
