cask "luma-mac" do
  version "0.3.0"
  sha256 "86a0d2502d84d043064179a2d9ad5a4847afc35b84490fc6d0c2d51ab9a5f3b2"

  url "https://github.com/feichai0017/luma-mac/releases/download/v#{version}/Luma-#{version}-macOS-arm64.zip"
  name "Luma"
  name "栖光"
  desc "Mac maintenance, storage cleanup, and local AI usage monitor"
  homepage "https://github.com/feichai0017/luma-mac"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Luma.app"
  binary "#{appdir}/Luma.app/Contents/MacOS/Luma", target: "luma-mac-cli"
end
