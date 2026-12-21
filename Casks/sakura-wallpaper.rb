cask "sakura-wallpaper" do
  version "2.1.3"
  sha256 "3f5a03d947925acdd2c88416105637d060818b84ac2c70f17c9bd94b9425e816"

  url "https://github.com/yueseqaz/SakuraWallpaper/releases/download/v#{version}/SakuraWallpaper.dmg"
  name "SakuraWallpaper"
  desc "Video and image wallpaper manager"
  homepage "https://github.com/yueseqaz/SakuraWallpaper"

  depends_on macos: :monterey

  app "SakuraWallpaper.app"
end
