cask "hot-load" do
  version "1.3.3"
  sha256 "b155d02bbb5e78cb011dd5f56dd761427f6e22acb1c2fee9b08e33c344ef0d46"

  url "https://github.com/dgruhin-hrizn/Hot-Load/releases/download/v#{version}/Hot-Load-#{version}-macOS-arm64.zip"
  name "Hot Load"
  desc "Coordinate CPU and GPU workloads on Apple Silicon"
  homepage "https://github.com/dgruhin-hrizn/Hot-Load"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Hot Load.app"
end
