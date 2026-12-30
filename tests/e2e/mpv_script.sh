#!/bin/zsh
# End to end: players/mpv/suisui.lua sends a Dolby Vision film to --vo=dvtunnel on its own, switches the TV's mode at
# the film's frame rate before the first frame and back after it. Other videos get match content (HDR10 or SDR at
# their rate, as Kodi), unless turned off. When the TV offers
# only low-latency Dolby Vision (or output=lldv), mpv maps the film to the TV's target with bt.2390 instead, the target
# stays pinned, and everything is restored after. The mode program is a stand-in that records its arguments and
# answers `info` as each case needs. Usage: mpv_script.sh <mpv> <dv clip> <non-dv clip>.
set -uo pipefail
mpv=$1 dv=$2 plain=$3
[[ -x $mpv ]] || { echo "mpv not built (players/mpv/build.sh)"; exit 77; }
[[ -f $dv && -f $plain ]] || { echo "clips missing"; exit 77; }
dir=$(mktemp -d)
printf '#!/bin/sh\necho "$*" >> %s/modes\n[ "$1" = info ] && cat %s/info\nexit 0\n' $dir $dir > $dir/mode && chmod +x $dir/mode
script=${0:A:h:h:h}/players/mpv/suisui.lua
# Prints mpv's mapping while the film plays (after an app-like rewrite of target-peak) and once it has ended.
cat > $dir/probe.lua <<'LUA'
mp.add_timeout(0.3, function() mp.set_property("target-peak", "400") end)
mp.add_timeout(0.6, function() print("during: " .. mp.get_property("target-peak") .. " " .. mp.get_property("tone-mapping")) end)
mp.register_event("shutdown", function() print("after: " .. mp.get_property("target-peak") .. " " .. mp.get_property("tone-mapping")) end)
LUA
run() { # clip [script-opts]
  $mpv --no-config --script=$script --script=$dir/probe.lua --script-opts=suisui-mode=$dir/mode${2:+,$2} \
    --dvtunnel-headless --ao=null --vo=null --length=1 $1 2>&1; }
switches() { cat $dir/modes 2>/dev/null | tr '\n' '|'; rm -f $dir/modes; }

# A TV offering TV-led: the film goes to the dvtunnel output.
printf 'dolbytv yes\ndolby yes\npeak 1037\n' > $dir/info
log=$(run $dv)
echo $log | grep -q "Dolby Vision tunnel output" || { echo "the film didn't go to the dvtunnel output"; echo $log | tail -5; exit 1; }
[[ $(switches) == 'info|dolbytv 24.000|back|' ]] || { echo "TV-led mode switches wrong"; exit 1; }

# A TV offering only low-latency: mpv maps to its EDID target with bt.2390, pinned, then restored.
printf 'dolbytv no\ndolby yes\npeak 1037.4\n' > $dir/info
log=$(run $dv)
echo $log | grep -q "Dolby Vision tunnel output" && { echo "low-latency went to the dvtunnel output"; exit 1; }
echo $log | grep -q "mapped by mpv to 1037 nits with bt.2390" || { echo "low-latency not set up"; echo $log | tail -5; exit 1; }
echo $log | grep -q "during: 1037.* bt.2390" || { echo "target not pinned: $(echo $log | grep during)"; exit 1; }
echo $log | grep -q "after: auto auto" || { echo "not restored: $(echo $log | grep after)"; exit 1; }
[[ $(switches) == 'info|dolby 24.000|back|' ]] || { echo "low-latency mode switches wrong"; exit 1; }

# output=lldv on a TV offering both, with a chosen target.
printf 'dolbytv yes\ndolby yes\npeak 1037\n' > $dir/info
log=$(run $dv suisui-output=lldv,suisui-lldv_peak=600)
echo $log | grep -q "mapped by mpv to 600 nits" || { echo "output=lldv / lldv_peak ignored"; echo $log | tail -3; exit 1; }
[[ $(switches) == 'info|dolby 24.000|back|' ]] || { echo "output=lldv mode switches wrong"; exit 1; }

# No EDID target: 1000 nits. No Dolby Vision mode at all: nothing switched, mpv as usual.
printf 'dolbytv no\ndolby yes\nedid unavailable\n' > $dir/info
log=$(run $dv)
echo $log | grep -q "mapped by mpv to 1000 nits" || { echo "no fallback target"; exit 1; }
switches >/dev/null
printf 'dolbytv no\ndolby no\n' > $dir/info
log=$(run $dv)
echo $log | grep -qE "Dolby Vision tunnel output|mapped by mpv" && { echo "Suisui took the film on a TV without Dolby Vision"; exit 1; }
# Its HDR10 base is still matched, as any HDR10 video.
[[ $(switches) == 'info|hdr10 24.000|back|' ]] || { echo "no HDR10 match on a TV without Dolby Vision"; exit 1; }
printf 'dolbytv yes\ndolby yes\n' > $dir/info
# Sound passed through: the script picks display-vdrop, as display-resample can't resample it.
eac3=${dv:h}/p81-2160-eac3.mkv
if [[ -f $eac3 ]]; then
  # The TV gets the sound's format along with its mode, and the film's sound goes to it by name.
  printf 'dolbytv yes\ndolby yes\nsound C4-0\n' > $dir/info
  log=$($mpv --no-config --script=$script --script-opts=suisui-mode=$dir/mode --dvtunnel-headless --ao=null --vo=null \
        --audio-spdif=eac3 --length=1 --msg-level=cplayer=v $eac3 2>&1)
  echo $log | grep -q 'video-sync="display-vdrop"' || { echo "passthrough kept display-resample"; exit 1; }
  echo $log | grep -q 'audio-device="coreaudio/C4-0"' || { echo "the sound wasn't sent to the TV"; exit 1; }
  [[ $(switches) == 'info|dolbytv 24.000 eac3|back|' ]] || { echo "the sound's format didn't go with the mode"; exit 1; }
fi
log=$(run $plain)
echo $log | grep -q "Dolby Vision tunnel output" && { echo "a file without Dolby Vision went to the dvtunnel output"; exit 1; }
# Match content (on by default): SDR at its rate, HDR10 at its rate, then back; each half alone; off.
[[ $(switches) == 'sdr 24.000|back|' ]] || { echo "SDR video not matched"; exit 1; }
hdr10=${dv:h}/hdr10-25.mkv
if [[ -f $hdr10 ]]; then
  run $hdr10 >/dev/null
  [[ $(switches) == 'hdr10 25.000|back|' ]] || { echo "HDR10 video not matched"; exit 1; }
  run $hdr10 suisui-match_rate=no >/dev/null
  [[ $(switches) == 'hdr10 0.000|back|' ]] || { echo "match_rate=no ignored"; exit 1; }
  run $hdr10 suisui-match_range=no >/dev/null
  [[ $(switches) == 'rate 25.000|back|' ]] || { echo "match_range=no ignored"; exit 1; }
fi
run $plain suisui-match_range=no,suisui-match_rate=no >/dev/null
[[ ! -f $dir/modes ]] || { echo "the mode was switched with match content off"; exit 1; }
rm -rf $dir
echo "TV-led with its switches; low-latency mapped to the TV target, pinned and restored; match content for other videos (range and rate, each optional)"
