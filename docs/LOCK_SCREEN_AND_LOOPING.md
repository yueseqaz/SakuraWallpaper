# 锁屏播放与视频循环

> 原生锁屏视频实验已从应用设置和构建中移除。当前版本仍支持在锁屏时同步静态帧。以下保留实验结果和视频循环的实现记录。

## 实验结果

SakuraWallpaper 已实现桌面视频无缝循环。原生锁屏动画需要另一条系统集成路径，实验未跑通：

- 视频循环属于现有播放器的小幅改造，`ScreenPlayer` 现在使用 `AVQueuePlayer + AVPlayerLooper`，让下一轮视频在当前轮结束前进入队列。
- 锁屏动画不能通过把 `NSWindow` 调到更高的 `window.level` 实现。锁屏由 `loginwindow`/`WallpaperAgent` 合成，普通应用窗口会被挡住。
- 实验中曾嵌入一个 Wallpaper ExtensionKit 扩展，尝试在 macOS 26+ 由扩展交付系统锁屏画面。未验证原生播放成功，扩展已移除；现有实现继续同步静态帧。
- macOS 27.0.1 实测：WallpaperAgent 启动扩展并请求画面，但扩展在 `ExtensionFoundation._EXRunningExtension` 初始化时触发 `SIGTRAP`，宿主收到 XPC 错误 `4099`。确认加载了测试构建；改用 `ConnectionHandler`，以及按 App Extension 模式编译并移除占位签名身份，两次试验均未通过启动握手。尚未进入视频首帧阶段，不应把静态同步视作此次启动崩溃的原因。

- 纯色对照：用 Command Line Tools 构建并由 WallpaperAgent 启动两份临时扩展（一份沿用 plist 扩展点声明，一份另加显式 `AppExtensionPoint.Bind`）。两者都没有视频播放器，不读壁纸列表，并且只在接收连接后才加载壁纸运行时。两者均完成扩展实例初始化，但在读取 `configuration`、接收连接或创建纯色 surface 前，于同一系统框架位置触发 `SIGTRAP`。因此还没有验证真正的锁屏动画；单独更换解码器、截图或播放器不会修复这个启动问题。

当前项目最低支持 macOS 12，而上游文档要求 macOS 26 或更高版本。macOS 12--25 保留现有的静态帧降级方案。

## WallpaperMachine 的锁屏路径

上游实现可以拆成四层：

1. **宿主应用发布配置**：应用把当前壁纸、显示器映射、缩放/定位和资源路径写入交换目录，并通过系统壁纸选择机制请求启用。它不会把桌面播放器窗口带到登录界面。
2. **ExtensionKit 扩展接管 surface**：macOS 锁屏时启动扩展，扩展接收 `acquire` 请求，为每个显示器创建自己的 `CALayer`/`CAContext` surface，并在首帧准备好后确认就绪。
3. **扩展内部播放视频**：普通视频用 `AVPlayerLayer`，播放器是 `AVQueuePlayer`，循环由 `AVPlayerLooper` 预排队完成；视频轨道单独决定循环范围，避免音轨比画面长导致每次循环末尾停顿。扩展不解码音频、不接管系统媒体播放，也不阻止显示器休眠。
4. **扩展自己处理暂停和恢复**：扩展每次根据显示器是否唤醒、当前会话是否在 console、是否锁屏来重新判断播放状态。锁屏、唤醒、切换用户和显示器变化只触发重新检查，不依赖某一个通知一定到达。

这也是为什么“锁屏还能播放”不是 `handleScreenLocked` 收到通知后继续调用 `play()` 就能完成的：收到通知的仍然是桌面应用，而真正显示锁屏内容的是系统拥有的扩展 surface。

## 当前代码的循环实现

旧实现监听 `AVPlayerItemDidPlayToEndTime`，结束后对同一个播放器执行 `seek(.zero)`。这条路径要重新寻找关键帧并重新填充解码器，循环边界通常会短暂冻结。

现在的 `ScreenPlayer.setupVideoPlayer()`：

```swift
let queuePlayer = AVQueuePlayer()
queuePlayer.actionAtItemEnd = .advance
playerLooper = AVPlayerLooper(
    player: queuePlayer,
    templateItem: item,
    timeRange: videoTrackRange
)
```

`AVPlayerLooper` 会提前创建下一份 `AVPlayerItem`，当前 item 播放结束后直接切换到已准备好的 item。循环范围优先取视频轨道的 `timeRange`；如果容器元数据不可读，则退回到整段 item。这样即使文件带有比视频更长的音轨，末尾画面也不会等待音频排空。

源视频本身如果首尾画面差异很大，仍然会看到内容上的跳变；播放器只能消除解码和 seek 造成的黑帧/停顿，不能改变视频素材的首尾画面。

## 如果继续实现真正锁屏动画

建议保持双路径：

- **macOS 26+**：新增 `WallpaperMachineExtension.appex` 类似的 ExtensionKit target；宿主负责发布配置和资源，扩展负责 surface、视频循环、首帧确认、暂停/恢复和崩溃恢复。
- **macOS 12--25**：保留现有系统桌面图片同步。锁屏事件抓取当前帧，解锁时删除临时快照并恢复用户原桌面图。

这项工作还需要处理扩展签名、沙盒资源访问、显示器热插拔、配置版本和系统私有 `WallpaperExtensionKit` ABI 的兼容性。上游通过运行时加载并校验该私有框架来适配 macOS 26/27，因此它不是一个只添加几行 Swift 的改动，也不适合作为 macOS 12 的普通 AppKit 功能直接回填。
