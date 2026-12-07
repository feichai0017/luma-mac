cask "luma-mac" do
  version "0.4.1"
  sha256 "f8e2f25fec5333a84ef3c953af417c0582f1aff4841e4c08ffc6e12770e9b79c"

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
