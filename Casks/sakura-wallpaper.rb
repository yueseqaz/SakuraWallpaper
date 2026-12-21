cask "sakura-wallpaper" do
  version "2.1.0"
  sha256 "080135d93f323ecf162cf0f725352cdde9e6a2b818254d19e47348b86005b4c1"

  url "https://github.com/yueseqaz/SakuraWallpaper/releases/download/v#{version}/SakuraWallpaper.dmg"
  name "SakuraWallpaper"
  desc "Video and image wallpaper manager"
  homepage "https://github.com/yueseqaz/SakuraWallpaper"

  depends_on macos: :monterey

  app "SakuraWallpaper.app"
end
