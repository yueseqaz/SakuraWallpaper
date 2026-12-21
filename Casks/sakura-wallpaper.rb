cask "sakura-wallpaper" do
  version "2.0.0"
  sha256 "0c39afcb7d698ea41266664fab7a9dfeac1fa0f2bef8dd44ca97ab2aa13a3618"

  url "https://github.com/yueseqaz/SakuraWallpaper/releases/download/v#{version}/SakuraWallpaper.dmg"
  name "SakuraWallpaper"
  desc "Video and image wallpaper manager"
  homepage "https://github.com/yueseqaz/SakuraWallpaper"

  depends_on macos: :monterey

  app "SakuraWallpaper.app"
end
