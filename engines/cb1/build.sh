#!/bin/zsh
# Builds the CB1 engine plug-in (../../build/libsuisui-cb1.dylib) and its test tool (bin/engine-tunnel) against the
# FFmpeg and libplacebo build-deps.sh made in ./prefix. Also leaves pkgconfig-players/ for players: they must decode
# with this same FFmpeg (CB1's patches change the Dolby Vision metadata layout the engine reads), and share its
# libplacebo (CB1's additions are off by default), so a process loads one of each.
set -euo pipefail
cd ${0:A:h}
P=$PWD/prefix S=CB1/src OUT=${SUISUI_BUILD:-$PWD/../../build}
mkdir -p gen bin $OUT
CB1_SRC=($S/cb1_master_reference.c $S/cb1_hdr10_expert.c $S/dvbridge_creative.c $S/dvbridge_policy.c $S/dvbridge_placebo.c)
FLAGS=(-O2 -std=gnu11 -Wall -I$P/include -I$S -I$PWD/../../include -I${HOMEBREW_PREFIX:-$(brew --prefix)}/opt/vulkan-headers/include)
LIBS=(-L$P/lib -lavformat -lavcodec -lavutil -lplacebo -Wl,-rpath,$P/lib)
# CB1's FFmpeg and libplacebo for players' pkg-config, with only their own headers.
rm -rf pkgconfig-ffmpeg ffmpeg-include pkgconfig-players players-include; mkdir -p pkgconfig-players players-include
for d in $P/include/lib{av,sw,postproc}*(N) $P/include/libplacebo; do ln -s $d players-include/; done
for f in $P/lib/pkgconfig/lib{av,sw,postproc}*.pc(N) $P/lib/pkgconfig/libplacebo.pc; do
  sed "s|^includedir=.*|includedir=$PWD/players-include|" $f > pkgconfig-players/${f:t}
done
# The engine: loaded by the session with dlopen, its CB1 FFmpeg/libplacebo stay private to it.
# They are linked in, and only the engine's own functions show: nothing clashes with the player's libraries.
hb=${HOMEBREW_PREFIX:-$(brew --prefix)}
static=($P/lib/lib{placebo,avcodec,swresample,avutil}.a)
printf '_suisui_%s\n' create pack destroy > gen/engine.exports
clang $FLAGS -dynamiclib -install_name @rpath/libsuisui-cb1.dylib -o $OUT/libsuisui-cb1.dylib suisui_cb1_engine.c \
  suisui_cb1_rpu.c $S/dvbridge_core.c $S/cb1_master_ipt.c $CB1_SRC $static \
  -Wl,-exported_symbols_list,gen/engine.exports -Wl,-dead_strip \
  -L$hb/lib -L$hb/opt/little-cms2/lib -L$hb/opt/vulkan-loader/lib -L$hb/opt/shaderc/lib -L$hb/opt/dovi_tool/lib \
  -lvulkan -lshaderc_shared -llcms2 -ldovi -lc++ -lz -liconv \
  -framework CoreFoundation -framework CoreVideo -framework CoreMedia -framework VideoToolbox -framework Security
# CB1's enhancement-layer decoder without VAAPI (for profile 7 in the test tool).
env -u PYTHONHOME -u PYTHONPATH python3 -I make-fel-sw.py $S/dvbridge_fel.c gen/dvbridge_fel_sw.c
clang $FLAGS -o bin/engine-tunnel test/engine-tunnel.c gen/dvbridge_fel_sw.c $OUT/libsuisui-cb1.dylib $LIBS -Wl,-rpath,$OUT
echo "CB1 engine built for CB1 $( [[ -d CB1/.git ]] && git -C CB1 rev-parse --short HEAD || cut -c1-7 CB1.pin)"
