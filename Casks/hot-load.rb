cask "hot-load" do
  version "1.3.2"
  sha256 "88673d0351c631b04ccd2b71ff4930cffb10786cc6b9660c0ccb5f2e2e161d4f"

  url "https://github.com/dgruhin-hrizn/Hot-Load/releases/download/v#{version}/Hot-Load-#{version}-macOS-arm64.zip"
  name "Hot Load"
  desc "Coordinate CPU and GPU workloads on Apple Silicon"
  homepage "https://github.com/dgruhin-hrizn/Hot-Load"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Hot Load.app"
end
