#!/bin/zsh
# SPDX-License-Identifier: MIT
# Packages the libmpv kit for apps: libmpv with Suisui's video output, Suisui (core, the CB1 engine, the WebKit overlay,
# the cover and the mode switcher) and every library they need, in one folder that works anywhere (tools/bundle.py),
# plus mpv's headers, suisui.lua, the licences and the exact sources used. Run after ../../build.sh and
# `build.sh --libmpv`. Output: ../../dist/suisui-libmpv-<base>-<version>-macos-arm64.zip
set -euo pipefail
cd ${0:A:h}
root=${PWD:h:h}
base=${MPV_PIN:-mpv}
version=${SUISUI_VERSION:-$(git -C $root describe --tags --always --dirty)}
name=suisui-libmpv-$base-$version-macos-arm64
out=$root/dist/$name
rm -rf $out $out.zip
mkdir -p $out/include
python3 -I $root/tools/bundle.py $out/lib mpv/build-lib/libmpv.2.dylib $root/build/libsuisui.dylib \
  $root/build/libsuisui-cb1.dylib $root/build/libsuisui-webkit.dylib $root/build/suisui-cover $root/build/suisui-mode
cp -R mpv/include/mpv $out/include/
cp suisui.lua $out/
mkdir -p $out/licences
cp $root/LICENSE $out/licences/Suisui-MIT.txt
cp $root/engines/cb1/COPYING $out/licences/GPL-2.0.txt
cp mpv/LICENSE.GPL $out/licences/mpv-GPL.txt 2>/dev/null || true
cp mpv/Copyright $out/licences/mpv-Copyright.txt 2>/dev/null || true
cp $root/engines/cb1/CB1/LICENSE $out/licences/CB1-LICENSE.txt
# The exact sources this kit was built from (the GPL's corresponding source).
cb1=$root/engines/cb1/CB1
cat > $out/SOURCES.md <<SOURCES
# Sources of this kit

- Suisui: $(git -C $root remote get-url origin 2>/dev/null || echo "this repository"), $(git -C $root rev-parse HEAD)
- mpv: $(sed -n 1p $base.pin) at $(sed -n 2p $base.pin), with players/mpv/patches/
- CB1: https://github.com/CroqueMr/CB1 at $(git -C $cb1 rev-parse HEAD)
- FFmpeg and libplacebo: the versions and CB1 patches in CB1's config/dependencies.json, plus engines/cb1/patches/
- Other libraries: Homebrew's packages listed in Brewfile, as built on $(date -u +%Y-%m-%d)
SOURCES
cat > $out/README.md <<README
# Suisui libmpv kit ($base mpv)

libmpv with Suisui's TV-led Dolby Vision output (\`--vo=dvtunnel\`), for apps that embed mpv. Copy \`lib/\` into the
app's \`Contents/Frameworks\` (every library finds the others beside it), load \`suisui.lua\` as an mpv script, and use
the headers in \`include/\`. Suisui finds its engine, overlay, cover and mode switcher beside \`libsuisui.dylib\`.
See https://github.com/JinbeiStudio/jinbeistudio-suisui for options and the supported profiles.
README
(cd $root/dist && ditto -c -k --keepParent $name $name.zip)
echo "packaged $root/dist/$name.zip"
