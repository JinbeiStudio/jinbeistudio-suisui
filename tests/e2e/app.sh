#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Jinbei Studio (or AIOStreams) built with the recipe's package, on a simulated LG C4: the real app, with a small test
# page in place of its own, plays a film TV-led with the page drawn over it, gives the TV its mode back when the film
# ends, and again when the app is killed mid-film; no cover is left behind. Works on a copy with its own home folder, so
# the installed app and its settings aren't touched. Opens a window for about 15 s. Usage: app.sh <app> <clip>
set -uo pipefail
app=$1 clip=${2:A} here=${0:A:h}
[[ -f $app/Contents/Frameworks/libsuisui.dylib ]] || { echo "no app with Suisui"; exit 77; }
dir=$(mktemp -d); pids=()
trap 'kill $pids 2>/dev/null; rm -rf $dir' EXIT
cp -Rc $app $dir/Test.app || exit 1
in=$dir/Test.app/Contents
$here/../sim/swap_in.sh $in/Frameworks || exit 1
plutil -replace CFBundleIdentifier -string com.jinbeistudio.suisui-test $in/Info.plist
codesign -f -s - $dir/Test.app 2>/dev/null
# The test page: a plain block in the middle of the screen, and the film twice.
port=$((20000 + RANDOM % 20000)); mkdir $dir/web $dir/clip; ln -s $clip $dir/clip/film.mkv
(cd $dir/clip && exec python3 -I -m http.server -b 127.0.0.1 $port >/dev/null 2>&1) & pids+=($!)
cp $in/Resources/web/bridge.js $dir/web/ || exit 1
cat > $dir/web/index.html <<HTML
<!doctype html><title>Suisui test</title>
<style>html,body{margin:0;height:100%;background:transparent}
div{position:fixed;left:35%;top:35%;width:30%;height:30%;background:#808080}</style><div></div>
<script>
const play = () => window.ipc.postMessage(JSON.stringify({type: 'player-load', url: 'http://127.0.0.1:$port/film.mkv'}));
setTimeout(play, 1000); setTimeout(play, 9000);
</script>
HTML
conf="$dir/Library/Application Support/AIOStreams Desktop/mpv"; mkdir -p $conf/script-opts
echo "ao=null" > $conf/mpv.conf
echo "screen=no-such-screen-for-tests" > $conf/script-opts/suisui.conf      # no cover window on a real screen
desktop="HDR10_RGBFullRange 120.000"; print -rn -- $desktop > $dir/mode
HOME=$dir CFFIXED_USER_HOME=$dir SUISUI_SIM=air SUISUI_SIM_DIR=$dir AIOSTREAMS_VIDEO_OUTPUT=mpv \
  $in/MacOS/aiostreams-desktop --web-dir $dir/web > $dir/said 2>&1 & p=$!; pids+=($p)
fail() { echo "$1"; echo "modes: $(cat $dir/log 2>/dev/null)"; cat $dir/figures 2>/dev/null
  grep -hiE "suisui|dvtunnel|error|warn|panick" $dir/said "$dir/Library/Application Support/AIOStreams Desktop/logs/"*.log | tail -12; exit 1; }
until_log() { for i in {1..$2}; do [[ $(cat $dir/log 2>/dev/null) == $1 ]] && return; sleep 0.1; done; return 1; }
once="DolbyVision 24.000|$desktop|"
until_log $once 120 || fail "the film didn't play and end TV-led"
first=$(cat $dir/figures)
until_log "${once}DolbyVision 24.000|" 100 || fail "the second film didn't start"
sleep 1; kill -9 $p; wait $p 2>/dev/null
until_log "$once$once" 50 || fail "the TV stayed in Dolby Vision after the app was killed"
typeset -A f; for kv in ${=first}; do f[${kv%%=*}]=${kv#*=}; done
echo $first
(( f[frames] >= 20 && f[rejected] == 0 && f[refused] <= 1 && f[controller] == 1 )) || fail "the TV refused the app's frames"
(( f[inner] <= 6 && f[outer] > 40 )) || fail "the app's page isn't drawn over the film"
for i in {1..30}; do left=$(pgrep -fl "$dir/Test.app"); [[ -z $left ]] && break; sleep 0.1; done
[[ -z $left ]] || fail "still running: $left"
echo "the app played TV-led with its page over the film; the TV got its mode back, app killed included"
