cask "luma-mac" do
  version "0.12.0"
  sha256 "11ed26adc172d0aa0f2fec531232934bce7dc25ae46a41ebd0c0be3a84ad3379"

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
