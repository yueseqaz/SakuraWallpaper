import Cocoa
import AVFoundation
import IOKit.ps

public class WallpaperManager {
    enum PlaybackStatus {
        case stopped
        case playing
        case pausedManual
        case pausedAuto
    }

    private var players: [String: ScreenPlayer] = [:]
    public var currentFiles: [String: URL] = [:]
    public var isActive: Bool { !players.isEmpty }
    public var isPaused: Bool = false
    private var keepVisibleTimer: Timer?
    private var batteryCheckTimer: Timer?
    private let keepVisibleInterval: TimeInterval = 0.75
    private let lowBatteryPauseThreshold = 20
    private var pausedScreens: Set<String> = []

    private var playlistsByScreen: [String: [URL]] = [:]
    private var playlistIndexesByScreen: [String: Int] = [:]
    private var independentTimersByScreen: [String: Timer] = [:]
    private var syncGroupTimer: Timer?
    private let fileManager = FileManager.default
    private let lockScreenCaptureQueue = DispatchQueue(label: "com.sakura.wallpaper.lockscreen", qos: .userInitiated)
    private var transientDesktopSnapshotsByScreen: [String: URL] = [:]
    private var screensChangedWorkItem: DispatchWorkItem?
    private var accessedSecurityScopedURLs: [URL: URL] = [:]
    private let playbackStateQueue = DispatchQueue(label: "com.sakura.wallpaper.playback-state", qos: .userInitiated)
    private var playbackStateCheckInFlight = false
    private var playbackStateCheckPending = false
    private var wallpaperWindowsNeedReordering = true
    private var activeSpaceReorderWorkItem: DispatchWorkItem?
    private var suppressWallpaperReorderingUntil: CFAbsoluteTime = 0
    private var systemIsSleeping = false

    static let didRotateNotification = Notification.Name("WallpaperManagerDidRotate")
    static let playbackStateDidChangeNotification = Notification.Name("WallpaperManagerPlaybackStateDidChange")
    static let screenListDidChangeNotification = Notification.Name("WallpaperManagerScreenListDidChange")

    var playbackStatus: PlaybackStatus {
        if !isActive {
            return .stopped
        }
        if isPaused {
            return .pausedManual
        }
        if SettingsManager.shared.pauseWhenInvisible && isPausedInternally {
            return .pausedAuto
        }
        return .playing
    }

