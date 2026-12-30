#!/bin/zsh
# Runs Suisui's tests: ./run.sh [unit] [engine] [sim] [webkit] [e2e] [kit] [recipe] (all by default). Each test is a program:
# exit 0 = passed, 77 = skipped (what it needs isn't here: a GPU, a window server, a sample), anything else = failed. Unit tests are built
# with the address and undefined-behaviour sanitizers. None of this replaces a test on a real TV (docs/tv-checklist.md).
set -uo pipefail
cd ${0:A:h}
root=${PWD:h} out=$root/build/test
mkdir -p $out
groups=($@)
(( $# )) || groups=(unit engine sim webkit e2e kit recipe)
passed=0 skipped=0 failed=()
# A virtual Mac (GitHub's) stalls too often to keep real time: tests check there what they can but smoothness.
[[ $(sysctl -n kern.hv_vmm_present 2>/dev/null) != 1 ]] || export SUISUI_VIRTUAL_MAC=1
CFLAGS=(-g -O1 -std=gnu11 -Wall -Wextra -Wno-unused-parameter -I$root/include)
SAN=(-fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer)

# Whether the engine can run on this machine (a GPU it can use): the e2e and kit groups need it.
engine_runs() {
  local P=$root/engines/cb1/prefix
  [[ -f $root/build/libsuisui-cb1.dylib ]] || { echo "engine not built" > $out/engine-probe.log; return 1; }
  [[ -x $out/engine_test ]] || clang $CFLAGS -I$P/include -o $out/engine_test engine/engine_test.c -L$P/lib -lavutil \
    -Wl,-rpath,$P/lib >/dev/null 2>&1
  $out/engine_test $root/build/libsuisui-cb1.dylib references/engine-cb1.sha256 --probe > $out/engine-probe.log 2>&1
}

check() { # name command...
  local name=$1; shift
  local log=$out/$name.log
  "$@" > $log 2>&1
  local r=$?
  (( r > 128 )) && echo "killed by signal $((r - 128))" >> $log
  (( r != 0 && r != 77 )) && echo "exit status $r" >> $log
  case $r in
    0) passed=$((passed + 1)); echo "  ok    $name" ;;
    77) skipped=$((skipped + 1)); echo "  skip  $name ($(tail -1 $log))" ;;
    *) failed+=($name); echo "  FAIL  $name"; sed 's/^/        /' $log | tail -25 ;;
  esac
}
build() { # what it builds is in the log if it fails
  "$@" > $out/build.log 2>&1 || { echo "build failed: $*"; cat $out/build.log; exit 1; }
}

