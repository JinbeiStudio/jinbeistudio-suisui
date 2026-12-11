#!/bin/zsh
# Runs dvscan on the LG in standard Dolby Vision for each variant, capturing what the TV shows and its Dolby register.
# Usage: dvscan-test.sh [frame.bgra]; captures in ~/Movies/dv-test/dvscan/. Restores the desktop mode at the end.
cd ${0:h}
f=${1:-$HOME/Movies/dv-test/bdm-ipt-clean.bgra}; out=~/Movies/dv-test/dvscan; mkdir -p $out
tv() { ssh -tt -o LogLevel=ERROR -o ConnectTimeout=10 ${=TV_SSH:?set TV_SSH to the TV ssh target, e.g. "-i key root@address"} "$1" 2>&1; }
cap() {
  tv "luna-send -n 1 luna://com.webos.service.capture/executeOneShot '{\"path\":\"/tmp/c.png\",\"method\":\"DISPLAY\",\"width\":1920,\"height\":1080,\"format\":\"PNG\"}'" >/dev/null
  scp -q -o LogLevel=ERROR ${=TV_SCP:?set TV_SCP, e.g. "-i key root@address"}:/tmp/c.png $out/$1.png
}
[ -f $out/reference.png ] || ./untunnel $f $out/reference.png >/dev/null
tv 'luna-send -n 1 luna://com.webos.applicationManager/launch "{\"id\":\"com.webos.app.hdmi1\"}"' >/dev/null
../compare/set DolbyVision 60 12; sleep 5
for v in "none window" "none fullscreen" "screen window" "screen fullscreen"; do
  tag=${v// /-}
  ./dvscan $f ${=v[(w)1]} 22 ${v[(w)2]} &
  pid=$!; sleep 10
  osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $pid) to true" >/dev/null 2>&1
  sleep 4
  cap $tag
  ./read-md.sh > $out/$tag-register.txt
  echo "$tag: captured; register $(head -1 $out/$tag-register.txt)"
  wait $pid 2>/dev/null
done
tv "tail -c 400000 /var/log/legacy-log | grep -a -i -E 'isDolbyHDR|dolby' | tail -4" | tr -d '\r' > $out/tv-log.txt
../compare/set HDR10_RGBFullRange 60 12 >/dev/null; sleep 3; ../compare/set HDR10_RGBFullRange 120 12 >/dev/null
echo done
