#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# The check on the real TV, for what the simulator (tests/run.sh sim) can't vouch for: one film for half a minute, sound on,
# nothing to watch. One film, Dolby sound untouched, covers the picture, the sound and the TV's own view of both.
# Needs the TV plugged in and players/mpv/build.sh.
# Usage: tests/tv/check.sh [film...]   (default: a generated clip; each more film adds half a minute)
#   SUISUI_TV_LOG: a command printing the TV's kernel log live (a rooted LG, over ssh): Dolby Vision is then confirmed
#   by the TV itself.
set -uo pipefail
root=${0:A:h:h:h}; mpv=$root/players/mpv/mpv/build/mpv mode=$root/build/suisui-mode
[[ -x $mpv ]] || { echo "mpv not built (players/mpv/build.sh)"; exit 77; }
[[ $($mode info) == *"dolbytv yes"* ]] || { echo "no Dolby Vision TV plugged in"; exit 77; }
films=($@); (( $# )) || films=($root/tests/clips/out/p81-2160-eac3.mkv)
dir=$(mktemp -d) bad=0
trap '$mode back >/dev/null 2>&1; kill ${tail:-} 2>/dev/null; rm -rf $dir' EXIT
say() { local ok=$1; shift; (( ok )) && echo "  ok    $*" || { echo "  FAIL  $*"; bad=$((bad + 1)); }; }
play() { # seconds allowed, mpv options...
  local s=$1; shift
  perl -e 'alarm shift; exec @ARGV' $s $mpv --no-config --script=$root/tests/tv/measure.lua --loop-file=inf --msg-level=vo=v \
    "$@" </dev/null 2>&1 | tr '\r' '\n' > $dir/log
}
value() { sed -nE "s/.*MEASURE.* ?$1=([^ ]+).*/\1/p" $dir/log | tail -1; }
near() { [[ -n $1 && $1 != none ]] && (( ${1} > ${2} - ${3} && ${1} < ${2} + ${3} )); }
# macOS's own player, so a stuck sound driver is never blamed on Suisui.
sound() {
  perl -e 'alarm 8; exec @ARGV' afplay -v 0.3 /System/Library/Sounds/Glass.aiff >/dev/null 2>&1
  say $((! $?)) "macOS plays sound on the TV, $1"
}

sound "before anything"
if (( bad )); then
  echo "macOS's sound for the TV is stuck before Suisui does anything: restart the Mac, then run this first."; exit 1
fi
for f in $films; do
  if [[ -n ${SUISUI_TV_LOG:-} ]]; then ${=SUISUI_TV_LOG} > $dir/tv 2>/dev/null & tail=$!; sleep 1; fi
  play 50 --script=$root/players/mpv/suisui.lua --script-opts=suisui-mode=$mode --audio-spdif=eac3,truehd $f
  n=${f:t}
  held=$(sed -nE 's/.*SCORE held ([0-9]+) of ([0-9]+) swaps; refresh ([0-9.]+) Hz; repeated ([0-9]+), skipped ([0-9]+).*/\1 \5/p' $dir/log)
  near "$(value picture)" 1 0.02; say $((! $?)) "$n: picture at speed $(value picture), $(value fps) Hz"
  # One hiccup is allowed (another program can cause it, and mpv counts it up to three times); v0.1.3 had 7 in 14 s.
  say $(( ${$(value lost):-99} <= 3 )) "$n: $(value lost) frames lost in 27 s (3 allowed)"
  say $(( ${${held:-99}/ /+} <= 1 )) "$n: frames shown late or never by the Mac: ${held:-nothing shown} (1 allowed)"
  grep -q "AO: \[coreaudio.*spdif-" $dir/log; say $((! $?)) "$n: Dolby sound sent untouched"
  near "$(value sound)" 1 0.02 && near "$(value gap)" 0 0.05; say $((! $?)) "$n: sound at speed $(value sound), $(value gap) s from the picture"
  if [[ -n ${SUISUI_TV_LOG:-} ]]; then
    kill $tail 2>/dev/null
    grep -qE "isDolbyHDR *= *2" $dir/tv; say $((! $?)) "$n: the TV says it is in Dolby Vision"
    grep -qE "\((EAC3|MAT)\)" $dir/tv; say $((! $?)) "$n: the TV says it receives Dolby sound"
  fi
done
sound "after the film"
echo; (( bad )) && echo "$bad problem(s)" || echo "all good on the real TV"
exit $(( bad > 0 ))
