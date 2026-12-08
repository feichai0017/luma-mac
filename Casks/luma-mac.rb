cask "luma-mac" do
  version "0.9.0"
  sha256 "a49807cc5a3821c6bfdd004314a5ff934a276ba4c8d07824d257105ab1b8e5f2"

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
