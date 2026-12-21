# macOS video wallpaper app built with Swift
# SakuraWallpaper

macOS 轻量级视频和图片壁纸应用。
当前版本：`v2.1.3`

[English Documentation](README.md)

## 项目状态

SakuraWallpaper 目前已经完整可用。

后续更新将以必要修正、兼容性维护与现有体验打磨为主，不再为了堆砌功能而继续增加新内容。这个项目会继续坚持轻量、克制、好用的准则。

Sakura 至上。

## 功能特性

- 将视频 (MP4, MOV, GIF) 或图片 (PNG, JPG, HEIC, WebP) 设置为桌面壁纸
- **系统桌面图同步**: 图片会直接同步为系统桌面图；视频会在壁纸切换、锁屏或屏保启动时抓取当前播放画面并同步到系统桌面图
- **壁纸列表**: 单选或多选文件加入列表，点击缩略图切换，也可自动轮播
- **精选壁纸**: 从配置的 GitHub 仓库（默认官方仓库）按标签浏览，列表加载 2048px WebP 预览并缓存；视频壁纸悬停时静音循环播放短预览
- **壁纸上传**: 支持 GitHub OAuth 登录并选择仓库，在 App 内直接上传图片或视频，自动生成 WebP 封面和视频动态预览
- **每屏独立配置**: 每台显示器可独立保存壁纸列表、轮播间隔和随机设置
- **联动轮播**: 联动的显示器共享壁纸列表，并同步切换壁纸
- **调度中心与多屏稳定性**: 壁纸无缝覆盖所有虚拟桌面空间，并在显示器重新连接时瞬间恢复
- **低电量自动暂停**: 当电池电量低于或等于 20% 且未充电时，自动暂停壁纸播放
- 多显示器支持与强大的屏幕识别机制
- 视频壁纸自动循环播放
- 从最近使用记录快速切换壁纸
- 开机自启动支持
- 手动暂停/恢复播放控制
- 中英文双语界面

## 截图

![主窗口](img/Sakurawallpaper1.jpeg)

![偏好设置](img/Sakurawallpaper2.jpeg)

![SakuraWallpaper Demo](img/video.gif)

## 支持格式

**视频**
- MP4, MOV, M4V
- GIF (动态)

**图片**
- PNG, JPG, JPEG
- HEIC
- WebP, BMP, TIFF

## 安装

### 下载安装

