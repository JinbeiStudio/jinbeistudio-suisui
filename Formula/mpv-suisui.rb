# SPDX-License-Identifier: GPL-2.0-or-later
# Written by tools/formula.py for each release; don't edit by hand.
class MpvSuisui < Formula
  desc "mpv with Suisui: standard (TV-led) Dolby Vision from a Mac to the TV"
  homepage "https://github.com/JinbeiStudio/jinbeistudio-suisui"
  url "https://github.com/JinbeiStudio/jinbeistudio-suisui/archive/refs/tags/v0.1.1.tar.gz"
  sha256 "3cab15794ba952356244b45b81d8911c0488b686c05530f04c474f193387ad6a"
  version "0.1.1"
  license "GPL-2.0-or-later"

  bottle do
    root_url "https://github.com/JinbeiStudio/jinbeistudio-suisui/releases/download/v0.1.1"
    sha256 arm64_sequoia: "1b0ab50b2098bab561d370192560a4011a38745515605044d18be3398912fe75"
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
  depends_on "libplacebo"
  depends_on "libx11"
  depends_on "little-cms2"
  depends_on "luajit"
  depends_on :macos
  depends_on "molten-vk"
  depends_on "shaderc"
  depends_on "vulkan-loader"

  conflicts_with "mpv", because: "both install an `mpv` binary"

  resource "cb1" do
    url "https://github.com/CroqueMr/CB1/archive/d3955295021bc103bfda7a68081edb6cddba5e85.tar.gz"
    sha256 "b182ca058fa6eb863e14b78082973ce8976a7d51518bb9909ba543199fc3eb65"
  end

  resource "ffmpeg" do
    url "https://ffmpeg.org/releases/ffmpeg-9.0.tar.xz"
    sha256 "7f607a00dd0d28a729d5a4811205812eef01cf6ef6155025febb6f36a9062d52"
  end

  resource "libplacebo" do
    url "https://github.com/haasn/libplacebo/archive/e2972fdd09adacd383656738d7d280f0cd84a761.tar.gz"
    sha256 "2dc029b7686455054fb5e76dd8c084cbf4fa4159f33364c5b7f9afc8b3611811"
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
  def install
    cb1 = buildpath/"engines/cb1"
    resource("cb1").stage(cb1/"CB1")
    (cb1/"downloads").mkpath
    cp resource("ffmpeg").cached_download, cb1/"downloads/ffmpeg-9.0.tar.xz"
    cp resource("libplacebo").cached_download, cb1/"downloads/libplacebo-e2972fdd09adacd383656738d7d280f0cd84a761.tar.gz"
    resource("jinja2").stage { (cb1/"pydeps").install "src/jinja2" }
    resource("markupsafe").stage { (cb1/"pydeps").install "src/markupsafe" }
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
    # The engine's libplacebo needs its shader compiler and Dolby Vision parser.
    links = shell_output("otool -L #{libexec}/libplacebo.372.dylib")
    %w[libshaderc_shared liblcms2 libdovi].each { |lib| assert_match lib, links }
    assert_match(/dolbytv (yes|no)/, shell_output("#{bin}/suisui-mode info"))
  end
end
