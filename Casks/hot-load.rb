cask "hot-load" do
  version "1.0.0"
  sha256 "8107b7e5adecd7ddfd4eee4f62816d83d1346bac16dc64b318e168b22e68f655"

  url "https://github.com/dgruhin-hrizn/Hot-Load/releases/download/v#{version}/Hot-Load-#{version}-macOS-arm64.zip"
  name "Hot Load"
  desc "Coordinate CPU and GPU workloads on Apple Silicon"
  homepage "https://github.com/dgruhin-hrizn/Hot-Load"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Hot Load.app"
end
