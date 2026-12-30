#!/bin/zsh
# SPDX-License-Identifier: GPL-2.0-or-later
# Packages Suisui as an add-on to AIOStreams' own Mac libraries (github.com/AIOStreams/libs): Suisui's files and one
# replacement libmpv.2.dylib, their mpv with ../patches added. Their FFmpeg and the rest of their package stay as they
# are. Their build makes it, at the release pinned in ../aiostreams.pin (third line), with recipes/suisui.sh added to
# their recipes. Needs Homebrew's rust cargo-c cmake autoconf automake libtool pkgconf meson ninja nasm gnu-sed coreutils.
# Output: ../../../dist/suisui-addon-aiostreams-<release>-<version>-macos-arm64.zip
set -euo pipefail
cd ${0:A:h}
here=$PWD root=${PWD:h:h:h}
release=$(sed -n 3p ../aiostreams.pin)
# Built outside the repo: their FFmpeg's configure fails on a path with an accent.
libs=${AIOSTREAMS_LIBS:-$HOME/Library/Caches/suisui/aiostreams-libs}
version=${SUISUI_VERSION:-$(git -C $root describe --tags --always --dirty)}
if [[ ! -d $libs ]]; then
  mkdir -p ${libs:h}
  git -c advice.detachedHead=false clone -q --depth 1 --branch $release https://github.com/AIOStreams/libs.git $libs
fi
[[ $(git -C $libs describe --tags --always) == $release ]] || { echo "$libs isn't at $release: remove it"; exit 1; }

# Their recipes with ours, wired as it would be in their repo.
git -C $libs checkout -q recipes scripts sources.sh
cp recipes/suisui.sh $libs/recipes/
echo 'v_suisui=local' >> $libs/sources.sh
python3 -I - $libs <<'PY'
import sys
def wire(path, at, new):
    s = open(path).read()
    assert s.count(at) == 1, f'{path} changed: update package.sh'
    open(path, 'w').write(s.replace(at, new))
libs = sys.argv[1]
wire(libs + '/scripts/macos.sh', 'dep_mpv=(ffmpeg ', 'dep_mpv=(suisui ffmpeg ')
wire(libs + '/recipes/mpv.sh', '\tmacos)\n\t\targs=(\n', '\tmacos)\n\t\targs=(\n\t\t\t"-Dsuisui-dir=$root/deps/suisui"\n')
PY
# Suisui's source is this checkout (links only, so removing the folder removes nothing of ours), always built again.
rm -rf $libs/deps/suisui $libs/prefix/macos-arm64/.built/suisui; mkdir -p $libs/deps/suisui $root/build
for f in build build.sh include players; do ln -s $root/$f $libs/deps/suisui/$f; done
echo 'v_suisui=local' > $libs/deps/suisui/.source
# Their mpv with our patches: their fetch leaves a source alone while its pin is the same.
rm -rf $libs/deps/mpv
bash -e -c 'root=$1; . $root/scripts/common.sh; . $root/scripts/fetch.sh; fetch mpv' _ $libs
for p in $here/../patches/*.patch; do patch -s -p1 -d $libs/deps/mpv < $p; done
$libs/build.sh macos arm64 mpv

name=suisui-addon-aiostreams-$release-$version-macos-arm64
out=$root/dist/$name
rm -rf $out $out.zip; mkdir -p $out/lib $out/licences
# As their package does: found beside each other through @rpath, stripped, signed. libsuisui stays a weak reference.
mpv=$out/lib/libmpv.2.dylib
cp $libs/prefix/macos-arm64/lib/libmpv.2.dylib $mpv; chmod u+w $mpv
install_name_tool -id @rpath/libmpv.2.dylib $mpv 2>/dev/null
otool -L $mpv | sed -En 's#^[[:space:]]*(/usr/local/lib/[^ ]*) .*#\1#p' | while read -r lib; do
  install_name_tool -change $lib @rpath/${lib:t} $mpv 2>/dev/null
done
otool -l $mpv | sed -En 's#^ *path (.*) \(offset.*#\1#p' | while read -r r; do install_name_tool -delete_rpath $r $mpv 2>/dev/null; done
install_name_tool -add_rpath @loader_path $mpv 2>/dev/null
strip -x $mpv 2>/dev/null; codesign -f -s - $mpv 2>/dev/null
made=$libs/prefix/macos-arm64/lib
python3 -I $root/tools/bundle.py $out/lib $made/libsuisui{,-cb1,-webkit}.dylib $made/suisui-{cover,mode}
cp $made/suisui.lua $out/
cp $root/LICENSE $out/licences/Suisui-GPL-2.0.txt
cp $root/engines/cb1/CB1/LICENSE $out/licences/CB1-LICENSE.txt
echo $release > $out/AIOSTREAMS_LIBS     # the only release this libmpv goes with
# Everything libmpv loads is macOS's, ours, or in the package AIOStreams published for this release.
theirs=$libs/out/$release; mkdir -p $theirs
[[ -f $theirs/libs-macos-arm64.zip ]] || curl -fsSL -o $theirs/libs-macos-arm64.zip \
  https://github.com/AIOStreams/libs/releases/download/$release/libs-macos-arm64.zip
unzip -q -o $theirs/libs-macos-arm64.zip -d $theirs/lib
otool -L $mpv | sed 1d | awk '{print $1}' | while read -r lib; do
  case $lib in
    /usr/lib/*|/System/*) ;;
    @rpath/*) [[ -f $out/lib/${lib:t} || -f $theirs/lib/${lib:t} ]] || { echo "libmpv loads $lib, in neither package"; exit 1; } ;;
    *) echo "libmpv loads $lib"; exit 1 ;;
  esac
done
# What their package already has stays theirs (MoltenVK).
for f in $out/lib/*.dylib; do [[ ${f:t} == libmpv.2.dylib || ! -f $theirs/lib/${f:t} ]] || rm $f; done
# Starts as an app starts it, over their package (needs no GPU): its output is there, and nothing it loads is missing.
app=$(mktemp -d); trap 'rm -rf $app' EXIT
cp $theirs/lib/*.dylib $app/; cp -f $out/lib/* $app/
/usr/bin/python3 -I - $app/libmpv.2.dylib <<'PY'
import ctypes, sys
mpv = ctypes.CDLL(sys.argv[1])
mpv.mpv_create.restype = ctypes.c_void_p
mpv.mpv_set_option_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
mpv.mpv_initialize.argtypes = mpv.mpv_terminate_destroy.argtypes = [ctypes.c_void_p]
handle = mpv.mpv_create()
assert handle and mpv.mpv_set_option_string(handle, b'dvtunnel-headless', b'yes') == 0, 'no Suisui output in libmpv'
assert mpv.mpv_initialize(handle) == 0, 'mpv did not start'
mpv.mpv_terminate_destroy(handle)
ctypes.CDLL(sys.argv[1].replace('libmpv.2', 'libsuisui-cb1'))
PY
(cd $root/dist && ditto -c -k --keepParent $name $name.zip)
echo "packaged $name.zip: $(ls $out/lib | wc -l | tr -d ' ') files, $(du -h $out.zip | cut -f1), sha256 $(shasum -a 256 $out.zip | cut -d' ' -f1)"
