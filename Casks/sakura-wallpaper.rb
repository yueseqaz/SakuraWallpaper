cask "sakura-wallpaper" do
  version "2.1.2"
  sha256 "fd356db1e2930ed741c78593e801681e94f8e17cd9e5c42d82f786095f5fd636"

  url "https://github.com/yueseqaz/SakuraWallpaper/releases/download/v#{version}/SakuraWallpaper.dmg"
  name "SakuraWallpaper"
  desc "Video and image wallpaper manager"
  homepage "https://github.com/yueseqaz/SakuraWallpaper"

  depends_on macos: :monterey

  app "SakuraWallpaper.app"
end
