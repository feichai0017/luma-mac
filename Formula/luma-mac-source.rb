class LumaMacSource < Formula
  desc "Build the Luma macOS maintenance and local AI usage monitor from source"
  homepage "https://github.com/feichai0017/luma-mac"
  url "https://github.com/feichai0017/luma-mac.git",
      tag:      "v0.5.0",
      revision: "d67cbc530555dfa9848a17f8a15a40da45889151"
  license "MIT"
  revision 1

  depends_on xcode: ["16.0", :build]
  depends_on arch: :arm64
  depends_on macos: :sonoma

  resource "sparkle" do
    url "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz"
    sha256 "1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27"
  end

  resource "puremac-cli" do
    url "https://github.com/momenbasel/PureMac/releases/download/cli-v1.1.1/puremac-cli-1.1.1.tar.gz"
    sha256 "c4ae4ae7fb04a7d02b73d9f95a578ebf4c2f3636985d4966581818d3d8d5bcb2"
  end

  def install
    ENV["LUMA_SPARKLE_ARCHIVE"] = resource("sparkle").cached_download.to_s
    ENV["LUMA_CLI_ARCHIVE"] = resource("puremac-cli").cached_download.to_s
    # Homebrew already sandboxes this build. SwiftPM manifests and the SDK's
    # SwiftUI compiler macros cannot open a nested sandbox on macOS.
    config = buildpath/"Homebrew.xcconfig"
    config.write "OTHER_SWIFT_FLAGS = $(inherited) -Xfrontend -disable-sandbox\n"
    ENV["XCODE_XCCONFIG_FILE"] = config.to_s
    system "/bin/bash", "Scripts/build-app.sh", "--disable-sandbox"
    # Homebrew rewrites Mach-O install names before post_install. Keep the signed,
    # locally built application intact during relocation.
    libexec.install "dist/Luma.zip"
    (bin/"luma-mac").write <<~SH
      #!/bin/sh
      case "$1" in
        agent|mcp|gateway|quota|cpa|toolbox) exec "#{opt_libexec}/Luma.app/Contents/MacOS/Luma" "$@" ;;
      esac
      exec /usr/bin/open -a "#{opt_libexec}/Luma.app" --args "$@"
    SH
  end

  def post_install
    archive = libexec/"Luma.zip"
    app = libexec/"Luma.app"
    if app.directory?
      # An interrupted post-install may have already completed the atomic rename.
      system "/usr/bin/codesign", "--verify", "--deep", "--strict", app
      return
    end

    Dir.mktmpdir(".luma-install-", libexec.to_s) do |dir|
      system "/usr/bin/ditto", "-x", "-k", archive, dir
      staged = Pathname(dir)/"Luma.app"
      system "/usr/bin/codesign", "--verify", "--deep", "--strict", staged
      File.rename(staged, app)
    end
    archive.unlink
  end

  def caveats
    <<~EOS
      Run luma-mac to open the locally built app.
      Its bundle is installed at #{opt_libexec}/Luma.app.
    EOS
  end

  test do
    app = libexec/"Luma.app"
    assert_path_exists bin/"luma-mac"
    installed = Utils.safe_popen_read("/usr/libexec/PlistBuddy", "-c", "Print :CFBundleShortVersionString",
                                      app/"Contents/Info.plist")
    assert_equal version.to_s, installed.strip
    system "/usr/bin/codesign", "--verify", "--deep", "--strict", app
  end
end