for g in $groups; do
  echo "$g"
  case $g in
    unit)
      build clang $CFLAGS -dynamiclib -o $out/libfake-engine.dylib unit/fake_engine.c
      build clang $CFLAGS -dynamiclib -o $out/libfake-overlay.dylib unit/fake_overlay.c
      build clang $CFLAGS $SAN -o $out/session_test unit/session_test.c $root/core/suisui_session.c \
        $root/core/suisui_display.c -framework IOKit -framework IOSurface -framework CoreGraphics \
        -framework CoreFoundation -F/System/Library/PrivateFrameworks -framework IOMobileFramebuffer
      check session $out/session_test $out/libfake-engine.dylib $out/libfake-overlay.dylib
      build clang $CFLAGS $SAN -I$root/core -o $out/display_pick_test unit/display_pick_test.c
      check display-pick $out/display_pick_test
      build clang $CFLAGS $SAN -I$root/core -o $out/edid_dv_test unit/edid_dv_test.c
      check edid-dv $out/edid_dv_test
      build clang $CFLAGS $SAN -I$root/core -o $out/mode_pick_test unit/mode_pick_test.c
      check mode-pick $out/mode_pick_test
      check older-macos unit/older_macos.sh $root/build/libsuisui.dylib
      ;;
    engine)
      P=$root/engines/cb1/prefix
      if [[ ! -f $root/build/libsuisui-cb1.dylib ]]; then
        echo "  skip  (engine not built: ../build.sh)"; skipped=$((skipped + 1)); continue
      fi
      build clang $CFLAGS -I$P/include -o $out/engine_test engine/engine_test.c -L$P/lib -lavutil -Wl,-rpath,$P/lib
      check engine-cb1 $out/engine_test $root/build/libsuisui-cb1.dylib references/engine-cb1.sha256
      ;;
    sim)
      # The owner's setups, simulated: an LG C4 on a MacBook Air M1 and on a Mac mini M4 (tests/sim/).
      P=$root/engines/cb1/prefix chip=(sim/sim_chip.c sim/sim_tv.c $root/core/suisui_display.c)
      fw=(-framework IOKit -framework IOSurface -framework CoreGraphics -framework CoreFoundation)
      build clang $CFLAGS -Isim -o $out/sim_timing_test sim/sim_timing_test.c $chip $fw
      build clang -fobjc-arc $CFLAGS -I$root/core -o $out/suisui-mode-sim $root/core/mode.m sim/sim_modes.m \
        -framework Foundation -framework CoreGraphics
      check sim-controllers $out/sim_timing_test controllers
      check sim-faults $out/sim_timing_test faults
      check sim-modes sim/modes.sh $out/suisui-mode-sim
      check sim-23.976 $out/sim_timing_test steady 23.976
      check sim-25 $out/sim_timing_test steady 25
      check sim-59.94 $out/sim_timing_test steady 59.94
      if [[ -d $P/include/libavcodec && -d clips/out ]]; then
        build clang $CFLAGS -Isim -I$P/include -o $out/sim_signal_test sim/sim_signal_test.c $chip \
          $root/core/suisui_session.c $fw -L$P/lib -lavformat -lavcodec -lavutil -Wl,-rpath,$P/lib
        for c in p81-2160 p5-2160; do check sim-signal-${c%-*} $out/sim_signal_test $root/build/libsuisui-cb1.dylib clips/out/$c.mkv; done
      fi
      ;;
    webkit)
      build clang -g -O1 -fobjc-arc -Wall -I$root/include -o $out/webkit_test webkit/webkit_test.m \
        -framework Cocoa -framework WebKit
      check webkit-overlay $out/webkit_test $root/build/libsuisui-webkit.dylib
      check webkit-snapshots env SUISUI_SNAPSHOTS=1 $out/webkit_test $root/build/libsuisui-webkit.dylib
      ;;
    e2e)
      mpv=$root/players/mpv/mpv/build/mpv clips=$PWD/clips/out
      check cover-restore e2e/cover_restore.sh $root/build/suisui-cover
      if ! engine_runs; then echo "  skip  e2e ($(cat $out/engine-probe.log | tail -1))"; skipped=$((skipped + 1)); continue; fi
      [[ -d $clips ]] || build clips/make-clips.sh
      check mpv-p81-4k e2e/mpv_play.sh $mpv $clips/p81-2160.mkv 2
      check mpv-p81-1080p e2e/mpv_play.sh $mpv $clips/p81-1080.mkv 2
      check mpv-p5-4k e2e/mpv_play.sh $mpv $clips/p5-2160.mkv 2
      check mpv-p84-4k e2e/mpv_play.sh $mpv $clips/p84-2160.mkv 2
      check mpv-p82-4k e2e/mpv_play.sh $mpv $clips/p82-2160.mkv 2
      check mpv-osd-overlay e2e/mpv_play.sh $mpv $clips/p81-2160.mkv 2 osd
      # Frame rates: each frame once at the film's own rate; a 24 fps film at 60 Hz in the 3:2 rhythm.
      check rate-23.976 e2e/mpv_rate.sh $mpv $clips/p81-2160-23976.mkv 23.976 1
      check rate-25 e2e/mpv_rate.sh $mpv $clips/p81-2160-25.mkv 25 1
      check rate-29.97 e2e/mpv_rate.sh $mpv $clips/p81-2160-2997.mkv 29.97 1
      check rate-50 e2e/mpv_rate.sh $mpv $clips/p81-1080-50.mkv 50 1
      check rate-59.94 e2e/mpv_rate.sh $mpv $clips/p81-1080-5994.mkv 59.94 1
      check rate-24-at-60 e2e/mpv_rate.sh $mpv $clips/p81-2160.mkv 60 2.5
      check rate-24-passthrough e2e/mpv_rate.sh $mpv $clips/p81-2160-eac3.mkv 24 1 passthrough
      check mpv-hwdec e2e/mpv_hwdec.sh $mpv $clips/p81-2160.mkv 0
      check mpv-hwdec-p7 e2e/mpv_hwdec.sh $mpv ${SUISUI_P7_CLIP:-$HOME/Movies/dv-test/avatar-p7.mkv} 30 el
      check mpv-chroma e2e/mpv_chroma.sh $mpv $clips/p81-2160-topleft.mkv
      check mpv-image-subs e2e/mpv_image_subs.sh $mpv $clips/p81-2160.mkv
      check mpv-pause-osd e2e/mpv_pause.sh $mpv $clips/p81-1080.mkv
      check mpv-script e2e/mpv_script.sh $mpv $clips/p81-2160.mkv $clips/plain.mkv
      # Profile 7 needs a real dual-layer stream (none can be generated): SUISUI_P7_CLIP, skipped without one.
      check mpv-p7-fel e2e/mpv_play.sh $mpv ${SUISUI_P7_CLIP:-$HOME/Movies/dv-test/avatar-p7.mkv} 2 el
      # Players with their own FFmpeg.
      check any-ffmpeg e2e/any_ffmpeg.sh $root $clips/p81-2160.mkv $clips/p5-2160.mkv $clips/p84-2160.mkv
      check mpv-any-ffmpeg e2e/mpv_any_ffmpeg.sh $mpv ${mpv:h:h}/build-system/mpv $clips/plain.mkv 0 $clips/p81-2160.mkv
      check mpv-any-ffmpeg-p7 e2e/mpv_any_ffmpeg.sh $mpv ${mpv:h:h}/build-system/mpv $clips/plain.mkv 30 \
        ${SUISUI_P7_CLIP:-$HOME/Movies/dv-test/avatar-p7.mkv}
      ;;
    kit)
      if ! engine_runs; then echo "  skip  kit ($(cat $out/engine-probe.log | tail -1))"; skipped=$((skipped + 1)); continue; fi
      # Each packaged kit in dist/ (players/mpv/package.sh), or SUISUI_KIT.
      kits=(${SUISUI_KIT:-$root/dist/suisui-libmpv-*-macos-arm64(N/)})
      (( ${#kits} )) || { echo "  skip  kit (none packaged)"; skipped=$((skipped + 1)); continue; }
      for k in $kits; do check kit-${${k:t}#suisui-libmpv-} e2e/kit.sh $k $PWD/clips/out/p81-2160.mkv; done
      ;;
    recipe)
      if ! engine_runs; then echo "  skip  recipe ($(cat $out/engine-probe.log | tail -1))"; skipped=$((skipped + 1)); continue; fi
      # The AIOStreams recipe's latest package (players/mpv/aiostreams/package.sh) or SUISUI_ADDON, then an app built with
      # it: SUISUI_APP.
      packages=(${SUISUI_ADDON:-} $root/dist/suisui-addon-aiostreams-*-macos-arm64(N/om))
      check recipe-aiostreams e2e/recipe.sh ${packages[1]:-none} $PWD/clips/out/p81-2160.mkv
      [[ -z ${SUISUI_APP:-} ]] || check recipe-app e2e/app.sh $SUISUI_APP $PWD/clips/out/p81-2160.mkv
      ;;
    *) echo "  (unknown group: $g)" ;;
  esac
done
echo "$passed passed, $skipped skipped, ${#failed} failed${failed:+: $failed}"
echo "passed=$passed skipped=$skipped failed=${#failed}" > $out/summary
(( ${#failed} == 0 ))
