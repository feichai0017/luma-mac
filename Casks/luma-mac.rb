cask "luma-mac" do
  version "0.5.0"
  sha256 "3e6225f54a2357bc028a37f5fd023d7c544d663da1261b7cccbc432ee8e8ad9f"

  url "https://github.com/feichai0017/luma-mac/releases/download/v#{version}/Luma-#{version}-macOS-arm64.dmg"
  name "Luma"
  name "栖光"
  desc "Mac maintenance, storage cleanup, and local AI usage monitor"
  homepage "https://github.com/feichai0017/luma-mac"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Luma.app"
  binary "#{appdir}/Luma.app/Contents/MacOS/Luma", target: "luma-mac-cli"
end
