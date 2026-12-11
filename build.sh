#!/bin/zsh
# Builds Suisui into ./build: core, the CB1 engine (with its patched FFmpeg and libplacebo, once) and the WebKit
# overlay. Players are built separately (players/<name>/build.sh). Needs Homebrew's packages: `brew bundle`.
set -euo pipefail
cd ${0:A:h}
engines/cb1/build-deps.sh
core/build.sh
engines/cb1/build.sh
overlays/webkit/build.sh
