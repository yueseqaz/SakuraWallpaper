# macOS video wallpaper app built with Swift
# SakuraWallpaper

A lightweight video and image wallpaper application for macOS.
Current version: `v1.0.3`

[Chinese Documentation](README_CN.md)

## Project Status

SakuraWallpaper is complete and fully usable in its current form.

Future updates will focus on necessary fixes, compatibility upkeep, and polishing what already exists. New features will no longer be added for the sake of accumulation. The project will continue to follow a lightweight standard: keep it focused, keep it clean, keep it useful.

Sakura first.

## Features

- Set videos (MP4, MOV, GIF) or images (PNG, JPG, HEIC, WebP) as desktop wallpaper
- **System Desktop Sync**: Images are applied directly as the system desktop picture; videos sync the currently playing frame to the system desktop on wallpaper changes and lock/screen saver start
- **Wallpaper List**: Add one or more files, preview them in a thumbnail grid, and rotate through the list automatically
- **Online Wallpapers**: Browse 哲风壁纸 and add your own HTTPS wallpaper sites. Download wallpapers into the selected display’s list.
- **Per-Screen Independent Rotation**: Each display can save its own wallpaper list, interval, and shuffle setting
- **Synchronized Linking**: Linked displays share a wallpaper list and switch wallpapers together
- **Mission Control Resilience**: Wallpapers seamlessly span across all virtual spaces and instantly recover during monitor reattachments
- **Low Battery Auto Pause**: Automatically pauses wallpaper playback when battery level is at or below 20% and not charging
- Multi-display support with robust monitor detection
- Video wallpaper with automatic loop playback
- Recent wallpapers for quick switching
- Launch at login support
- Manual Pause/Resume control
- Bilingual interface (English / Chinese)

## Screenshots

![Main Window](img/Sakurawallpaper1.jpeg)

![Status Bar Menu](img/Sakurawallpaper2.jpeg)

![SakuraWallpaper Demo](img/video.gif)

## Supported Formats

**Video**
- MP4, MOV, M4V
- GIF (animated)

**Image**
- PNG, JPG, JPEG
- HEIC
- WebP, BMP, TIFF

## Installation

### Download

Download the latest `SakuraWallpaper.dmg` from [Releases](https://github.com/yueseqaz/SakuraWallpaper/releases) and drag SakuraWallpaper to Applications folder.
OR
```
brew tap yueseqaz/sakura-wallpaper https://github.com/yueseqaz/SakuraWallpaper.git
brew install --cask yueseqaz/sakura-wallpaper/sakura-wallpaper
```

### Build from Source

```
git clone https://github.com/yueseqaz/SakuraWallpaper.git
cd SakuraWallpaper
./build.sh
open build/SakuraWallpaper.app
```

Requirements: macOS 12.0+, Xcode Command Line Tools

## Usage

1. Select a display in the sidebar, then click **Add Wallpapers** below the preview. Choose one or more files, or drag them onto the preview.
2. Click a thumbnail to apply that wallpaper. To take it out of the list without deleting the file, right-click it and choose **Remove from List**.
3. With two or more wallpapers, use **Rotation Settings** to adjust the interval, turn on **Shuffle**, or disable rotation.
4. Click the link icon at the right of a display row to share a wallpaper list and rotation settings.
5. Open **Preferences** to set battery-saving behavior, language, or how new displays are configured.

Existing single-wallpaper and folder configurations are migrated to a saved list when available. The list does not watch folders for new files.

### Online Wallpapers

Select a display and open **Online Wallpapers** in the sidebar. Click **+** to add an HTTPS wallpaper site; entering `example.com` automatically supplies the HTTPS scheme. Added sites are remembered and open in their own tabs without an address bar. Right-click a custom tab to remove it. Use the site’s download controls, or click **Save an Image from This Page** in the toolbar and then click an image the page is already showing. This saves the displayed rendition, which may be a preview rather than the original. Site sign-in requirements and download limits still apply.

Downloaded media is saved to the folder selected in **Preferences → Online Wallpaper Downloads** and added to the display’s list without switching the current wallpaper. Click **Set as Wallpaper** or select its thumbnail to apply it. The default folder is `~/Library/Application Support/SakuraWallpaper/Online Wallpapers`.

### Featured Wallpapers

Open **Featured Wallpapers** in the sidebar and browse the project’s collection by tag. Downloads go to the same folder and are added to the selected display’s list without changing its wallpaper. The [catalog and maintenance tools](wallpaper-source/) live in this repository; media is published as GitHub Release assets.

### System Desktop Sync Behavior

- Image wallpapers are pushed to the system desktop immediately
- Video wallpapers snapshot the current playback frame when the wallpaper changes
- Locking the screen or starting the screen saver triggers another sync using the current on-screen content

### Battery Saver Behavior

- When enabled, wallpapers auto-pause only if battery is `<=20%` and the Mac is not charging
- This auto-pause is different from manual pause in the menu

### Status Bar Menu

- **Open SakuraWallpaper** - Open main window
- **Status: Live/Manually Paused/Low Battery Auto Paused/None** - Real-time informational readout
- **Pause** - Submenu with `All Screens` and per-screen pause/resume actions
- **Battery Saver** - Enable low-battery auto pause (<=20% and not charging)
- **Next Wallpaper** - Includes `All Screens` plus per-screen next actions (shortcut `n` applies to all screens)
- **Recent** - Apply a previously used file without replacing the wallpaper list
- **Check for Updates** - Check GitHub Releases from the top-right button in the main window

Language is now managed in **Preferences**.

## Fix "App is Damaged" Error

If you see "SakuraWallpaper is damaged and can't be opened", run this command in Terminal:

```
xattr -cr /Applications/SakuraWallpaper.app
```

This removes the quarantine attribute that macOS applies to apps downloaded from the internet.

## System Requirements

- macOS 12.0 Monterey or later
- Supports multiple displays

## Project Structure

```
SakuraWallpaper/
├── AppDelegate.swift          # App lifecycle and status bar
├── MainWindowController.swift # Main window UI
├── WallpaperManager.swift     # Wallpaper playback engine
├── ScreenPlayer.swift         # Individual screen player
├── SettingsManager.swift      # User preferences storage
├── Localization.swift         # Localization helper
├── MediaType.swift            # File type detection
├── ThumbnailItem.swift        # Collection view item for previews
├── AboutWindowController.swift # About window
├── main.swift                 # Entry point
├── build.sh                   # Build script
├── AppIcon.icns               # App icon
├── Casks/
│   └── sakura-wallpaper.rb    # Homebrew Cask
├── Resources/
│   ├── en.lproj/              # English strings
│   └── zh-Hans.lproj/         # Chinese strings
├── README.md                  # English documentation
├── README_CN.md               # Chinese documentation
├── LICENSE                    # MIT License
└── .gitignore                 # Git ignore rules
```

## Contributing

Thoughtful fixes, compatibility updates, and quality improvements are welcome. Changes that keep SakuraWallpaper stable, lightweight, and pleasant to use are the best fit for the project.

## License

MIT License - see [LICENSE](LICENSE) for details.

## Acknowledgments

Made with care by sakura.

May there be endless progress.
