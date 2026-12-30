#!/bin/zsh
# Builds core into ../build: libsuisui.dylib (display + session), suisui-cover (hides the desktop on the TV during the
# film) and suisui-mode (puts the TV in its Dolby Vision mode at the film's frame rate, and back).
set -euo pipefail
cd ${0:A:h}
OUT=${SUISUI_BUILD:-$PWD/../build}
mkdir -p $OUT
FLAGS=(-O2 -std=gnu11 -Wall -Wextra -Wno-unused-parameter -I../include)
# macOS 11, as mpv players support: this library loads with the player, which must start on any macOS it supports.
clang $FLAGS -mmacosx-version-min=11.0 -dynamiclib -install_name @rpath/libsuisui.dylib -o $OUT/libsuisui.dylib suisui_display.c suisui_session.c \
  -framework IOKit -framework IOSurface -framework CoreGraphics -framework CoreFoundation \
  -F/System/Library/PrivateFrameworks -weak_framework IOMobileFramebuffer
clang -O2 -Wall -fobjc-arc -o $OUT/suisui-cover cover.m -framework Cocoa
clang -O2 -Wall -fobjc-arc -I. -o $OUT/suisui-mode mode.m -framework Foundation -framework QuartzCore -framework CoreGraphics -framework CoreAudio
echo "core built in $OUT"
