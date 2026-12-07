class LumaMacSource < Formula
  desc "Build the Luma macOS maintenance and local AI usage monitor from source"
  homepage "https://github.com/feichai0017/luma-mac"
  url "https://github.com/feichai0017/luma-mac.git",
      tag:      "v0.4.0",
      revision: "74859968a4fa56f472acf11650d9d52d2e8604e0"
  license "MIT"

  depends_on xcode: ["16.0", :build]
  depends_on arch: :arm64
  depends_on macos: :sonoma

  def install
    # Homebrew already sandboxes this build. SwiftPM manifests and the SDK's
    # SwiftUI compiler macros cannot open a nested sandbox on macOS.
    config = buildpath/"Homebrew.xcconfig"
    config.write "OTHER_SWIFT_FLAGS = $(inherited) -Xfrontend -disable-sandbox\n"
    ENV["XCODE_XCCONFIG_FILE"] = config.to_s
    system "/bin/bash", "Scripts/build-app.sh", "--disable-sandbox"
    libexec.install "dist/Luma.app"
    (bin/"luma-mac").write <<~SH
      #!/bin/sh
      case "$1" in
        agent|mcp|gateway|quota|cpa) exec "#{opt_libexec}/Luma.app/Contents/MacOS/Luma" "$@" ;;
      esac
      exec /usr/bin/open -a "#{opt_libexec}/Luma.app" --args "$@"
    SH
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
