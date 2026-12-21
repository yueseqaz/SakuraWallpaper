# macOS video wallpaper app built with Swift
# SakuraWallpaper

A lightweight video and image wallpaper application for macOS.
Current version: `v2.1.2`

[Chinese Documentation](README_CN.md)

## Project Status

SakuraWallpaper is complete and fully usable in its current form.

Future updates will focus on necessary fixes, compatibility upkeep, and polishing what already exists. New features will no longer be added for the sake of accumulation. The project will continue to follow a lightweight standard: keep it focused, keep it clean, keep it useful.

Sakura first.

## Features

- Set videos (MP4, MOV, GIF) or images (PNG, JPG, HEIC, WebP) as desktop wallpaper
- **System Desktop Sync**: Images are applied directly as the system desktop picture; videos sync the currently playing frame to the system desktop on wallpaper changes and lock/screen saver start
- **Wallpaper List**: Add one or more files, preview them in a thumbnail grid, and rotate through the list automatically
- **Featured Wallpapers**: Browse by tag from the configured GitHub repository (official repository by default), with cached 2048 px WebP previews; video cards play a short muted preview on hover
- **Wallpaper Upload**: Sign in with GitHub OAuth, choose a repository, and publish images or videos with generated WebP posters and short H.264 motion previews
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

![Preferences](img/Sakurawallpaper2.jpeg)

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
5. Open the **Preferences** page in the sidebar to check for software updates, set battery-saving behavior, language, cache settings, or how new displays are configured. The **About** page shows the version, repository link, and app introduction.

Existing single-wallpaper and folder configurations are migrated to a saved list when available. The list does not watch folders for new files.

### Featured Wallpapers

Open **Featured Wallpapers** in the sidebar and browse wallpapers by tag from the configured GitHub repository (the official repository is used by default). Wallpapers are shown as large images in a natural-aspect-ratio masonry layout: images use a 2048 px high-quality WebP preview, while videos show a WebP poster with a **▶ Video** badge and play a 3-second muted 480p H.264 preview on hover, stopping when the pointer leaves.

Downloads are saved to the folder selected in **Preferences → Featured Wallpaper Downloads** (default `~/Library/Application Support/SakuraWallpaper/Featured Wallpapers`) and added to the selected display’s list without changing its wallpaper; click **Set as Wallpaper** or its library thumbnail to apply it. Preferences also includes **Open Folder** to open the current download directory. Only an explicit download saves the complete original image or video. The display cache uses least-recently-used eviction with a default 256 MB limit, configurable in Preferences with a clear-cache button. The [catalog and maintenance tools](wallpaper-source/) live in this repository; media is published as GitHub Release assets.

### Wallpaper Upload

The **Wallpaper Upload** page in the sidebar lets you pick local images or videos, edit title/ID/tags, and publish them directly to the configured GitHub repository. Images get a generated 2048 px WebP preview; videos get a WebP poster plus a short H.264 motion preview. The app then creates a `wallpapers-*` Release, uploads the original and preview assets, and updates `wallpaper-source/catalog.json`.

Under **Preferences → GitHub Repository & Uploads**, two tabs are available: **GitHub Sign In** uses OAuth Device Flow — enter the verification code in the browser, then choose a repository, and the username and default branch are filled automatically; **Manual Setup** lets you enter repository details and a `repo`-scoped Personal Access Token manually. Tokens are stored locally in preferences, not the Keychain. Featured Wallpapers reads from the same configured repository and branch, falling back to the official repository when no repository is configured; an empty repository gets a default catalog on first upload. The bundled `wallpaper-source/prepare-release.py` remains available for local batch publishing.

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
- **Software Updates** - Checks silently in the background at launch; when an update is available, Preferences and About show a red dot with release notes and one-click DMG download; manual **Check for Updates** remains in Preferences

Language and software update settings are now managed in **Preferences**.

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
├── Sources/
│   ├── SakuraWallpaper/              # App entry point and UI
│   │   ├── main.swift
│   │   ├── AppDelegate.swift
│   │   ├── MainWindowController.swift
│   │   ├── WallpaperStudioView.swift
│   │   ├── WallpaperUploaderView.swift
│   │   ├── FeaturedWallpaperBrowser.swift
│   │   ├── StudioPreviewSurface.swift
│   │   ├── WebPEncoder.swift
│   │   ├── LucideIcon.swift
│   │   └── AboutWindowController.swift
│   └── SakuraWallpaperCore/          # Core library (SwiftPM target)
│       ├── WallpaperManager.swift
│       ├── ScreenPlayer.swift
│       ├── SettingsManager.swift
│       ├── FeaturedWallpaperCatalog.swift
│       ├── FeaturedWallpaperFile.swift
│       └── ...
├── Tests/SakuraWallpaperCoreTests/   # Unit tests
├── Assets/
│   ├── AppIcon.icns                  # App icon
│   └── bg.jpg                        # DMG background
├── Resources/                        # Localizations and icons
├── Casks/                            # Homebrew Cask
├── scripts/                          # Release helper scripts
├── wallpaper-source/                 # Featured catalog and publishing tools
├── docs/                             # Documentation
├── img/                              # README screenshots
├── build.sh                          # Build script
├── Package.swift                     # SwiftPM manifest
├── SakuraWallpaper.entitlements      # Signing entitlements
├── README.md                         # English documentation
├── README_CN.md                      # Chinese documentation
├── LICENSE                           # MIT license
└── .gitignore                        # Git ignore rules
```

## Contributing

Thoughtful fixes, compatibility updates, and quality improvements are welcome. Changes that keep SakuraWallpaper stable, lightweight, and pleasant to use are the best fit for the project.

## License

MIT License - see [LICENSE](LICENSE) for details.

## Acknowledgments

Made with care by sakura.

May there be endless progress.