从 [Releases](https://github.com/yueseqaz/SakuraWallpaper/releases) 下载最新的 `SakuraWallpaper.dmg`，将 SakuraWallpaper 拖入应用程序文件夹。
或者
```
brew tap yueseqaz/sakura-wallpaper https://github.com/yueseqaz/SakuraWallpaper.git
brew install --cask yueseqaz/sakura-wallpaper/sakura-wallpaper
```

### 从源码构建

```
git clone https://github.com/yueseqaz/SakuraWallpaper.git
cd SakuraWallpaper
./build.sh
open build/SakuraWallpaper.app
```

要求: macOS 12.0+, Xcode Command Line Tools

## 使用方法

1. 在左侧选择显示器，点击预览下方的 **添加壁纸**，单选或多选文件；也可将文件拖入预览区。
2. 点击缩略图切换壁纸；右键选择 **从列表移除**，不会删除原文件。
3. 列表有至少两张壁纸时，可在 **轮播设置** 中调整间隔、开启 **随机轮播** 或关闭轮播。
4. 在侧栏显示器行右侧点击联动图标，即可共享壁纸列表和轮播设置。
5. 打开侧栏的 **偏好设置** 页面，可以检查软件更新、调整省电行为、语言、缓存设置，或设置新接入显示器的默认配置；**关于** 页面显示版本号、仓库链接和软件介绍。

旧版单文件和文件夹配置会在原路径可访问时迁移到壁纸列表。之后向原文件夹放入新文件，不会自动加入列表。

### 精选壁纸

在侧栏打开 **精选壁纸**，用标签浏览由配置的 GitHub 仓库提供的壁纸（默认读取官方仓库）。壁纸按原始宽高比以瀑布流大图展示：图片加载最长边 2048px 的高质量 WebP 浏览图；视频默认显示 WebP 封面并带有 **▶ 视频** 标识，鼠标悬停时会自动静音循环播放 3 秒、480p 的 H.264 短预览，移开后立即停止。

文件会保存到 **偏好设置 → 精选壁纸下载位置** 所选的文件夹（默认 `~/Library/Application Support/SakuraWallpaper/Featured Wallpapers`），并加入所选显示器的列表，不会自动切换；点击 **设为壁纸** 或列表中的缩略图即可应用；偏好设置里也可以直接 **打开文件夹** 查看当前目录。只有主动下载时才保存完整原图或原视频。显示缓存按最近使用淘汰，默认上限 256 MB，可在偏好设置中调整上限或手动清除缓存。目录和素材通过本仓库的 [清单与维护工具](wallpaper-source/) 和 GitHub Releases 提供。

### 壁纸上传

侧栏的 **壁纸上传** 页面可以选择本地图片或视频，填写标题、ID 和标签后直接发布到配置的 GitHub 仓库：图片会自动生成 2048px WebP 浏览图；视频会自动生成 WebP 封面和短 H.264 动态预览；随后创建 `wallpapers-*` Release、上传原文件和预览文件，并更新仓库里的 `wallpaper-source/catalog.json`。

在 **偏好设置 → GitHub 仓库与上传** 中提供两个 Tab：「GitHub 登录」通过 GitHub OAuth Device Flow 在浏览器输入验证码授权后自动读取用户名、选择仓库并填入默认分支；「手动配置」可以手动填写仓库信息与带 `repo` 权限的 Personal Access Token。支持退出 GitHub 登录、清空 Token、在 App 内直接创建新仓库；OAuth 令牌过期时会自动刷新。Token 保存在本地偏好设置中，不使用钥匙串。精选壁纸目录也会使用这里配置的仓库和分支；未配置时默认使用官方仓库，首次上传到空仓库时会自动创建默认目录。内置的 `wallpaper-source/prepare-release.py` 仍可用于本地批量发布。

### 系统桌面图同步说明

- 图片壁纸会立即同步到系统桌面图
- 视频壁纸会在切换壁纸时抓取当前播放帧并同步
- 锁屏或启动屏保时，会再次根据当前屏幕正在显示的内容刷新系统桌面图

### 省电模式说明

- 仅在“电量 `<=20%` 且未充电”时触发自动暂停
- 自动暂停与手动暂停是两种不同状态

### 状态栏菜单

- **打开 SakuraWallpaper** - 打开主窗口
- **状态: 正在运行/手动暂停/低电量自动暂停/无** - 实时状态显示
- **暂停** - 子菜单：支持“所有屏幕”与“按屏幕”暂停/恢复
- **省电模式** - 开启低电量自动暂停（<=20% 且未充电）
- **下一张壁纸** - 支持“所有屏幕”与“按屏幕切换下一张”（快捷键 `n` 作用于所有屏幕）
- **最近使用** - 切换到用过的壁纸，保留列表中的其他壁纸
- **软件更新** - 启动后后台静默检查更新；发现新版本时在偏好设置和关于页显示红点，可查看更新内容并直接下载 DMG 打开；也可在偏好设置中手动点击 **检查更新**

语言和软件更新设置已移至 **偏好设置**。

## 修复"应用已损坏"提示

如果打开时提示"SakuraWallpaper 已损坏，无法打开"，请在终端执行：

```
xattr -cr /Applications/SakuraWallpaper.app
```

这会移除 macOS 为网络下载应用添加的隔离属性。

## 系统要求

- macOS 12.0 Monterey 或更高版本
- 支持多显示器

## 项目结构

```
SakuraWallpaper/
├── Sources/
│   ├── SakuraWallpaper/              # App 入口与界面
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
│   └── SakuraWallpaperCore/          # 核心库（SwiftPM target）
│       ├── WallpaperManager.swift
│       ├── ScreenPlayer.swift
│       ├── SettingsManager.swift
│       ├── FeaturedWallpaperCatalog.swift
│       ├── FeaturedWallpaperFile.swift
│       └── ...
├── Tests/SakuraWallpaperCoreTests/   # 单元测试
├── Assets/
│   ├── AppIcon.icns                  # 应用图标
│   └── bg.jpg                        # DMG 背景图
├── Resources/                        # 本地化与图标资源
├── Casks/                            # Homebrew Cask
├── scripts/                          # 发布辅助脚本
├── wallpaper-source/                 # 精选壁纸目录与发布工具
├── docs/                             # 文档
├── img/                              # README 截图
├── build.sh                          # 构建脚本
├── Package.swift                     # SwiftPM 配置
├── SakuraWallpaper.entitlements      # 签名权限
├── README.md                         # 英文文档
├── README_CN.md                      # 中文文档
├── LICENSE                           # MIT 许可证
└── .gitignore                        # Git 忽略规则
```

## 参与贡献

欢迎提交真正有价值的修正、兼容性维护与体验改进。适合这个项目的变化，应当让 SakuraWallpaper 更稳定、更轻量、更顺手。

## 许可证

MIT License - 详见 [LICENSE](LICENSE)

## 致谢

由 sakura 用心制作。

愿无限进步。
