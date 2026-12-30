#!/bin/zsh
# Builds mpv with Suisui's video output (--vo=dvtunnel): fetches mpv at the pinned version, applies patches/ and builds
# it against ../../build (run ../../build.sh first) and the engine's FFmpeg.
#   ./build.sh            the mpv player, in ./mpv/build/mpv
#   ./build.sh --libmpv   libmpv for apps that embed mpv, in ./mpv/build-lib/libmpv.2.dylib
# Base: official mpv (mpv.pin); MPV_PIN=aiostreams builds on AIOStreams' mpv (aiostreams.pin), as its app needs.
# MPV_REPO / MPV_REF pick any other mpv; the patches must apply to it. MPV_SOURCE=<folder> builds an mpv source folder
# already there (no git, no download: Homebrew's way), patching it in place.
set -euo pipefail
cd ${0:A:h}
# Runs a build step quietly; on failure shows its last lines and stops.
quiet() { local log=$(mktemp); "$@" >$log 2>&1 || { tail -40 $log >&2; echo "failed: $*" >&2; exit 1; }; rm -f $log; }
here=$PWD; suisui=${here:h:h}
pin=${MPV_PIN:-mpv}.pin
repo=${MPV_REPO:-$(sed -n 1p $pin)} ref=${MPV_REF:-$(sed -n 2p $pin)}
if [[ -n ${MPV_SOURCE:-} ]]; then
  rm -rf mpv && cp -R $MPV_SOURCE mpv
  for p in $here/patches/*.patch; do patch -s -p1 -d mpv < $p; done
  echo "mpv from $MPV_SOURCE with $(ls patches/*.patch | wc -l | tr -d ' ') Suisui patches"
else
  if [[ ! -d mpv/.git ]]; then
    git clone -q $repo mpv
  fi
  git -C mpv fetch -q --tags $repo $ref
  git -C mpv checkout -q -B suisui FETCH_HEAD
  git -C mpv -c user.name=suisui -c user.email=suisui@localhost am -q --3way $here/patches/*.patch
  echo "mpv $ref with $(ls patches/*.patch | wc -l | tr -d ' ') Suisui patches"
fi

# Build folders configured for another mpv (its options differ) start over.
base="${MPV_SOURCE:-$repo $ref}"
if [[ $(cat mpv/.suisui-base 2>/dev/null) != $base ]]; then rm -rf mpv/build{,-lib}{,-system}(N); fi
print -r -- $base > mpv/.suisui-base

# CB1's FFmpeg and libplacebo, Homebrew for the rest. MPV_FFMPEG=system takes Homebrew's for all, in folders of their
# own (build-system): any FFmpeg works, as the engine reads each frame's raw RPU itself. AV1 films need CB1's.
hbpc=${HOMEBREW_PREFIX:-$(brew --prefix)}/lib/pkgconfig
if [[ ${MPV_FFMPEG:-cb1} == system ]]; then
  suffix=-system
  export PKG_CONFIG_PATH=$hbpc
else
  suffix=
  export PKG_CONFIG_PATH=$suisui/engines/cb1/pkgconfig-players:$hbpc
fi
common=(-Dsuisui-dir=$suisui -Dc_args=-I${HOMEBREW_PREFIX:-$(brew --prefix)}/opt/molten-vk/include -Dobjc_args=-I${HOMEBREW_PREFIX:-$(brew --prefix)}/opt/molten-vk/include
        -Dlua=luajit -Dvulkan=enabled -Dmoltenvk=enabled -Dcocoa=enabled -Dcoreaudio=enabled -Dvideotoolbox-pl=enabled)
cd mpv
# Bases differ (AIOStreams' mpv adds moltenvk and vo-avfoundation): drop the -D options this mpv doesn't have.
known() { local o; for o in "$@"; do
  [[ $o != -D* || $o == -D*_args=* ]] || grep -q "option('${${o#-D}%%=*}'" meson.options || continue
  print -r -- $o
done; }
common=(${(f)"$(known $common)"})
if [[ ${1:-} == --libmpv ]]; then
  quiet meson setup --reconfigure build-lib$suffix --buildtype=release --default-library=shared -Dlibmpv=true -Dcplayer=false $common \
    ${(f)"$(known -D{iconv,lcms2,gl,plain-gl,gl-cocoa,avfoundation,vo-avfoundation,videotoolbox-gl}=enabled \
      -D{macos-touchbar,macos-media-player}=disabled)"}
  quiet meson compile -C build-lib$suffix
  echo "built $PWD/build-lib$suffix/libmpv.2.dylib"
else
  quiet meson setup --reconfigure build$suffix --buildtype=release $common
  quiet meson compile -C build$suffix
  echo "built $PWD/build$suffix/mpv"
fi