    public init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChangedDebounced),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appBecameActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeSpaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(checkPlaybackState),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSleep),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWake),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleScreenLocked(_:)),
            name: Notification.Name("com.apple.screenIsLocked"),
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleScreenLocked(_:)),
            name: Notification.Name("com.apple.screensaver.didstart"),
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleScreenUnlocked(_:)),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleScreenUnlocked(_:)),
            name: Notification.Name("com.apple.screensaver.didstop"),
            object: nil
        )
        // Purge orphaned lock-screen snapshots left behind by a previous
        // process that exited before the unlock notification could fire.
        purgeStaleSnapshotCache()
        startBatteryCheckTimer()
    }

    deinit {
        activeSpaceReorderWorkItem?.cancel()
        stopKeepVisibleTimer()
        stopBatteryCheckTimer()
        stopSyncGroupTimer()
        for (_, timer) in independentTimersByScreen { timer.invalidate() }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }


    @objc private func handleSleep() {
        systemIsSleeping = true
        if !isPausedInternally {
            isPausedInternally = true
            pauseAll()
            NotificationCenter.default.post(name: WallpaperManager.playbackStateDidChangeNotification, object: nil)
        }
    }

    @objc public func checkPlaybackState() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.checkPlaybackState()
            }
            return
        }

        guard !systemIsSleeping else { return }

        guard SettingsManager.shared.pauseWhenInvisible, !players.isEmpty else {
            applyAutoPauseState(shouldPause: false)
            return
        }

        guard !playbackStateCheckInFlight else {
            playbackStateCheckPending = true
            return
        }

        playbackStateCheckInFlight = true
        let screenFrames = quartzScreenFrames()
        let currentPID = ProcessInfo.processInfo.processIdentifier

        // WindowServer queries can stall while a Space animation is in progress.
        playbackStateQueue.async { [weak self] in
            guard let self else { return }
            let battery = self.currentBatterySnapshot()
            let desktopCovered = Self.isDesktopCovered(
                screenFrames: screenFrames,
                currentPID: currentPID
            )
            let shouldPause = WallpaperBehavior.shouldAutoPausePlayback(
                pauseWhenInvisibleEnabled: true,
                batteryLevel: battery?.level,
                isCharging: battery?.isCharging ?? false,
                isDesktopCovered: desktopCovered,
                lowBatteryThreshold: self.lowBatteryPauseThreshold
            )

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.playbackStateCheckInFlight = false

                if !self.systemIsSleeping,
                   !self.players.isEmpty,
                   SettingsManager.shared.pauseWhenInvisible {
                    self.applyAutoPauseState(shouldPause: shouldPause)
                } else if !self.systemIsSleeping {
                    self.applyAutoPauseState(shouldPause: false)
                }

                if self.playbackStateCheckPending {
                    self.playbackStateCheckPending = false
                    self.checkPlaybackState()
                }
            }
        }
    }

    @objc private func activeSpaceChanged() {
        wallpaperWindowsNeedReordering = true
        suppressWallpaperReorderingUntil = CFAbsoluteTimeGetCurrent() + 0.4

        if !isPaused && !isPausedInternally {
            players.forEach { id, player in
                guard !pausedScreens.contains(id) else { return }
                player.beginSpaceTransition()
            }
        }

        activeSpaceReorderWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.isPaused, !self.isPausedInternally else { return }
            self.players.forEach { id, player in
                guard !self.pausedScreens.contains(id) else { return }
                player.endSpaceTransition()
            }
            self.showAll()
        }
        activeSpaceReorderWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: workItem)
        checkPlaybackState()
    }

    @objc private func handleWake() {
        systemIsSleeping = false
        wallpaperWindowsNeedReordering = true
        checkPlaybackState()
    }

    private func applyAutoPauseState(shouldPause: Bool) {
        guard shouldPause else {
            if isPausedInternally {
                isPausedInternally = false
                if !isPaused {
                    resumeAll()
                    showAll()
                }
                NotificationCenter.default.post(name: WallpaperManager.playbackStateDidChangeNotification, object: nil)
            }
            return
        }

        if !isPausedInternally {
            isPausedInternally = true
            pauseAll()
            NotificationCenter.default.post(name: WallpaperManager.playbackStateDidChangeNotification, object: nil)
        }
    }

    public private(set) var isPausedInternally: Bool = false

    func startRotationTimer() {
        stopSyncGroupTimer()
        for screen in NSScreen.screens {
            let id = SettingsManager.screenIdentifier(screen)
            if SettingsManager.shared.screenConfig(for: id).isSynced {
                stopIndependentTimer(forScreenID: id)
            } else {
                startIndependentTimer(forScreenID: id)
            }
        }
        startSyncGroupTimerIfNeeded()
    }

    @objc public func nextWallpaper() {
        advanceSyncGroup(automatic: false)
        for id in playlistsByScreen.keys where !SettingsManager.shared.screenConfig(for: id).isSynced {
            advancePlaylist(for: id, automatic: false)
        }
    }

    public func nextWallpaper(for screen: NSScreen) {
        advancePlaylist(for: SettingsManager.screenIdentifier(screen), automatic: false)
    }

    func canGoNextWallpaper(for screen: NSScreen) -> Bool {
        playlist(for: SettingsManager.screenIdentifier(screen)).count > 1
    }

    var hasAnyNextWallpaperTarget: Bool {
        playlistsByScreen.values.contains { $0.count > 1 }
    }

    // MARK: - Screen-parameterized query methods (Task 6.2)

    func playlist(for screenID: String) -> [URL] {
        return playlistsByScreen[screenID] ?? []
    }

    func currentPlaylistIndex(for screenID: String) -> Int {
        return playlistIndexesByScreen[screenID] ?? 0
    }

    func currentFile(for screenID: String) -> URL? {
        return currentFiles[screenID]
    }

    func videoPlayer(for screen: NSScreen, mediaURL: URL) -> AVPlayer? {
        let id = SettingsManager.screenIdentifier(screen)
        guard let player = players[id],
              player.mediaURL.standardizedFileURL == mediaURL.standardizedFileURL else {
            return nil
        }
        return player.videoPlayer
    }

    func selectPlaylistItem(at index: Int, for screen: NSScreen) {
        let id = SettingsManager.screenIdentifier(screen)
        let files = playlist(for: id)
        guard files.indices.contains(index) else { return }
        let hadSelection = currentFiles[id] != nil
        selectFile(files[index], for: screen)
        if !hadSelection { startRotationTimer() }
        notifyPlaylistChanged()
    }

    private func selectFile(_ file: URL, for screen: NSScreen) {
        for target in listTargets(for: screen) {
            let id = SettingsManager.screenIdentifier(target)
            guard let index = playlist(for: id).firstIndex(of: file) else { continue }
            var config = SettingsManager.shared.screenConfig(for: id)
            config.wallpaperPath = file.path
            SettingsManager.shared.setScreenConfig(config, for: id)
            showPlaylistItem(file, index: index, on: target)
        }
    }

    private func linkedScreens(excluding id: String? = nil) -> [NSScreen] {
        NSScreen.screens.filter { screen in
            let candidate = SettingsManager.screenIdentifier(screen)
            return candidate != id && SettingsManager.shared.screenConfig(for: candidate).isSynced
        }
    }

    private func listTargets(for screen: NSScreen) -> [NSScreen] {
        let id = SettingsManager.screenIdentifier(screen)
        return SettingsManager.shared.screenConfig(for: id).isSynced ? [screen] + linkedScreens(excluding: id) : [screen]
    }

    func propagateSettingsToSyncGroup(fromScreenID id: String) {
        let settings = SettingsManager.shared
        let source = settings.screenConfig(for: id)
        guard source.isSynced else { return }
        for screen in linkedScreens(excluding: id) {
            let targetID = SettingsManager.screenIdentifier(screen)
            var target = settings.screenConfig(for: targetID)
            target.rotationIntervalMinutes = source.rotationIntervalMinutes
            target.isShuffleMode = source.isShuffleMode
            target.isRotationEnabled = source.isRotationEnabled
            settings.setScreenConfig(target, for: targetID)
        }
    }

    /// Add supported files in selection order; never replace the current wallpaper on append.
    func addWallpapers(_ urls: [URL], to screen: NSScreen, selectAdded: Bool = false, activateIfEmpty: Bool = true) throws {
        let added = try makeListEntries(urls)
        let id = SettingsManager.screenIdentifier(screen)
        let config = SettingsManager.shared.screenConfig(for: id)
        let existing = config.wallpaperList ?? playlist(for: id).map { WallpaperListEntry(path: $0.path) }
        var paths = Set(existing.map(\.path))
        let merged = existing + added.filter { paths.insert($0.path).inserted }
        let current = selectAdded ? added.first?.path : currentFiles[id]?.path ?? config.wallpaperPath
        updateWallpaperList(merged, preferredPath: current, on: screen, legacyBookmark: config.securityScopedBookmark,
                            activateIfUnselected: activateIfEmpty)
        for item in added.reversed() { SettingsManager.shared.addToHistory(item.path) }
    }

    func removeWallpaper(_ url: URL, from screen: NSScreen) {
        let id = SettingsManager.screenIdentifier(screen)
        let config = SettingsManager.shared.screenConfig(for: id)
        guard let entries = config.wallpaperList, entries.contains(where: { $0.path == url.path }) else { return }
        let remainingFiles = playlist(for: id).filter { $0 != url }
        let preferred = currentFiles[id] == url
            ? remainingFiles.indices.contains(currentPlaylistIndex(for: id))
                ? remainingFiles[currentPlaylistIndex(for: id)].path : remainingFiles.last?.path
            : currentFiles[id]?.path
        updateWallpaperList(entries.filter { $0.path != url.path }, preferredPath: preferred,
                            on: screen, legacyBookmark: config.securityScopedBookmark, activateIfUnselected: false)
    }

    private func makeListEntries(_ urls: [URL]) throws -> [WallpaperListEntry] {
        var paths = Set<String>()
        var entries: [WallpaperListEntry] = []
        var failure = WallpaperError.unsupportedFormat
        for original in urls where original.isFileURL && MediaType.detect(original) != .unsupported {
            retainSecurityScope(for: original)
            let url = original.standardizedFileURL
            var directory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &directory) else { failure = .fileNotFound; continue }
            guard !directory.boolValue else { continue }
            guard fileManager.isReadableFile(atPath: url.path) else { failure = .permissionDenied; continue }
            guard paths.insert(url.path).inserted else { continue }
            let bookmark = try? original.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            entries.append(WallpaperListEntry(path: url.path, bookmark: bookmark))
        }
        guard !entries.isEmpty else { throw failure }
        return entries
    }

    private func updateWallpaperList(_ entries: [WallpaperListEntry], preferredPath: String?, on screen: NSScreen,
                                     legacyBookmark: Data? = nil, activateIfUnselected: Bool = true) {
        let settings = SettingsManager.shared
        for target in listTargets(for: screen) {
            var config = settings.screenConfig(for: SettingsManager.screenIdentifier(target))
            config.wallpaperList = entries
            config.securityScopedBookmark = entries.isEmpty ? nil : legacyBookmark
            installList(config, preferredPath: preferredPath, on: target, activateIfUnselected: activateIfUnselected)
        }
        startRotationTimer()
        if isActive && !isPaused { startKeepVisibleTimer() }
        notifyPlaylistChanged()
    }

    private func installList(_ saved: Screen_Config, preferredPath: String?, on screen: NSScreen,
                             activateIfUnselected: Bool = false) {
        let id = SettingsManager.screenIdentifier(screen)
        var config = saved
        config.folderPath = nil
        config.isFolderMode = false
        var preferred = preferredPath
        if let bookmark = config.securityScopedBookmark { _ = resolveBookmark(bookmark) }
        var paths = Set<String>()
        let entries = (config.wallpaperList ?? []).compactMap { entry -> WallpaperListEntry? in
            var entry = entry
            if let bookmark = entry.bookmark, let (url, refreshed) = resolveBookmark(bookmark) {
                if preferred == entry.path { preferred = url.path }
                entry.path = url.path
                entry.bookmark = refreshed
            }
            return paths.insert(entry.path).inserted ? entry : nil
        }
        // Keep unavailable entries saved so a temporarily disconnected volume does not erase the list.
        config.wallpaperList = entries
        let urls = entries.map { URL(fileURLWithPath: $0.path) }.filter(isAvailableFile)
        let index = urls.firstIndex { $0.path == preferred }
            ?? (activateIfUnselected ? urls.indices.first : nil)
        config.wallpaperPath = index.map { urls[$0].path } ?? (entries.isEmpty ? nil : preferred)
        if index == nil {
            if players[id] != nil { stopWallpaper(for: screen) }
            playlistIndexesByScreen.removeValue(forKey: id)
            currentFiles.removeValue(forKey: id)
        }
        SettingsManager.shared.setScreenConfig(config, for: id)
        playlistsByScreen[id] = urls.isEmpty ? nil : urls
        if let index { showPlaylistItem(urls[index], index: index, on: screen) }
    }

    private func isAvailableFile(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return MediaType.detect(url) != .unsupported
            && fileManager.fileExists(atPath: url.path, isDirectory: &directory)
            && !directory.boolValue && fileManager.isReadableFile(atPath: url.path)
    }

    private func showPlaylistItem(_ url: URL, index: Int, on screen: NSScreen) {
        let id = SettingsManager.screenIdentifier(screen)
        playlistIndexesByScreen[id] = index
        let changed = currentFiles[id] != url || players[id] == nil
        currentFiles[id] = url
        guard changed else { return }
        createOrUpdatePlayer(for: screen, url: url)
        syncCurrentWallpaperToSystemDesktop(for: screen)
        if isPaused || isPausedInternally || pausedScreens.contains(id) {
            players[id]?.pausePlayback()
            players[id]?.window?.orderOut(nil)
        }
    }

    private func notifyPlaylistChanged() {
        NotificationCenter.default.post(name: Self.didRotateNotification, object: nil)
    }

    @objc private func handleScreenLocked(_ notification: Notification) {
        syncCurrentWallpaperToSystemDesktop()
    }

    /// When the screen unlocks (or the screensaver stops), drop the transient
    /// lock-screen snapshot and restore the user's original desktop picture.
    /// The next lock event will capture a fresh frame, so there is no reason
    /// to keep the file on disk while the session is interactive.
    @objc private func handleScreenUnlocked(_ notification: Notification) {
        clearAllTransientDesktopSnapshots()
        for screen in NSScreen.screens {
            let id = SettingsManager.screenIdentifier(screen)
            _ = restoreOriginalDesktop(for: screen, screenID: id)
        }
    }

    private func syncCurrentWallpaperToSystemDesktop() {
        guard SettingsManager.shared.syncDesktopWallpaper else { return }
        for screen in NSScreen.screens {
            syncCurrentWallpaperToSystemDesktop(for: screen)
        }
    }

    private func syncCurrentWallpaperToSystemDesktop(for screen: NSScreen) {
        guard SettingsManager.shared.syncDesktopWallpaper else { return }
        let id = SettingsManager.screenIdentifier(screen)
        if let player = players[id] {
            syncCurrentPlayerToSystemDesktop(player, for: screen, screenID: id)
            return
        }

        guard let mediaURL = currentFiles[id] else { return }
        applySystemDesktopWallpaper(for: screen, screenID: id, mediaURL: mediaURL, playbackTime: nil)
    }

    private func syncCurrentPlayerToSystemDesktop(_ player: ScreenPlayer, for screen: NSScreen, screenID: String) {
        let mediaURL = player.mediaURL
        let playbackTime = player.currentPlaybackTime()
        applySystemDesktopWallpaper(for: screen, screenID: screenID, mediaURL: mediaURL, playbackTime: playbackTime)
    }

    private func applySystemDesktopWallpaper(for screen: NSScreen, screenID: String, mediaURL: URL, playbackTime: CMTime?) {
        let fitMode = SettingsManager.shared.screenConfig(for: screenID).wallpaperFit
        switch MediaType.detect(mediaURL) {
        case .image, .gif:
            clearTransientDesktopSnapshot(for: screenID)
            if fitMode == .fit, let compositedURL = self.compositedImageSnapshot(from: mediaURL, for: screen, screenID: screenID) {
                replaceTransientDesktopSnapshot(for: screenID, with: compositedURL)
                applyDesktopImage(at: compositedURL, for: screen, screenID: screenID)
            } else {
                applyDesktopImage(at: mediaURL, for: screen, screenID: screenID)
            }
        case .video:
            let outputURL = makeTransientSnapshotURL(for: screenID)

            lockScreenCaptureQueue.async { [weak self] in
                guard let self else { return }
                let liveScreen = NSScreen.screens.first(where: { SettingsManager.screenIdentifier($0) == screenID }) ?? screen
                let targetSize = CGSize(
                    width: max(liveScreen.frame.width * liveScreen.backingScaleFactor, 1920),
                    height: max(liveScreen.frame.height * liveScreen.backingScaleFactor, 1080)
                )
                guard let snapshotURL = self.createDesktopSnapshot(from: mediaURL, at: playbackTime, outputURL: outputURL, maxSize: targetSize, fitMode: fitMode) else {
                    return
                }

                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard SettingsManager.shared.syncDesktopWallpaper,
                          self.currentMediaURL(forScreenID: screenID) == mediaURL else {
                        try? self.fileManager.removeItem(at: snapshotURL)
                        return
                    }
                    self.replaceTransientDesktopSnapshot(for: screenID, with: snapshotURL)
                    let applyScreen = NSScreen.screens.first(where: { SettingsManager.screenIdentifier($0) == screenID }) ?? screen
                    self.applyDesktopImage(at: snapshotURL, for: applyScreen, screenID: screenID)
                }
            }
        case .unsupported:
            break
        }
    }

    private func applyDesktopImage(at imageURL: URL, for screen: NSScreen, screenID: String) {
        do {
            captureOriginalDesktopIfNeeded(for: screen, screenID: screenID)
            let options = desktopOptions(for: screen, screenID: screenID)
            try NSWorkspace.shared.setDesktopImageURL(imageURL, for: screen, options: options)
        } catch {
            print("Failed to set system desktop image for \(screenID): \(error)")
        }
    }

    private func createDesktopSnapshot(from mediaURL: URL, at playbackTime: CMTime?, outputURL: URL, maxSize: CGSize, fitMode: WallpaperFitMode) -> URL? {
        let asset = AVURLAsset(url: mediaURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let targetTime = normalizedSnapshotTime(playbackTime)
        guard let frameCGImage = copyImage(using: generator, at: targetTime) ?? copyImage(using: generator, at: .zero) else {
            print("Failed to create current-frame snapshot from \(mediaURL.lastPathComponent)")
            return nil
        }

        let frameSize = NSSize(width: frameCGImage.width, height: frameCGImage.height)
        let canvasSize = maxSize

        // Only composite when fit mode produces letterboxing
        guard fitMode == .fit else {
            // For fill/stretch modes there are no letterbox gaps;
            // the raw frame is sufficient.
            return writeDesktopSnapshot(frameCGImage, to: outputURL)
        }

        // Composite the video frame onto a black canvas matching the screen
        // dimensions.  This bakes the background into the image so the lock
        // screen shows black instead of the system blue tint.
        guard let compositedCGImage = compositeImage(
            frameCGImage, size: frameSize,
            ontoCanvas: canvasSize,
            fitMode: fitMode
        ) else {
            return writeDesktopSnapshot(frameCGImage, to: outputURL)
        }

        return writeDesktopSnapshot(compositedCGImage, to: outputURL)
    }

    /// Generates a screen-sized composited snapshot for images and GIFs when
    /// the user has selected Fit mode — prevents the lock screen from showing
    /// blue bars in the letterbox areas.
    private func compositedImageSnapshot(from mediaURL: URL, for screen: NSScreen, screenID: String) -> URL? {
        guard let image = NSImage(contentsOf: mediaURL) else { return nil }
        let imageReps = image.representations
        let pixelSize: NSSize
        if let rep = imageReps.first {
            pixelSize = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        } else {
            pixelSize = image.size
        }
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }

        let canvasSize = CGSize(
            width: max(screen.frame.width * screen.backingScaleFactor, 1920),
            height: max(screen.frame.height * screen.backingScaleFactor, 1080)
        )

        let canvasImage = NSImage(size: NSSize(width: canvasSize.width, height: canvasSize.height))
        canvasImage.lockFocus()
        NSColor.black.setFill()
        NSRect(origin: .zero, size: canvasImage.size).fill()

        let drawRect = fitDrawRect(imageSize: pixelSize, canvasSize: canvasSize, fitMode: .fit)
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        canvasImage.unlockFocus()

        guard let cgImage = canvasImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let outputURL = makeTransientSnapshotURL(for: screenID)
        return writeDesktopSnapshot(cgImage, to: outputURL)
    }

    /// Draws a CGImage onto a black canvas sized to `canvasSize` and returns the
    /// composited result.
    private func compositeImage(_ cgImage: CGImage, size imageSize: NSSize, ontoCanvas canvasSize: CGSize, fitMode: WallpaperFitMode) -> CGImage? {
        let nsImage = NSImage(size: NSSize(width: canvasSize.width, height: canvasSize.height))
        nsImage.lockFocus()
        NSColor.black.setFill()
        NSRect(origin: .zero, size: nsImage.size).fill()

        let drawRect = fitDrawRect(imageSize: imageSize, canvasSize: canvasSize, fitMode: fitMode)
        NSImage(cgImage: cgImage, size: imageSize).draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        nsImage.unlockFocus()

        return nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// Returns the draw rect that positions an image of `imageSize` onto a
    /// canvas of `canvasSize` according to the given fit mode.
    private func fitDrawRect(imageSize: NSSize, canvasSize: CGSize, fitMode: WallpaperFitMode) -> NSRect {
        let cw = canvasSize.width
        let ch = canvasSize.height
        let iw = imageSize.width
        let ih = imageSize.height
        guard iw > 0, ih > 0 else { return NSRect(origin: .zero, size: canvasSize) }

        switch fitMode {
        case .fill:
            let scale = max(cw / iw, ch / ih)
            let w = iw * scale
            let h = ih * scale
            return NSRect(x: (cw - w) / 2, y: (ch - h) / 2, width: w, height: h)
        case .fit:
            let scale = min(cw / iw, ch / ih)
            let w = iw * scale
            let h = ih * scale
            return NSRect(x: (cw - w) / 2, y: (ch - h) / 2, width: w, height: h)
        case .stretch:
            return NSRect(x: 0, y: 0, width: cw, height: ch)
        }
    }

    private func normalizedSnapshotTime(_ playbackTime: CMTime?) -> CMTime {
        guard let playbackTime else {
            return .zero
        }
        let seconds = playbackTime.seconds
        guard playbackTime.isValid, seconds.isFinite, seconds >= 0 else {
            return .zero
        }
        return playbackTime
    }

    private func makeTransientSnapshotURL(for screenID: String) -> URL {
        let directory = fileManager.temporaryDirectory.appendingPathComponent("SakuraWallpaper", isDirectory: true)
        return directory.appendingPathComponent("lockscreen-current-\(screenID)-\(UUID().uuidString).jpg")
    }

    /// Removes orphaned lock-screen snapshots left in the temp cache by a
    /// previous process.  The in-memory `transientDesktopSnapshotsByScreen`
    /// map is lost when the app terminates, so any files still on disk at
    /// launch would otherwise accumulate indefinitely.  Safe to call before
    /// any snapshot is registered; `writeDesktopSnapshot` recreates the
    /// directory on demand.
    private func purgeStaleSnapshotCache() {
        let dir = fileManager.temporaryDirectory.appendingPathComponent("SakuraWallpaper", isDirectory: true)
        guard
            let staleFiles = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
            !staleFiles.isEmpty
        else { return }
        for url in staleFiles where url.lastPathComponent.hasPrefix("lockscreen-current-") {
            try? fileManager.removeItem(at: url)
        }
    }

    private func replaceTransientDesktopSnapshot(for screenID: String, with newURL: URL) {
        let previousURL = transientDesktopSnapshotsByScreen.updateValue(newURL, forKey: screenID)
        if let previousURL, previousURL != newURL {
            try? fileManager.removeItem(at: previousURL)
        }
    }

    private func clearTransientDesktopSnapshot(for screenID: String) {
        guard let previousURL = transientDesktopSnapshotsByScreen.removeValue(forKey: screenID) else { return }
        try? fileManager.removeItem(at: previousURL)
    }

    private func clearAllTransientDesktopSnapshots() {
        let snapshotURLs = Array(transientDesktopSnapshotsByScreen.values)
        transientDesktopSnapshotsByScreen.removeAll()
        snapshotURLs.forEach { try? fileManager.removeItem(at: $0) }
    }

    private func copyImage(using generator: AVAssetImageGenerator, at time: CMTime) -> CGImage? {
        try? generator.copyCGImage(at: time, actualTime: nil)
    }

    private func writeDesktopSnapshot(_ image: CGImage, to outputURL: URL) -> URL? {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else {
            return nil
        }

        do {
            try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: outputURL, options: .atomic)
            return outputURL
        } catch {
            print("Failed to write current-frame snapshot: \(error)")
            return nil
        }
    }

    @objc private func screensChangedDebounced() {
        screensChangedWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.screensChanged() }
        screensChangedWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    @objc private func screensChanged() {
        let currentScreenIds = Set(NSScreen.screens.map { SettingsManager.screenIdentifier($0) })
        let existingIds = Set(players.keys)
        let removedIds = existingIds.subtracting(currentScreenIds)

        // Step 1 & 2: Tear down removed screens
        for removedId in removedIds {
            players[removedId]?.cleanup()
            players.removeValue(forKey: removedId)
            currentFiles.removeValue(forKey: removedId)
            playlistsByScreen.removeValue(forKey: removedId)
            playlistIndexesByScreen.removeValue(forKey: removedId)
            stopIndependentTimer(forScreenID: removedId)
            pausedScreens.remove(removedId)
            clearTransientDesktopSnapshot(for: removedId)
            // If this was the last synced screen, stop sync group timer
            let remainingSynced = NSScreen.screens
                .map { SettingsManager.screenIdentifier($0) }
                .filter { SettingsManager.shared.screenConfig(for: $0).isSynced }
            if remainingSynced.isEmpty {
                stopSyncGroupTimer()
            }
        }

        for screen in NSScreen.screens {
            let id = SettingsManager.screenIdentifier(screen)
            guard players[id] == nil else { continue }
            let config = hasScreenRegistryEntry(for: id)
                ? SettingsManager.shared.screenConfig(for: id)
                : provisionNewScreen(id: id, screen: screen)
            restoreConfig(config, on: screen)
        }
        startRotationTimer()
        if isActive && !isPaused { startKeepVisibleTimer() }
        NotificationCenter.default.post(name: Self.screenListDidChangeNotification, object: nil)

        if isPaused {
            pauseAll()
        } else {
            showAll()
        }

        // Step 5: Resize existing players whose frame changed
        for screen in NSScreen.screens {
            let id = SettingsManager.screenIdentifier(screen)
            guard let player = players[id] else { continue }
            if player.window?.frame != screen.frame {
                player.resize(to: screen)
            }
        }
    }

    private func hasScreenRegistryEntry(for screenID: String) -> Bool {
        // A screen has a registry entry if its config differs from the default
        // OR if the registry key exists with an entry for this screen.
        // We check by reading the raw registry data.
        guard let data = UserDefaults.standard.data(forKey: "sakurawallpaper_screen_registry"),
              let registry = try? JSONDecoder().decode(Screen_Registry.self, from: data) else {
            return false
        }
        return registry[screenID] != nil
    }

    private func provisionNewScreen(id: String, screen: NSScreen) -> Screen_Config {
        let policy = SettingsManager.shared.newScreenPolicy
        var config: Screen_Config

        switch policy {
        case .inheritSyncGroup:
            let syncedIDs = NSScreen.screens
                .map { SettingsManager.screenIdentifier($0) }
                .filter { $0 != id && SettingsManager.shared.screenConfig(for: $0).isSynced }
            if let sourceID = syncedIDs.first {
                config = SettingsManager.shared.screenConfig(for: sourceID)
                config.isSynced = true
            } else {
                config = Screen_Config.default
                config.isSynced = false
            }

        case .blank:
            config = Screen_Config.default
            config.isSynced = false
        }

        SettingsManager.shared.setScreenConfig(config, for: id)
        return config
    }

    @objc private func appBecameActive() {
        wallpaperWindowsNeedReordering = true
        if !isPaused && !isPausedInternally {
            resumeAll()
            showAll()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            if self?.isPaused == false && self?.isPausedInternally == false {
                self?.resumeAll()
                self?.showAll()
            }
        }
        checkPlaybackState()
    }

    func pause() {
        guard isActive else { return }
        isPaused = true
        pauseAll()
        stopKeepVisibleTimer()
        players.values.forEach { $0.window?.orderOut(nil) }
        NotificationCenter.default.post(name: WallpaperManager.playbackStateDidChangeNotification, object: nil)
    }

    func resume() {
        guard isActive else { return }
        isPaused = false
        if !isPausedInternally {
            resumeAll()
            showAll()
        }
        startKeepVisibleTimer()
        NotificationCenter.default.post(name: WallpaperManager.playbackStateDidChangeNotification, object: nil)
    }

    func pauseScreen(_ screen: NSScreen) {
        let id = SettingsManager.screenIdentifier(screen)
        pausedScreens.insert(id)
        players[id]?.pausePlayback()
        players[id]?.window?.orderOut(nil)
    }

    func resumeScreen(_ screen: NSScreen) {
        let id = SettingsManager.screenIdentifier(screen)
        pausedScreens.remove(id)
        players[id]?.resumePlayback()
        players[id]?.window?.orderBack(nil)
        players[id]?.window?.orderFrontRegardless()
    }

    func isScreenPaused(_ screen: NSScreen) -> Bool {
        let id = SettingsManager.screenIdentifier(screen)
        return pausedScreens.contains(id)
    }

    // MARK: - Sync group management (Task 6.3)

    func setSynced(_ synced: Bool, for screen: NSScreen) {
        let settings = SettingsManager.shared
        let id = SettingsManager.screenIdentifier(screen)
        var config = settings.screenConfig(for: id)
        config.isSynced = synced
        let reference = linkedScreens(excluding: id).first {
            settings.screenConfig(for: SettingsManager.screenIdentifier($0)).hasSavedWallpaper
        }
        if synced, let reference {
            let source = settings.screenConfig(for: SettingsManager.screenIdentifier(reference))
            config.wallpaperList = source.wallpaperList
            config.wallpaperPath = source.wallpaperPath
            config.folderPath = source.folderPath
            config.securityScopedBookmark = source.securityScopedBookmark
            config.includeSubfolders = source.includeSubfolders
            config.rotationIntervalMinutes = source.rotationIntervalMinutes
            config.isShuffleMode = source.isShuffleMode
            config.isRotationEnabled = source.isRotationEnabled
            restoreConfig(config, on: screen)
        } else {
            settings.setScreenConfig(config, for: id)
            if synced, let entries = config.wallpaperList {
                updateWallpaperList(entries, preferredPath: config.wallpaperPath, on: screen,
                                    legacyBookmark: config.securityScopedBookmark, activateIfUnselected: false)
            }
        }
        startRotationTimer()
        if isActive && !isPaused { startKeepVisibleTimer() }
        notifyPlaylistChanged()
    }

    private func linkedRotationReference(automatic: Bool = true) -> String? {
        linkedScreens().map(SettingsManager.screenIdentifier).first {
            playlist(for: $0).count > 1 && (!automatic || currentFiles[$0] != nil)
        }
    }

    private func startSyncGroupTimerIfNeeded() {
        guard syncGroupTimer == nil, let id = linkedRotationReference() else { return }
        let config = SettingsManager.shared.screenConfig(for: id)
        guard config.isRotationEnabled else { return }
        let interval = TimeInterval(max(1, config.rotationIntervalMinutes)) * 60
        syncGroupTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.advanceSyncGroup(automatic: true)
        }
    }

    private func stopSyncGroupTimer() {
        syncGroupTimer?.invalidate()
        syncGroupTimer = nil
    }

    private func advanceSyncGroup(automatic: Bool) {
        guard let id = linkedRotationReference(automatic: automatic) else { return }
        advancePlaylist(for: id, automatic: automatic)
    }

    private func startIndependentTimer(forScreenID id: String) {
        stopIndependentTimer(forScreenID: id)
        guard playlist(for: id).count > 1, currentFiles[id] != nil else { return }
        let config = SettingsManager.shared.screenConfig(for: id)
        guard config.isRotationEnabled else { return }
        let interval = TimeInterval(max(1, config.rotationIntervalMinutes)) * 60
        independentTimersByScreen[id] = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.advancePlaylist(for: id, automatic: true)
        }
    }

    private func stopIndependentTimer(forScreenID id: String) {
        independentTimersByScreen[id]?.invalidate()
        independentTimersByScreen.removeValue(forKey: id)
    }

    public func setWallpaper(url: URL) {
        guard let entries = try? makeListEntries([url]) else { return }
        for screen in NSScreen.screens {
            var config = SettingsManager.shared.screenConfig(for: SettingsManager.screenIdentifier(screen))
            config.wallpaperList = entries
            config.securityScopedBookmark = nil
            installList(config, preferredPath: entries.first?.path, on: screen)
        }
        SettingsManager.shared.addToHistory(url.path)
        startRotationTimer()
        if isActive && !isPaused { startKeepVisibleTimer() }
        notifyPlaylistChanged()
    }

    public func setWallpaper(url: URL, for screen: NSScreen) {
        guard let entries = try? makeListEntries([url]) else { return }
        updateWallpaperList(entries, preferredPath: entries.first?.path, on: screen)
        SettingsManager.shared.addToHistory(url.path)
    }

    func wallpaperPath(for screen: NSScreen) -> String? {
        let id = SettingsManager.screenIdentifier(screen)
        return currentFiles[id]?.path
    }

    func refreshWallpaperFit(for screen: NSScreen) {
        let id = SettingsManager.screenIdentifier(screen)
        guard let url = currentFiles[id] ?? urlForScreen(screen) else { return }
        createOrUpdatePlayer(for: screen, url: url)
        syncCurrentWallpaperToSystemDesktop(for: screen)
    }

    func setSyncDesktopWallpaperEnabled(_ enabled: Bool) {
        let wasEnabled = SettingsManager.shared.syncDesktopWallpaper
        SettingsManager.shared.syncDesktopWallpaper = enabled

        for screen in NSScreen.screens {
            let id = SettingsManager.screenIdentifier(screen)
            let hasOriginalDesktopRecord = SettingsManager.shared.originalDesktopRecord(for: id) != nil
            let action = WallpaperBehavior.desktopSyncAction(
                wasEnabled: wasEnabled,
                isEnabled: enabled,
                hasOriginalDesktopRecord: hasOriginalDesktopRecord
            )

            switch action {
            case .none:
                break
            case .syncCurrentWallpaper:
                syncCurrentWallpaperToSystemDesktop(for: screen)
            case .restoreOriginalDesktop:
                clearTransientDesktopSnapshot(for: id)
                _ = restoreOriginalDesktop(for: screen, screenID: id)
            }
        }
    }

    public func stopAll() {
        isPaused = false
        isPausedInternally = false
        stopKeepVisibleTimer()
        stopSyncGroupTimer()
        for (_, timer) in independentTimersByScreen { timer.invalidate() }
        independentTimersByScreen.removeAll()
        players.values.forEach { $0.cleanup() }
        players.removeAll()
        currentFiles.removeAll()
        pausedScreens.removeAll()
        playlistsByScreen.removeAll()
        playlistIndexesByScreen.removeAll()
        clearAllTransientDesktopSnapshots()
        for screen in NSScreen.screens {
            let id = SettingsManager.screenIdentifier(screen)
            _ = restoreOriginalDesktop(for: screen, screenID: id)
        }
    }

    public func stopWallpaper(for screen: NSScreen) {
        let id = SettingsManager.screenIdentifier(screen)
        players[id]?.cleanup()
        players.removeValue(forKey: id)
        currentFiles.removeValue(forKey: id)
        pausedScreens.remove(id)
        playlistsByScreen.removeValue(forKey: id)
        playlistIndexesByScreen.removeValue(forKey: id)
        stopIndependentTimer(forScreenID: id)
        clearTransientDesktopSnapshot(for: id)
        SettingsManager.shared.setScreenConfig(Screen_Config.default, for: id)
        _ = restoreOriginalDesktop(for: screen, screenID: id)
        if players.isEmpty { stopKeepVisibleTimer() }
    }

    @discardableResult
    private func restoreOriginalDesktop(for screen: NSScreen, screenID: String) -> Bool {
        guard let record = SettingsManager.shared.originalDesktopRecord(for: screenID),
              FileManager.default.fileExists(atPath: record.imagePath) else { return false }
        do {
            try NSWorkspace.shared.setDesktopImageURL(record.imageURL, for: screen, options: record.desktopImageOptions)
            SettingsManager.shared.removeOriginalDesktopRecord(for: screenID)
            return true
        } catch {
            print("Failed to restore original desktop for \(screenID): \(error)")
            return false
        }
    }

    private func advancePlaylist(for id: String, automatic: Bool) {
        let files = playlist(for: id)
        let config = SettingsManager.shared.screenConfig(for: id)
        guard files.count > 1, !automatic || (config.isRotationEnabled && currentFiles[id] != nil),
              let screen = screen(forScreenID: id) else { return }
        let index = currentFiles[id] == nil ? 0 : PlaylistBuilder.nextIndex(
            currentIndex: currentPlaylistIndex(for: id), itemCount: files.count, shuffle: config.isShuffleMode)
        selectPlaylistItem(at: index, for: screen)
    }

    private func screen(forScreenID id: String) -> NSScreen? {
        NSScreen.screens.first(where: { SettingsManager.screenIdentifier($0) == id })
    }

    private func currentMediaURL(forScreenID id: String) -> URL? {
        players[id]?.mediaURL ?? currentFiles[id]
    }

    private func urlForScreen(_ screen: NSScreen) -> URL? {
        let id = SettingsManager.screenIdentifier(screen)
        if let currentURL = currentFiles[id], FileManager.default.fileExists(atPath: currentURL.path) {
            return currentURL
        }
        let config = SettingsManager.shared.screenConfig(for: id)
        if let path = config.wallpaperPath {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private func createOrUpdatePlayer(for screen: NSScreen, url: URL) {
        let id = SettingsManager.screenIdentifier(screen)
        let fitMode = SettingsManager.shared.screenConfig(for: id).wallpaperFit
        if let player = players[id] {
            // Resize the window and layers if the screen geometry has changed
            // (e.g. monitor reattached at a different resolution — Bug 1 fix).
            if player.window?.frame != screen.frame {
                player.resize(to: screen)
            }
            player.updateFitMode(fitMode)
            player.updateMedia(url: url)
        } else {
            let player = ScreenPlayer(fileURL: url, screen: screen, fitMode: fitMode)
            players[id] = player
        }
    }

    private func showAll() {
        guard CFAbsoluteTimeGetCurrent() >= suppressWallpaperReorderingUntil else { return }

        let needsReordering = wallpaperWindowsNeedReordering
        players.forEach { id, player in
            guard !pausedScreens.contains(id) else { return }
            guard needsReordering || player.window?.isVisible == false else { return }
            player.window?.orderBack(nil)
        }
        wallpaperWindowsNeedReordering = false
    }

    private func startKeepVisibleTimer() {
        keepVisibleTimer?.invalidate()
        keepVisibleTimer = Timer.scheduledTimer(withTimeInterval: keepVisibleInterval, repeats: true) { [weak self] _ in
            self?.checkPlaybackState()
            guard let self, !self.isPaused, !self.isPausedInternally else { return }
            self.showAll()
        }
    }

    private func stopKeepVisibleTimer() {
        keepVisibleTimer?.invalidate()
        keepVisibleTimer = nil
    }

    private func startBatteryCheckTimer() {
        guard batteryCheckTimer == nil else { return }
        batteryCheckTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.checkPlaybackState()
        }
    }

    private func stopBatteryCheckTimer() {
        batteryCheckTimer?.invalidate()
        batteryCheckTimer = nil
    }

    private func currentBatterySnapshot() -> (level: Int, isCharging: Bool)? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              let source = list.first,
              let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any]
        else {
            return nil
        }

        guard let currentCapacity = info[kIOPSCurrentCapacityKey as String] as? Int,
              let maxCapacity = info[kIOPSMaxCapacityKey as String] as? Int,
              maxCapacity > 0
        else {
            return nil
        }

        let percentage = Int((Double(currentCapacity) / Double(maxCapacity) * 100).rounded())
        let isCharging = (info[kIOPSIsChargingKey as String] as? Bool) == true
            || (info[kIOPSPowerSourceStateKey as String] as? String) == (kIOPSACPowerValue as String)
        return (level: percentage, isCharging: isCharging)
    }

    private func resumeAll() {
        players.forEach { id, player in
            guard !pausedScreens.contains(id) else { return }
            player.resumePlayback()
        }
    }

    private func pauseAll() {
        players.values.forEach { $0.pausePlayback() }
    }

    // MARK: - Restore all screens (Task 6.7)

    public func restoreAllScreens() {
        for screen in NSScreen.screens {
            restoreConfig(SettingsManager.shared.screenConfig(for: SettingsManager.screenIdentifier(screen)), on: screen)
        }
        startRotationTimer()
        if isActive && !isPaused { startKeepVisibleTimer() }
        notifyPlaylistChanged()
    }

    private func restoreConfig(_ saved: Screen_Config, on screen: NSScreen) {
        if saved.wallpaperList != nil {
            installList(saved, preferredPath: saved.wallpaperPath, on: screen,
                        activateIfUnselected: saved.wallpaperPath != nil)
            return
        }
        var migrated = saved
        let legacy = saved.securityScopedBookmark.flatMap(resolveBookmark)
        if let folderPath = saved.folderPath {
            let bookmarkedDirectory = legacy.map(\.0).flatMap { $0.hasDirectoryPath ? $0 : nil }
            let url = bookmarkedDirectory ?? URL(fileURLWithPath: folderPath, isDirectory: true)
            guard let files = try? PlaylistBuilder.collectMediaFiles(in: url, includeSubfolders: saved.includeSubfolders),
                  !files.isEmpty else {
                // Preserve the previous configuration if its volume is temporarily unavailable.
                SettingsManager.shared.setScreenConfig(saved, for: SettingsManager.screenIdentifier(screen))
                return
            }
            migrated.wallpaperList = files.map { WallpaperListEntry(path: $0.standardizedFileURL.path) }
            migrated.securityScopedBookmark = legacy?.1 ?? saved.securityScopedBookmark
        } else if let path = saved.wallpaperPath {
            let stored = URL(fileURLWithPath: path).standardizedFileURL
            let entry: WallpaperListEntry
            if let (url, bookmark) = legacy, !url.hasDirectoryPath, isAvailableFile(url),
               url == stored || !isAvailableFile(stored) {
                entry = WallpaperListEntry(path: url.path, bookmark: bookmark)
                migrated.securityScopedBookmark = nil
            } else {
                entry = WallpaperListEntry(path: stored.path)
            }
            migrated.wallpaperList = [entry]
            migrated.wallpaperPath = entry.path
        } else {
            // Linking or provisioning can change preferences even when the screen has no wallpaper.
            let id = SettingsManager.screenIdentifier(screen)
            if saved != SettingsManager.shared.screenConfig(for: id) { SettingsManager.shared.setScreenConfig(saved, for: id) }
            return
        }
        installList(migrated, preferredPath: migrated.wallpaperPath, on: screen, activateIfUnselected: true)
    }

    private func retainSecurityScope(for url: URL) {
        let key = url.standardizedFileURL
        guard accessedSecurityScopedURLs[key] == nil, url.startAccessingSecurityScopedResource() else { return }
        accessedSecurityScopedURLs[key] = url
    }

    private func resolveBookmark(_ bookmark: Data) -> (URL, Data)? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        retainSecurityScope(for: url)
        if stale, let refreshed = try? url.bookmarkData(options: .withSecurityScope,
                                                        includingResourceValuesForKeys: nil, relativeTo: nil) {
            return (url.standardizedFileURL, refreshed)
        }
        return (url.standardizedFileURL, bookmark)
    }

    func stopAllSecurityScopedAccess() {
        for url in accessedSecurityScopedURLs.values {
            url.stopAccessingSecurityScopedResource()
        }
        accessedSecurityScopedURLs.removeAll()
    }

    private func captureOriginalDesktopIfNeeded(for screen: NSScreen, screenID: String) {
        guard SettingsManager.shared.originalDesktopRecord(for: screenID) == nil,
              let currentURL = NSWorkspace.shared.desktopImageURL(for: screen),
              !isTransientSnapshotURL(currentURL) else { return }

        let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        SettingsManager.shared.setOriginalDesktopRecord(
            OriginalDesktopRecord(imageURL: currentURL, desktopOptions: options),
            for: screenID
        )
    }

    private func desktopOptions(for screen: NSScreen, screenID: String) -> [NSWorkspace.DesktopImageOptionKey: Any] {
        let currentOptions = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        return currentOptions.merging(fitDesktopOptions(for: SettingsManager.shared.screenConfig(for: screenID).wallpaperFit)) { _, new in
            new
        }
    }

    private func fitDesktopOptions(for fitMode: WallpaperFitMode) -> [NSWorkspace.DesktopImageOptionKey: Any] {
        switch fitMode {
        case .fill:
            return [
                .imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
                .allowClipping: NSNumber(value: true)
            ]
        case .fit:
            return [
                .imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
                .allowClipping: NSNumber(value: false)
            ]
        case .stretch:
            return [
                .imageScaling: NSNumber(value: NSImageScaling.scaleAxesIndependently.rawValue),
                .allowClipping: NSNumber(value: false)
            ]
        }
    }

    private func isTransientSnapshotURL(_ url: URL) -> Bool {
        url.path.contains("/SakuraWallpaper/lockscreen-current-")
    }

    private func quartzScreenFrames() -> [CGRect] {
        let screens = NSScreen.screens
        let frames: [CGRect] = screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            return CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        }
        return frames.count == screens.count ? frames : []
    }

    private static func isDesktopCovered(screenFrames: [CGRect], currentPID: pid_t) -> Bool {
        guard !screenFrames.isEmpty,
              let windowList = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
              ) as? [[String: Any]] else { return false }

        let coveringWindowFrames = windowList.compactMap { window -> CGRect? in
            guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0 else { return nil }

            let alpha = window[kCGWindowAlpha as String] as? Double ?? 1
            guard alpha > 0.01 else { return nil }

            if let ownerPID = window[kCGWindowOwnerPID as String] as? pid_t, ownerPID == currentPID {
                return nil
            }

            let ownerName = window[kCGWindowOwnerName as String] as? String ?? ""
            if ownerName == "Dock" || ownerName == "Window Server" {
                return nil
            }

            guard let boundsDictionary = window[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                  bounds.width > 32,
                  bounds.height > 32 else { return nil }

            return bounds
        }

        // Playback is global, so keep it running while any configured desktop remains visible.
        return screenFrames.allSatisfy { screenFrame in
            coveringWindowFrames.contains { windowFrame in
                WallpaperBehavior.isScreenCovered(screenFrame, by: windowFrame)
            }
        }
    }
}
