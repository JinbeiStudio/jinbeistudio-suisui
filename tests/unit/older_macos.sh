#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# libsuisui loads with the player: nothing in it may stop the player from starting on macOS 11, so it is built for that
# version and every private function is optional. Usage: older_macos.sh <libsuisui.dylib>
set -uo pipefail
min=$(otool -l $1 | awk '/minos/{print $2; exit}')
[[ $min == 11.0 ]] || { echo "built for macOS $min"; exit 1; }
needed=$(nm -mu $1 | grep -E "_IOMobileFramebuffer|_CGS|_SLS" | grep -v weak)
[[ -z $needed ]] || { echo "required private functions:"; echo $needed; exit 1; }
nm -mu $1 | grep -q "weak.*_IOMobileFramebufferSwapBegin" || { echo "not Suisui's display library"; exit 1; }
