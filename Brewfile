# Suisui's build and test tools: `brew bundle`. FFmpeg and libplacebo with CB1's patches are built by
# engines/cb1/build-deps.sh, not taken from here.

# Building
brew "meson"
brew "ninja"
brew "pkgconf"
brew "python"
# CB1's FFmpeg and libplacebo (engines/cb1)
brew "dav1d"            # AV1 (profile 10) decoding in FFmpeg
brew "fast_float"       # libplacebo with older compilers (Xcode 16)
brew "dovi_tool"        # libdovi, for libplacebo's Dolby Vision parsing; also makes the test clips
brew "little-cms2"
brew "molten-vk"        # Vulkan on Metal: the engine runs on the GPU through it
brew "shaderc"
brew "vulkan-headers"
brew "vulkan-loader"
brew "libx11"           # libplacebo's build picks it up for Vulkan's headers
# The patched mpv (players/mpv)
brew "jpeg-turbo"
brew "libass"
brew "libplacebo"
brew "luajit"
# Tests: the generated Dolby Vision clips
brew "ffmpeg"           # with libx265
brew "mkvtoolnix"
