#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# A player with another FFmpeg than CB1's (Homebrew's here) gets the same tunnel frames, byte for byte: through the
# engine alone, and without a raw RPU it is refused rather than wrong. Usage: any_ffmpeg.sh <root> <clip>...
set -uo pipefail
root=$1; shift
hb=$(brew --prefix ffmpeg 2>/dev/null) P=$root/engines/cb1/prefix engine=$root/build/libsuisui-cb1.dylib
[[ -d $hb/include/libavcodec ]] || { echo "no Homebrew FFmpeg"; exit 77; }
dir=$(mktemp -d); trap 'rm -rf $dir' EXIT
for w in cb1:$P brew:$hb; do
  p=${w#*:}
  clang -O1 -I$root/include -I$p/include -o $dir/${w%%:*} ${0:A:h}/any_ffmpeg.c -L$p/lib -lavformat -lavcodec -lavutil \
    -Wl,-rpath,$p/lib || exit 1
done
otool -L $dir/brew | grep -q "$P" && { echo "both use CB1's FFmpeg"; exit 1; }
for clip in $@; do
  want=$($dir/cb1 $engine $clip 0 6 dovi 2>$dir/err) || { cat $dir/err; exit 1; }
  for how in "cb1 rpu" "brew rpu" "brew both"; do
    got=$($dir/${=how%% *} $engine $clip 0 6 ${how##* } 2>$dir/err)
    [[ $got == $want ]] || { echo "${clip:t}, $how: $got, expected $want"; cat $dir/err; exit 1; }
  done
  echo "${clip:t}: $want with either FFmpeg"
done
$dir/brew $engine $1 0 1 dovi 2>$dir/err; r=$?
(( r == 3 )) || { echo "another FFmpeg's metadata without its RPU wasn't refused ($r)"; exit 1; }
