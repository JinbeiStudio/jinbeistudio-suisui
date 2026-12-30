# SPDX-License-Identifier: GPL-2.0-or-later
# For AIOStreams/libs, as recipes/suisui.sh. mpv needs patches/, -Dsuisui-dir="$root/deps/suisui", and this in dep_mpv.
case $platform-$arch in
	macos-arm64)
		# Its build picks its own tools and flags (Homebrew's packages: its Brewfile), not this one's.
		env -i HOME="$HOME" PATH="$PATH" ./build.sh
		mkdir -p "$dest/lib"
		cp build/libsuisui{,-cb1,-webkit}.dylib build/suisui-{cover,mode} players/mpv/suisui.lua "$dest/lib/"
		;;
esac
