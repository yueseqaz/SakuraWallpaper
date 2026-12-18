# macOS video wallpaper app built with Swift
# SakuraWallpaper

macOS 轻量级视频和图片壁纸应用。
当前版本：`v1.0.3`

[English Documentation](README.md)

## 项目状态

SakuraWallpaper 目前已经完整可用。

后续更新将以必要修正、兼容性维护与现有体验打磨为主，不再为了堆砌功能而继续增加新内容。这个项目会继续坚持轻量、克制、好用的准则。

Sakura 至上。

## 功能特性

- 将视频 (MP4, MOV, GIF) 或图片 (PNG, JPG, HEIC, WebP) 设置为桌面壁纸
- **系统桌面图同步**: 图片会直接同步为系统桌面图；视频会在壁纸切换、锁屏或屏保启动时抓取当前播放画面并同步到系统桌面图
- **壁纸列表**: 单选或多选文件加入列表，点击缩略图切换，也可自动轮播
- **在线壁纸**: 浏览内置的哲风壁纸，也可添加自己的 HTTPS 壁纸网站，下载后加入所选显示器的列表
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

![状态栏菜单](img/Sakurawallpaper2.jpeg)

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
5. 在 **偏好设置** 中调整省电行为、语言或设置新接入显示器的默认配置。

旧版单文件和文件夹配置会在原路径可访问时迁移到壁纸列表。之后向原文件夹放入新文件，不会自动加入列表。

### 在线壁纸

先在侧栏选中显示器，再打开 **在线壁纸**。点击标签栏的 **+** 可添加 HTTPS 壁纸网站，输入 `example.com` 时会自动补全为 HTTPS。添加的网站会被记住，各自使用独立标签页，不显示地址栏；右键点击自定义标签可移除。可以使用网站自己的下载按钮；如果没有下载按钮，点击工具栏的 **保存网页图片** 图标，再点网页上已经显示的图片。保存的是实际显示的版本，可能是缩略图或压缩预览，不会寻找隐藏原图。网站的登录和下载限制仍然有效。

文件会保存到 **偏好设置 → 在线壁纸下载位置** 所选的文件夹，并加入所选显示器的壁纸列表。下载不会立即切换壁纸；点击 **设为壁纸** 或列表中的缩略图即可应用。默认下载位置为 `~/Library/Application Support/SakuraWallpaper/Online Wallpapers`。

### 精选壁纸

在侧栏打开 **精选壁纸**，用标签浏览由本项目维护的壁纸。下载沿用同一保存位置，加入所选显示器的列表，不会自动切换。目录和素材分别通过本仓库的 [清单与维护工具](wallpaper-source/) 和 GitHub Releases 提供。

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
- **检查更新** - 在主窗口右上角检查 GitHub Releases

语言设置已移至 **偏好设置**。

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
├── AppDelegate.swift          # 应用生命周期和状态栏
├── MainWindowController.swift # 主窗口界面
├── WallpaperManager.swift     # 壁纸播放引擎
├── ScreenPlayer.swift         # 单屏幕播放器
├── SettingsManager.swift      # 用户偏好设置存储
├── Localization.swift         # 本地化辅助
├── MediaType.swift            # 文件类型检测
├── ThumbnailItem.swift        # 预览网格项
├── AboutWindowController.swift # 关于窗口
├── main.swift                 # 入口文件
├── build.sh                   # 构建脚本
├── AppIcon.icns               # 应用图标
├── Casks/
│   └── sakura-wallpaper.rb    # Homebrew Cask
├── Resources/
│   ├── en.lproj/              # 英文字符串
│   └── zh-Hans.lproj/         # 中文字符串
├── README.md                  # 英文文档
├── README_CN.md               # 中文文档
├── LICENSE                    # MIT 许可证
└── .gitignore                 # Git 忽略规则
```

## 参与贡献

欢迎提交真正有价值的修正、兼容性维护与体验改进。适合这个项目的变化，应当让 SakuraWallpaper 更稳定、更轻量、更顺手。

## 许可证

MIT License - 详见 [LICENSE](LICENSE)

## 致谢

由 sakura 用心制作。

愿无限进步。
