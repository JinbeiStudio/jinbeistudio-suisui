#!/bin/zsh
# Builds the WebKit overlay plug-in into ../../build/libsuisui-webkit.dylib (loaded by the session on demand).
set -euo pipefail
cd ${0:A:h}
OUT=${SUISUI_BUILD:-$PWD/../../build}
mkdir -p $OUT
# Linked without the private frameworks folder: its own Network.framework shadows the one WebKit's headers need.
clang -O2 -Wall -fobjc-arc -I../../include -dynamiclib -install_name @rpath/libsuisui-webkit.dylib \
  -o $OUT/libsuisui-webkit.dylib suisui_webkit.m -framework Cocoa -framework WebKit -framework QuartzCore
echo "WebKit overlay built in $OUT"
