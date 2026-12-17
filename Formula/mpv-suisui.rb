# SPDX-License-Identifier: GPL-2.0-or-later
# Written by tools/formula.py for each release; don't edit by hand.
class MpvSuisui < Formula
  desc "mpv with Suisui: standard (TV-led) Dolby Vision from a Mac to the TV"
  homepage "https://github.com/JinbeiStudio/jinbeistudio-suisui"
  url "https://github.com/JinbeiStudio/jinbeistudio-suisui/archive/refs/tags/v0.1.3.tar.gz"
  sha256 "d488c8c6f25da8b3564e4fe0c393261b37376b9b9ac78c0572067bb63f837ef4"
  version "0.1.3"
  license "GPL-2.0-or-later"

  bottle do
    root_url "https://github.com/JinbeiStudio/jinbeistudio-suisui/releases/download/v0.1.3"
    sha256 arm64_sequoia: "5430e6b167fca5e8f50171a836211d1e2ccf9ac14fb526842587a45e6b7c2cdc"
  end

  depends_on "meson" => :build
  depends_on "ninja" => :build
  depends_on "pkgconf" => :build
  depends_on "python" => :build
  depends_on "fast_float" => :build
  depends_on "vulkan-headers" => :build
  depends_on arch: :arm64
  depends_on "dav1d"
  depends_on "dovi_tool"
  depends_on "jpeg-turbo"
  depends_on "libass"
  depends_on "libx11"
  depends_on "little-cms2"
  depends_on "luajit"
  depends_on :macos
  depends_on "molten-vk"
  depends_on "shaderc"
  depends_on "vulkan-loader"

  conflicts_with "mpv", because: "both install an `mpv` binary"

  resource "cb1" do
    url "https://github.com/CroqueMr/CB1/archive/fbb38da4291b226d944119fdfe52e1f940c6f63a.tar.gz"
    sha256 "7c0de525eb9f2ce1c8835818fd8e00bab7d9d786b42da2e579f286b54b73afda"
  end

  resource "ffmpeg" do
    url "https://github.com/CroqueMr/FFmpeg/archive/189ee04ca4af58b4dce084dc3828d119aedc862d.tar.gz"
    sha256 "24c8ffd682a93bd76ca2bb5f13c5a0ea570928f794af12719e567de579181fc8"
  end

  resource "libplacebo" do
    url "https://github.com/CroqueMr/libplacebo/archive/5f00846ac146d6afd8dd024ca070230994913e89.tar.gz"
    sha256 "92f53ec7e5f5f83cd6e27d30cfc584ed3eb14452aa7a3ed56d69845b2949bb16"
  end

  resource "mpv" do
    url "https://github.com/mpv-player/mpv/archive/refs/tags/v0.42.0.tar.gz"
    sha256 "bcfebbfa2b65a6d88dc97ea18117831072373e38b5785a2afb874ed4df5070dd"
  end

  resource "jinja2" do
    url "https://files.pythonhosted.org/packages/df/bf/f7da0350254c0ed7c72f3e33cef02e048281fec7ecec5f032d4aac52226b/jinja2-3.1.6.tar.gz"
    sha256 "0137fb05990d35f1275a587e9aee6d56da821fc83491a0fb838183be43f66d6d"
  end

  resource "markupsafe" do
    url "https://files.pythonhosted.org/packages/7e/99/7690b6d4034fffd95959cbe0c02de8deb3098cc577c67bb6a24fe5d7caa7/markupsafe-3.0.3.tar.gz"
    sha256 "722695808f4b6457b320fdc131280796bdceb04ab50fe1795cd540799ebe1698"
  end

  resource "glad2" do
    url "https://files.pythonhosted.org/packages/6e/5a/d62b24fe1c7c2f34e15c2aa4418a5327a8550fdc272999a59e0dddebc3ee/glad2-2.0.8.tar.gz"
    sha256 "b84079b9fa404f37171b961bdd1d8da21370e6c818defb8481c5b3fe3d6436da"
  end

  resource "overlay-cb1-v2-r130.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-v2-r130.patch"
    sha256 "3d1677d5fc268f9f802e0f1411c55188853e8a85700bf9bff9805578f3bc07b4"
  end

  resource "overlay-cb1-studio-source-peak.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-studio-source-peak.patch"
    sha256 "be30e83a1e74ca51b9f6b534ec9c44473b361a9239d27ad342b15e7271e5ced2"
  end

  resource "overlay-cb1-dynamic-compression.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-dynamic-compression.patch"
    sha256 "977e7319d6e4c5f8e489288e6f0f19a46be2017830fb537f70631e0fcdd92ac6"
  end

  resource "overlay-cb1-studio-dynamic-spline.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-studio-dynamic-spline.patch"
    sha256 "52922ae87546b256e7366c022c4e83e38fcf5112205dcaf826d5964568eda69f"
  end

  resource "overlay-cb1-dynamic-compression-shoulder.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-dynamic-compression-shoulder.patch"
    sha256 "54058e7ff1aadb67972944468de9318d843b41fd0778576c1c421e7e953efcca"
  end

  resource "overlay-cb1-lldv-source-black-offset.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-lldv-source-black-offset.patch"
    sha256 "9de4797b2ec40a9dbb0e23519ae01d117768615191d7f1c91278fc10f0e10027"
  end

  resource "overlay-cb1-lldv-mid-contrast.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-lldv-mid-contrast.patch"
    sha256 "132f36214c97ccc838fd97b02ba1266c4dc447b376698667457beeb1b9aecd24"
  end

  resource "overlay-cb1-dynamic-adaptation-speed.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-dynamic-adaptation-speed.patch"
    sha256 "3aeeb1fc40dfc8cf8d937bade9bc64d5c05329c255490c51c0e5b72f69ddba05"
  end

  resource "overlay-cb1-studio-video-analyzer.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-studio-video-analyzer.patch"
    sha256 "1809135dcf1f91dd24784fdc4c309235fe37be07702f6b6e7c0722a10b110fc5"
  end

  resource "overlay-cb1-st2094-fixed.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-st2094-fixed.patch"
    sha256 "8a4fb5d205cbb90b2376901ad7cdd9403c0f780d37225e1027bbeb4c9c44dada"
  end

  resource "overlay-cb1-mastering-peak.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-mastering-peak.patch"
    sha256 "c8d7a6a8df77a41ccc727cbce46fd0e5195bde0a5e9a066032b46448a397510e"
  end

  resource "overlay-cb1-fixed-sdr-gamut.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-fixed-sdr-gamut.patch"
    sha256 "df4ff242dcad50668c73222a21ff4e273e46b388c17f4f6710646676644e7150"
  end

  resource "overlay-cb1-dynamic-expansion.patch" do
    url "https://raw.githubusercontent.com/CroqueMr/libreelec-CB1/1acdb00ada2029d540ce507c9e8f74454e263e03/packages/addons/addon-depends/multimedia-tools-depends/libplacebo/cb1-dynamic-expansion.patch"
    sha256 "3191d301d2cb30007b4991bc4f05621a70246b4ec35c2f089560b76ceac75128"
  end
  def install
    cb1 = buildpath/"engines/cb1"
    resource("cb1").stage(cb1/"CB1")
    (cb1/"downloads").mkpath
    cp resource("ffmpeg").cached_download, cb1/"downloads/FFmpeg-189ee04ca4af58b4dce084dc3828d119aedc862d.tar.gz"
    cp resource("libplacebo").cached_download, cb1/"downloads/libplacebo-5f00846ac146d6afd8dd024ca070230994913e89.tar.gz"
    # The LibreELEC overlays CB1 lists for libplacebo, where build-deps.sh looks for them (checked by SHA-256).
    cp resource("overlay-cb1-v2-r130.patch").cached_download, cb1/"downloads/overlay-cb1-v2-r130.patch"
    cp resource("overlay-cb1-studio-source-peak.patch").cached_download, cb1/"downloads/overlay-cb1-studio-source-peak.patch"
    cp resource("overlay-cb1-dynamic-compression.patch").cached_download, cb1/"downloads/overlay-cb1-dynamic-compression.patch"
    cp resource("overlay-cb1-studio-dynamic-spline.patch").cached_download, cb1/"downloads/overlay-cb1-studio-dynamic-spline.patch"
    cp resource("overlay-cb1-dynamic-compression-shoulder.patch").cached_download, cb1/"downloads/overlay-cb1-dynamic-compression-shoulder.patch"
    cp resource("overlay-cb1-lldv-source-black-offset.patch").cached_download, cb1/"downloads/overlay-cb1-lldv-source-black-offset.patch"
    cp resource("overlay-cb1-lldv-mid-contrast.patch").cached_download, cb1/"downloads/overlay-cb1-lldv-mid-contrast.patch"
    cp resource("overlay-cb1-dynamic-adaptation-speed.patch").cached_download, cb1/"downloads/overlay-cb1-dynamic-adaptation-speed.patch"
    cp resource("overlay-cb1-studio-video-analyzer.patch").cached_download, cb1/"downloads/overlay-cb1-studio-video-analyzer.patch"
    cp resource("overlay-cb1-st2094-fixed.patch").cached_download, cb1/"downloads/overlay-cb1-st2094-fixed.patch"
    cp resource("overlay-cb1-mastering-peak.patch").cached_download, cb1/"downloads/overlay-cb1-mastering-peak.patch"
    cp resource("overlay-cb1-fixed-sdr-gamut.patch").cached_download, cb1/"downloads/overlay-cb1-fixed-sdr-gamut.patch"
    cp resource("overlay-cb1-dynamic-expansion.patch").cached_download, cb1/"downloads/overlay-cb1-dynamic-expansion.patch"
    resource("jinja2").stage { (cb1/"pydeps").install "src/jinja2" }
    resource("markupsafe").stage { (cb1/"pydeps").install "src/markupsafe" }
    resource("glad2").stage { (cb1/"pydeps").install "glad" }
    resource("mpv").stage(buildpath/"mpv-source")

    ENV["HOMEBREW_PREFIX"] = HOMEBREW_PREFIX
    system "./build.sh"
    with_env(MPV_SOURCE: buildpath/"mpv-source") { system "players/mpv/build.sh" }
    # CB1's FFmpeg and libplacebo, and Suisui, beside mpv; Homebrew's own libraries stay where they are.
    system "python3", "tools/bundle.py", "--keep", HOMEBREW_PREFIX, libexec,
           "players/mpv/mpv/build/mpv", "build/libsuisui.dylib", "build/libsuisui-cb1.dylib",
           "build/libsuisui-webkit.dylib", "build/suisui-cover", "build/suisui-mode"
    pkgshare.install "players/mpv/suisui.lua"
    # The script asks suisui-mode what the TV offers; apps started from Finder don't have Homebrew on their PATH.
    (bin/"mpv").write <<~SH
      #!/bin/bash
      exec "#{libexec}/mpv" --script="#{pkgshare}/suisui.lua" --script-opts-append=suisui-mode="#{libexec}/suisui-mode" "$@"
    SH
    bin.install_symlink libexec/"suisui-mode"
  end

  def caveats
    <<~EOS
      Dolby Vision films play TV-led through Suisui (or low-latency on TVs without TV-led).
      `suisui-mode info` shows what your TV offers. Options go in ~/.config/mpv/script-opts/suisui.conf
      (output=auto|tvled|lldv, screen=, hwdec=, ...): see https://github.com/JinbeiStudio/jinbeistudio-suisui
    EOS
  end

  test do
    assert_match "dvtunnel", shell_output("#{bin}/mpv --vo=help")
    # CB1's libplacebo (mpv's and the engine's) needs its shader compiler and Dolby Vision parser.
    links = shell_output("otool -L #{Dir["#{libexec}/libplacebo.*.dylib"].first}")
    %w[libshaderc_shared liblcms2 libdovi].each { |lib| assert_match lib, links }
    assert_match(/dolbytv (yes|no)/, shell_output("#{bin}/suisui-mode info"))
  end
end
