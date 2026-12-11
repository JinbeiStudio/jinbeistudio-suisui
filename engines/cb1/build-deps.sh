#!/bin/zsh
# Fetches CB1 at the commit in CB1.pin, then builds its patched FFmpeg and libplacebo for macOS from the exact sources
# pinned in CB1/config/dependencies.json. A changed pin or patch set rebuilds from fresh sources. Output: ./prefix.
set -euo pipefail
cd ${0:A:h}
here=$PWD; dl=$here/downloads; src=$here/src; prefix=$here/prefix
mkdir -p $dl $src $prefix
py() { env -u PYTHONHOME -u PYTHONPATH python3 -I "$@"; }
# Runs a build step quietly; on failure shows its last lines and stops (`a && b` alone wouldn't stop under set -e).
quiet() { local log=$(mktemp); "$@" >$log 2>&1 || { tail -40 $log >&2; echo "failed: $*" >&2; exit 1; }; rm -f $log; }

# CB1 (GPL-2), at the commit Suisui was tested with. A plain CB1 folder without git (a source archive, as Homebrew
# fetches it) is taken as that commit.
pinned=$(cat CB1.pin)
if [[ -d CB1 && ! -d CB1/.git ]]; then
  :
elif [[ ! -d CB1/.git ]]; then
  git clone -q https://github.com/CroqueMr/CB1.git CB1
  git -C CB1 checkout -q $pinned
elif [[ $(git -C CB1 rev-parse HEAD) != $pinned ]]; then
  # The pin moved (or a local CB1 drifted): build what Suisui was tested with. SUISUI_CB1_UNPINNED=1 keeps a local one.
  if [[ -n ${SUISUI_CB1_UNPINNED:-} ]]; then
    echo "note: building CB1 $(git -C CB1 rev-parse --short HEAD), not the pinned ${pinned:0:7}" >&2
  else
    git -C CB1 cat-file -e "$pinned^{commit}" 2>/dev/null || git -C CB1 fetch -q origin
    git -C CB1 checkout -q $pinned || { echo "CB1: can't check out $pinned (local changes?)" >&2; exit 1; }
  fi
fi
pin() { py -c "import json,sys;d=json.load(open('CB1/config/dependencies.json'));print(d[sys.argv[1]][sys.argv[2]])" $1 $2; }

# The build stamp: CB1's commit, its lock file, every patch applied (CB1's and ours) and where the build sits (its
# libraries record their own absolute paths), so nothing changed isn't rebuilt and anything changed is.
cb1_rev() { [[ -d CB1/.git ]] && git -C CB1 rev-parse HEAD || echo $pinned; }
stamp=$(cb1_rev)-$( (cat CB1/config/dependencies.json CB1/patches/*/*.patch(N) patches/*/*.patch(N); echo $prefix) |
        shasum -a 256 | cut -c1-12)
if [[ ${1:-} != --force && -f $prefix/.cb1-stamp && $(cat $prefix/.cb1-stamp) == $stamp ]]; then
  echo "dependencies already built for CB1 $(cb1_rev | cut -c1-7)"; exit 0
fi

fetch() { # name -> extracted, patched source tree in $src/<name>
  local name=$1 url=$(pin $1 source_url) file=$(pin $1 archive) sum=$(pin $1 archive_sha256)
  [[ -f $dl/$file ]] || curl -fsSL -o $dl/$file "$url"
  [[ $(shasum -a 256 $dl/$file | cut -d' ' -f1) == $sum ]] || { echo "checksum mismatch: $file" >&2; exit 1; }
  rm -rf $src/$name; mkdir -p $src/$name
  tar -xf $dl/$file -C $src/$name --strip-components 1
  # CB1's patches first, then ours (patches/<name>/jinbei-*.patch), which build on them.
  for p in CB1/patches/$name/*.patch(N) patches/$name/*.patch(N); do
    patch -s -p1 -d $src/$name < $p || { echo "patch failed: ${p:t}" >&2; exit 1; }
  done
  echo "$name: $(ls CB1/patches/$name/*.patch(N) | wc -l | tr -d ' ') CB1 patches applied"
}

fetch ffmpeg
fetch libplacebo

cd $src/ffmpeg
quiet ./configure --prefix=$prefix --enable-shared --disable-static --disable-programs --disable-doc \
  --enable-videotoolbox --enable-gpl --enable-libdav1d
quiet make -j$(sysctl -n hw.ncpu)
quiet make install
echo "ffmpeg built"

cd $src/libplacebo
# GitHub's archive leaves libplacebo's bundled Python modules out; its generators need jinja2.
[[ -d $here/pydeps/jinja2 ]] || py -m pip install -q --target $here/pydeps 'jinja2==3.1.6' 'markupsafe==3.0.3'
mkdir -p 3rdparty/jinja/src 3rdparty/markupsafe/src
cp -R $here/pydeps/jinja2 3rdparty/jinja/src/ && cp -R $here/pydeps/markupsafe 3rdparty/markupsafe/src/
# Homebrew's libraries stay visible (a Homebrew build doesn't search them by default), and the ones the engine needs are
# required, so a missing one stops the build instead of being silently left out.
hb=${HOMEBREW_PREFIX:-$(brew --prefix)}
PKG_CONFIG_PATH=$prefix/lib/pkgconfig:${PKG_CONFIG_PATH:+$PKG_CONFIG_PATH:}$hb/lib/pkgconfig \
  quiet meson setup build --prefix=$prefix --buildtype=release -D{shaderc,lcms,libdovi}=enabled \
  -Dcpp_args=-I${HOMEBREW_PREFIX:-$(brew --prefix)}/opt/fast_float/include \
  -Dvulkan=enabled -Dopengl=disabled -Dd3d11=disabled -Ddemos=false -Dtests=false -Dxxhash=disabled \
  -Dvulkan-registry=${HOMEBREW_PREFIX:-$(brew --prefix)}/opt/vulkan-headers/share/vulkan/registry/vk.xml
quiet meson compile -C build
quiet meson install -C build
echo "libplacebo built"

echo $stamp > $prefix/.cb1-stamp
