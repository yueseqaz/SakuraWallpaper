import Cocoa
import Darwin

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var statusMenuItem: NSMenuItem!
    private var mainWindow: MainWindowController?
    private var mainWindowCloseObserver: NSObjectProtocol?
    var wallpaperManager: WallpaperManager!
    var recentMenu: NSMenu!
    var aboutWindow: AboutWindowController?
    var pauseItem: NSMenuItem!
    var pauseMenu: NSMenu!
    var pauseAllItem: NSMenuItem!
    var autoPauseItem: NSMenuItem!
    var nextMenuItem: NSMenuItem!
    var nextWallpaperMenu: NSMenu!

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.installEditingMenu()
        wallpaperManager = WallpaperManager()
        setupStatusBar()
        UpdateChecker.shared.scheduleSilentCheck()

        SettingsManager.shared.runCleanSlateInitIfNeeded()
        LegacyWallpaperSelection.restoreIfNeeded()
        wallpaperManager.restoreAllScreens()
        if !SettingsManager.shared.onboardingCompleted {
            mainWindowController().runOnboardingIfNeeded()
        }
    }

    // The status-item menu is not a main menu. Register standard edit shortcuts with
    // the app so AppKit can route them to the focused text field or text view.
    static func installEditingMenu() {
        let mainMenu = NSMenu()
        mainMenu.addItem(NSMenuItem()) // AppKit reserves the first item for the application menu.
        let editMenu = NSMenu(title: "menu.edit".localized)
        editMenu.addItem(withTitle: "menu.cut".localized, action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "menu.copy".localized, action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "menu.paste".localized, action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "menu.selectAll".localized, action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        wallpaperManager.stopAll()
        wallpaperManager.stopAllSecurityScopedAccess()
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = LucideIcon.flower.image(at: 18)
        statusItem.button?.setAccessibilityLabel("app.name".localized)

        let menu = NSMenu()

        let openItem = NSMenuItem(title: "menu.open".localized, action: #selector(openMain), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        statusMenuItem = NSMenuItem(title: "menu.status".localized("ui.notSet".localized), action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        pauseMenu = NSMenu(title: "menu.pause".localized)
        pauseItem = NSMenuItem(title: "menu.pause".localized, action: nil, keyEquivalent: "")
        pauseItem.submenu = pauseMenu
        menu.addItem(pauseItem)

        nextWallpaperMenu = NSMenu(title: "menu.nextWallpaper".localized)
        nextMenuItem = NSMenuItem(title: "menu.nextWallpaper".localized, action: nil, keyEquivalent: "")
        nextMenuItem.submenu = nextWallpaperMenu
        menu.addItem(nextMenuItem)

        autoPauseItem = NSMenuItem(title: "menu.autoPause".localized, action: #selector(toggleAutoPause), keyEquivalent: "")
        autoPauseItem.target = self
        menu.addItem(autoPauseItem)

        menu.addItem(.separator())

        recentMenu = NSMenu(title: "menu.recent".localized)
        let recentItem = NSMenuItem(title: "menu.recent".localized, action: nil, keyEquivalent: "")
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)

        let quitItem = NSMenuItem(title: "menu.quit".localized, action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        menu.delegate = self
        rebuildRecentMenu()
    }

    func rebuildRecentMenu() {
        recentMenu.removeAllItems()
        let history = SettingsManager.shared.wallpaperHistory
        for path in history {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), !directory.boolValue,
                  MediaType.detect(URL(fileURLWithPath: path)) != .unsupported else { continue }
            let filename = (path as NSString).lastPathComponent
            let item = NSMenuItem(title: filename, action: #selector(switchToRecent(_:)), keyEquivalent: "")
            item.representedObject = path
            item.target = self

            // Check if this path is currently active on any screen
            let isActive = NSScreen.screens.contains { screen in
                wallpaperManager.currentFile(for: SettingsManager.screenIdentifier(screen))?.path == path
            }
            item.state = isActive ? .on : .off

            let icon = iconFor(path: path)
            item.image = icon
            requestAsyncIcon(for: path, item: item)

            recentMenu.addItem(item)
        }
        if recentMenu.items.isEmpty {
            let empty = NSMenuItem(title: "menu.empty".localized, action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentMenu.addItem(empty)
        }
    }

    private func iconFor(path: String) -> NSImage? {
        return NSWorkspace.shared.icon(forFile: path)
    }

    private func requestAsyncIcon(for path: String, item: NSMenuItem) {
        let url = URL(fileURLWithPath: path)
        ThumbnailProvider.shared.requestThumbnail(for: url, size: NSSize(width: 20, height: 20)) { [weak item] image in
            guard let item else { return }
            guard let image else { return }
            item.image = image
        }
    }

    @objc func switchToRecent(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: path)
        var handledLinkedDisplays = false
        do {
            for screen in NSScreen.screens {
                let linked = SettingsManager.shared.screenConfig(for: SettingsManager.screenIdentifier(screen)).isSynced
                if linked && handledLinkedDisplays { continue }
                try wallpaperManager.addWallpapers([url], to: screen, selectAdded: true)
                if linked { handledLinkedDisplays = true }
            }
        } catch {
            NSAlert(error: error).runModal()
        }
        mainWindow?.updateUI()
        rebuildRecentMenu()
    }

    @objc func clearHistory() {
        SettingsManager.shared.wallpaperHistory = []
        rebuildRecentMenu()
    }

    private func rebuildNextWallpaperMenu() {
        nextWallpaperMenu.removeAllItems()

        let allItem = NSMenuItem(title: "ui.allScreens".localized, action: #selector(nextWallpaperAllScreens), keyEquivalent: "n")
        allItem.target = self
        allItem.isEnabled = wallpaperManager.hasAnyNextWallpaperTarget
        nextWallpaperMenu.addItem(allItem)
        nextWallpaperMenu.addItem(.separator())

        for (index, screen) in NSScreen.screens.enumerated() {
            let displayName: String
            if #available(macOS 10.15, *) {
                displayName = screen.localizedName
            } else {
                displayName = "screen.display".localized(index + 1)
            }
            let item = NSMenuItem(title: displayName, action: #selector(nextWallpaperForScreen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = screen
            item.isEnabled = wallpaperManager.canGoNextWallpaper(for: screen)
            nextWallpaperMenu.addItem(item)
        }
    }

    @objc func openMain() {
        let controller = mainWindowController()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func stopWallpaper() {
        wallpaperManager.stopAll()
        for screen in NSScreen.screens {
            let id = SettingsManager.screenIdentifier(screen)
            SettingsManager.shared.setScreenConfig(Screen_Config.default, for: id)
        }
        mainWindow?.updateUI()
        rebuildRecentMenu()
    }

    @objc func togglePauseAllFromMenu() {
        if wallpaperManager.isPaused {
            wallpaperManager.resume()
        } else {
            wallpaperManager.pause()
        }
        updatePauseItem()
        mainWindow?.updateUI()
    }

    @objc func togglePauseForScreen(_ sender: NSMenuItem) {
        guard let screen = sender.representedObject as? NSScreen else { return }
        if wallpaperManager.isScreenPaused(screen) {
            wallpaperManager.resumeScreen(screen)
        } else {
            wallpaperManager.pauseScreen(screen)
        }
        mainWindow?.updateUI()
    }

    @objc func toggleAutoPause() {
        SettingsManager.shared.pauseWhenInvisible = !SettingsManager.shared.pauseWhenInvisible
        wallpaperManager.checkPlaybackState()
        updateAutoPauseItem()
        mainWindow?.updateUI()
    }

    private func rebuildPauseMenu() {
        pauseMenu.removeAllItems()

        let allSuffix = wallpaperManager.isPaused ? " - \("menu.resume".localized)" : " - \("menu.pause".localized)"
        pauseAllItem = NSMenuItem(title: "\("ui.allScreens".localized)\(allSuffix)", action: #selector(togglePauseAllFromMenu), keyEquivalent: "p")
        pauseAllItem.target = self
        pauseAllItem.state = wallpaperManager.isPaused ? .on : .off
        pauseAllItem.isEnabled = wallpaperManager.isActive
        pauseMenu.addItem(pauseAllItem)
        pauseMenu.addItem(.separator())

        for (index, screen) in NSScreen.screens.enumerated() {
            let displayName: String
            if #available(macOS 10.15, *) {
                displayName = screen.localizedName
            } else {
                displayName = "screen.display".localized(index + 1)
            }
            let isPaused = wallpaperManager.isScreenPaused(screen)
            let suffix = isPaused ? " - \("menu.resume".localized)" : " - \("menu.pause".localized)"
            let item = NSMenuItem(title: "\(displayName)\(suffix)", action: #selector(togglePauseForScreen(_:)), keyEquivalent: "")
            item.representedObject = screen
            item.target = self
            item.state = isPaused ? .on : .off
            item.isEnabled = wallpaperManager.isActive
            pauseMenu.addItem(item)
        }
    }

    private func updatePauseItem() {
        pauseItem.title = "menu.pause".localized
        pauseItem.isEnabled = wallpaperManager.isActive
    }

    private func updateAutoPauseItem() {
        autoPauseItem.state = SettingsManager.shared.pauseWhenInvisible ? .on : .off
        statusMenuItem.image = nil
        if !wallpaperManager.isActive {
            statusMenuItem.title = "menu.status".localized("ui.notSet".localized)
        } else {
            let stateLabel: String
            switch wallpaperManager.playbackStatus {
            case .stopped:
                stateLabel = "ui.notSet".localized
            case .playing:
                stateLabel = "ui.playing".localized
            case .pausedManual:
                stateLabel = "ui.pausedManual".localized
            case .pausedAuto:
                stateLabel = "ui.pausedAuto".localized
            }
            
            let firstID = NSScreen.screens.map(SettingsManager.screenIdentifier)
                .first { wallpaperManager.currentFile(for: $0) != nil }
            if let id = firstID, let url = wallpaperManager.currentFile(for: id) {
                let config = SettingsManager.shared.screenConfig(for: id)
                let rotating = wallpaperManager.playlist(for: id).count > 1 && config.isRotationEnabled
                let shortName = Self.menuDisplayName(for: url)
                switch wallpaperManager.playbackStatus {
                case .playing:
                    let key = rotating ? "menu.status.rotating" : "menu.status.file"
                    statusMenuItem.title = key.localized(shortName)
                case .pausedManual:
                    statusMenuItem.title = "menu.status.pausedManual".localized(shortName)
                case .pausedAuto:
                    statusMenuItem.title = "menu.status.pausedAuto".localized(shortName)
                case .stopped:
                    statusMenuItem.title = "menu.status".localized("ui.notSet".localized)
                }
                if rotating && config.isShuffleMode {
                    statusMenuItem.image = LucideIcon.shuffle.image(at: 14, accessibilityDescription: "ui.shuffleMode".localized)
                }
            } else {
                statusMenuItem.title = "menu.status".localized(stateLabel)
            }
        }
    }

    private static func menuDisplayName(for url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "…" }
        if trimmed.count <= 8 { return trimmed }
        return String(trimmed.prefix(8)) + "…"
    }

    @objc func showAbout() {
        if aboutWindow == nil {
            aboutWindow = AboutWindowController()
        }
        aboutWindow?.showWindow(nil)
        aboutWindow?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func quitApp() {
        wallpaperManager.stopAll()
        NSApp.terminate(nil)
    }

    @objc func nextWallpaperAllScreens() {
        wallpaperManager.nextWallpaper()
    }

    @objc func nextWallpaperForScreen(_ sender: NSMenuItem) {
        guard let screen = sender.representedObject as? NSScreen else { return }
        wallpaperManager.nextWallpaper(for: screen)
    }

    private func mainWindowController() -> MainWindowController {
        if let mainWindow {
            return mainWindow
        }

        let controller = MainWindowController(wallpaperManager: wallpaperManager)
        mainWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: controller.window,
            queue: .main
        ) { [weak self, weak controller] _ in
            DispatchQueue.main.async {
                guard let self, self.mainWindow === controller else { return }
                if let observer = self.mainWindowCloseObserver {
                    NotificationCenter.default.removeObserver(observer)
                }
                self.mainWindowCloseObserver = nil
                self.mainWindow = nil
                ThumbnailProvider.shared.clearCache()
                malloc_zone_pressure_relief(nil, 0)
            }
        }
        mainWindow = controller
        return controller
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(nextWallpaperAllScreens) {
            return wallpaperManager.hasAnyNextWallpaperTarget
        }
        if menuItem.action == #selector(nextWallpaperForScreen(_:)) {
            if let screen = menuItem.representedObject as? NSScreen {
                return wallpaperManager.canGoNextWallpaper(for: screen)
            }
            return false
        }
        return true
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        rebuildRecentMenu()
        rebuildPauseMenu()
        rebuildNextWallpaperMenu()
        updatePauseItem()
        updateAutoPauseItem()
    }
}
