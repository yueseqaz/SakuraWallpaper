cask "sakura-wallpaper" do
  version "2.1.1"
  sha256 "db43b4e119dd6119668759aaf619eb66c2e91c666c0dfb6fe08638e24c3bc25a"

  url "https://github.com/yueseqaz/SakuraWallpaper/releases/download/v#{version}/SakuraWallpaper.dmg"
  name "SakuraWallpaper"
  desc "Video and image wallpaper manager"
  homepage "https://github.com/yueseqaz/SakuraWallpaper"

  depends_on macos: :monterey

  app "SakuraWallpaper.app"
end
