# SPDX-License-Identifier: GPL-2.0-or-later
# Written by tools/formula.py for each release; don't edit by hand.
class MpvSuisui < Formula
  desc "mpv with Suisui: standard (TV-led) Dolby Vision from a Mac to the TV"
  homepage "https://github.com/JinbeiStudio/jinbeistudio-suisui"
  url "https://github.com/JinbeiStudio/jinbeistudio-suisui/archive/refs/tags/v0.2.2.tar.gz"
  sha256 "05cdc92ff5febc051259ccc7561fb752ea4ef4330a9ddcac8507edfd8e7f0fc8"
  version "0.2.2"
  license "GPL-2.0-or-later"

  bottle do
    root_url "https://github.com/JinbeiStudio/jinbeistudio-suisui/releases/download/v0.2.2"
    sha256 arm64_sequoia: "d9d773c94d8ae7fd608faf71dd68377fb79c5529fc24464f4cd305415758f7f7"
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
    url "https://github.com/CroqueMr/CB1/archive/e3477f2d73cd096bd98228f79ede9bc706d9fdaf.tar.gz"
    sha256 "434de805ec13f1d71a669528772bca966666b4ec413274e641820dc63c1d7440"
  end

  resource "ffmpeg" do
    url "https://github.com/CroqueMr/FFmpeg/archive/3140eb58c2045a6b650bd7f3da9bc2d93c9eef00.tar.gz"
    sha256 "ee953fb8f1d041beb8d117d268f7038ed40701c53ace79142806708122b6426e"
  end

  resource "libplacebo" do
    url "https://github.com/CroqueMr/libplacebo/archive/1b092c09be53c563178856002e2bdc1b5f259100.tar.gz"
    sha256 "b0d56034fe2394bbc306e04d911329e106adea3f5cefabb1b74a2c1ca803182d"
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
  def install
    cb1 = buildpath/"engines/cb1"
    resource("cb1").stage(cb1/"CB1")
    (cb1/"downloads").mkpath
    cp resource("ffmpeg").cached_download, cb1/"downloads/FFmpeg-3140eb58c2045a6b650bd7f3da9bc2d93c9eef00.tar.gz"
    cp resource("libplacebo").cached_download, cb1/"downloads/libplacebo-1b092c09be53c563178856002e2bdc1b5f259100.tar.gz"
    # The LibreELEC overlays CB1 lists for libplacebo, where build-deps.sh looks for them (checked by SHA-256).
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
