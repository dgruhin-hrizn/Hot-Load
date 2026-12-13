cask "hot-load" do
  version "1.2.2"
  sha256 "25437dee54b759395d20037e9a93774e4cf86ba22a443e522f66a9e04fa93d7b"

  url "https://github.com/dgruhin-hrizn/Hot-Load/releases/download/v#{version}/Hot-Load-#{version}-macOS-arm64.zip"
  name "Hot Load"
  desc "Coordinate CPU and GPU workloads on Apple Silicon"
  homepage "https://github.com/dgruhin-hrizn/Hot-Load"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Hot Load.app"
end
