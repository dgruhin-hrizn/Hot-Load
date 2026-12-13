cask "hot-load" do
  version "1.3.1"
  sha256 "25b302f15c56d685daa4af63b52967d5d9286a0e31bd887647dec328fcc507eb"

  url "https://github.com/dgruhin-hrizn/Hot-Load/releases/download/v#{version}/Hot-Load-#{version}-macOS-arm64.zip"
  name "Hot Load"
  desc "Coordinate CPU and GPU workloads on Apple Silicon"
  homepage "https://github.com/dgruhin-hrizn/Hot-Load"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Hot Load.app"
end
