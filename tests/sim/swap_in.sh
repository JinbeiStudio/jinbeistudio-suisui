#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Plugs the simulated Mac and TV into a folder holding a copy of Suisui's files: its libsuisui and suisui-mode get their
# display functions from tests/sim instead of macOS. Never run it on an installed app. Usage: swap_in.sh <copied folder>
set -euo pipefail
lib=${1:A} root=${0:A:h:h:h}
cd ${0:A:h}
PF=/System/Library/PrivateFrameworks
both=(-dynamiclib -O1 -Wno-everything -compatibility_version 9999 -current_version 9999 -I$root/include -I$root/core)
clang $both -std=gnu11 -install_name @loader_path/libsim-chip.dylib -o $lib/libsim-chip.dylib sim_app.c sim_chip.c sim_tv.c \
  -framework CoreFoundation -framework IOSurface -F$PF -Wl,-reexport_framework,IOKit \
  -Wl,-reexport_framework,CoreGraphics -Wl,-reexport_framework,IOMobileFramebuffer
clang $both -fobjc-arc -install_name @loader_path/libsim-modes.dylib -o $lib/libsim-modes.dylib sim_modes.m \
  -Wl,-reexport_framework,Foundation -Wl,-reexport_framework,CoreGraphics
# macOS refuses the same library listed twice: each other framework gets a relay to the simulated one.
relay() { clang $both -install_name @loader_path/$1 -o $lib/$1 -x c /dev/null -Wl,-reexport_library,$lib/$2; }
relay libsim-graphics.dylib libsim-chip.dylib
relay libsim-screen.dylib libsim-chip.dylib
relay libsim-modes-graphics.dylib libsim-modes.dylib
swap() { # file, then framework=simulated library...
  local f=$1 pair old; shift
  chmod u+w $f
  for pair in $@; do
    old=$(otool -L $f | awk -v w=/${pair%=*}.framework/ 'index($1, w) {print $1}')
    [[ -n $old ]] || { echo "$f doesn't use ${pair%=*}"; exit 1; }
    install_name_tool -change $old @loader_path/${pair#*=} $f 2>/dev/null
  done
  codesign -f -s - $f 2>/dev/null
}
swap $lib/libsuisui.dylib IOKit=libsim-chip.dylib CoreGraphics=libsim-graphics.dylib IOMobileFramebuffer=libsim-screen.dylib
swap $lib/suisui-mode Foundation=libsim-modes.dylib CoreGraphics=libsim-modes-graphics.dylib
