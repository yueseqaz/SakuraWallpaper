import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Thin window host; the studio only reads and changes wallpaper state through WallpaperManager.
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let studio: WallpaperStudioModel

    init(wallpaperManager: WallpaperManager) {
        studio = WallpaperStudioModel(manager: wallpaperManager)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.title = "app.name".localized
        window.center()
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 620, height: 430)
        // Use a new frame name so old narrow panel dimensions are not restored.
        window.setFrameAutosaveName("SakuraWallpaperStudio")
        window.delegate = self
        studio.window = window
        window.contentView = NSHostingView(rootView: WallpaperStudioView(model: studio))
        studio.applyAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        studio.setPreviewVisible(true)
    }

    func updateUI() { studio.refresh() }
    func windowDidMiniaturize(_ notification: Notification) { studio.setPreviewVisible(false) }
    func windowDidDeminiaturize(_ notification: Notification) { studio.setPreviewVisible(true) }
    func windowWillClose(_ notification: Notification) {
        studio.setPreviewVisible(false)
        studio.closeFeaturedBrowser()
    }

    // The empty workspace replaces the first-launch questionnaire.
    func runOnboardingIfNeeded() {
        let settings = SettingsManager.shared
        guard !settings.onboardingCompleted else { return }
        settings.onboardingCompleted = true
        let hasWallpaper = NSScreen.screens.contains { screen in
            let config = settings.screenConfig(for: SettingsManager.screenIdentifier(screen))
            return config.hasSavedWallpaper
        }
        if !hasWallpaper && settings.wallpaperHistory.isEmpty {
            showWindow(nil)
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

final class WallpaperStudioModel: NSObject, ObservableObject {
    struct Display: Identifiable, Equatable {
        let id: String
        let name: String
        let resolution: String
        let builtIn: Bool
        let linked: Bool
    }

    struct Snapshot: Equatable {
        var displays: [Display] = []
        var selectedID: String?
        var config = Screen_Config.default
        var file: URL?
        var playlist: [URL] = []
        var index = 0
        var manuallyPaused = false
        var automaticallyPaused = false
    }

    struct Preferences: Equatable {
        var launchAtLogin: Bool
        var pauseWhenInvisible: Bool
        var syncDesktop: Bool
        var newScreenPolicy: New_Screen_Policy
        var appearance: AppearanceMode
        var language: String
        var featuredWallpaperDirectory: URL
        var featuredCacheLimitMB: Int
        var githubOwner: String
        var githubRepo: String
        var githubBranch: String

        init(_ settings: SettingsManager) {
            launchAtLogin = settings.launchAtLogin
            pauseWhenInvisible = settings.pauseWhenInvisible
            syncDesktop = settings.syncDesktopWallpaper
            newScreenPolicy = settings.newScreenPolicy
            appearance = settings.appearanceMode
            language = settings.language
            featuredWallpaperDirectory = settings.featuredWallpaperDirectory
            featuredCacheLimitMB = settings.featuredCacheLimitMB
            githubOwner = settings.githubOwner
            githubRepo = settings.githubRepo
            githubBranch = settings.githubBranch
        }
    }

    enum Media {
        case none, loading, unavailable
        case image(NSImage, animated: Bool)
        case video(AVPlayer)
    }

    @Published private(set) var state = Snapshot()
    @Published private(set) var preferences: Preferences
    @Published private(set) var media = Media.none
    enum Workspace { case display, featured, uploader, preferences, about }
    @Published var workspace = Workspace.display {
        didSet { updatePreview() }
    }

    weak var window: NSWindow?
    private let manager: WallpaperManager
    private let settings = SettingsManager.shared
    private var selectedID: String?
    private var previewVisible = false
    private var previewID: String?
    private var previewURL: URL?
    private var previewToken = UUID()
    private var ownedPlayer: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var featured: FeaturedWallpaperBrowser?
    private var uploader: WallpaperUploaderModel?

    @MainActor func featuredBrowser() -> FeaturedWallpaperBrowser {
        if let featured { return featured }
        let featured = FeaturedWallpaperBrowser(studio: self)
        self.featured = featured
        return featured
    }

    @MainActor func closeFeaturedBrowser() {
        if workspace == .featured { workspace = .display }
        featured?.close()
    }

    @MainActor func uploaderModel() -> WallpaperUploaderModel {
        if let uploader { return uploader }
        let uploader = WallpaperUploaderModel(studio: self)
        self.uploader = uploader
        return uploader
    }

    @MainActor func didPublishFeaturedWallpapers() {
        featuredBrowser().repositoryChanged()
    }

    init(manager: WallpaperManager) {
        self.manager = manager
        preferences = Preferences(SettingsManager.shared)
        super.init()
        for name in [WallpaperManager.didRotateNotification, WallpaperManager.playbackStateDidChangeNotification,
                     WallpaperManager.screenListDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(managerChanged), name: name, object: nil)
        }
        refresh()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        ownedPlayer?.pause()
    }

    @objc private func managerChanged() {
        // A group update can notify once per screen. Read the finished state on the next turn.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    private var selectedScreen: NSScreen? {
        NSScreen.screens.first { SettingsManager.screenIdentifier($0) == selectedID }
    }

    func refresh() {
        let displays = NSScreen.screens.map { screen in
            let id = SettingsManager.screenIdentifier(screen)
            let pixels = screen.convertRectToBacking(screen.frame).size
            return Display(id: id, name: screen.localizedName, resolution: "\(Int(pixels.width)) × \(Int(pixels.height))",
                           builtIn: screen.isBuiltIn, linked: settings.screenConfig(for: id).isSynced)
        }.sorted {
            if $0.builtIn != $1.builtIn { return $0.builtIn }
            if $0.name == $1.name { return $0.id < $1.id }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        if !displays.contains(where: { $0.id == selectedID }) { selectedID = displays.first?.id }
        var next = Snapshot(displays: displays, selectedID: selectedID)
        if let selectedID, let screen = selectedScreen {
            next.config = settings.screenConfig(for: selectedID)
            if let file = manager.currentFile(for: selectedID), FileManager.default.fileExists(atPath: file.path) {
                next.file = file
            }
            next.playlist = manager.playlist(for: selectedID)
            next.index = manager.currentPlaylistIndex(for: selectedID)
            next.manuallyPaused = manager.isPaused || manager.isScreenPaused(screen)
            next.automaticallyPaused = settings.pauseWhenInvisible && manager.isPausedInternally
        }
        if state != next { state = next }
        let currentPrefs = Preferences(settings)
        if preferences != currentPrefs { preferences = currentPrefs }
        updatePreview()
    }

    func selectDisplay(_ id: String) {
        selectedID = id
        // A display click also returns to the display workspace from Featured or Preferences.
        refresh()
        if workspace != .display { workspace = .display }
    }

    func setPreviewVisible(_ visible: Bool) {
        previewVisible = visible
        if visible { refresh() } else { releasePreview() }
    }

    func chooseWallpaper() {
        guard let id = selectedID, let window else { return }
        let panel = NSOpenPanel()
        panel.title = "studio.addWallpapers".localized
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.movie, .gif, .png, .jpeg, .heic, .webP, .bmp, .tiff]
        panel.directoryURL = state.file?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.add(panel.urls, to: id) }
        }
    }

    func acceptsDrop(_ url: URL) -> Bool {
        guard selectedID != nil, url.isFileURL, MediaType.detect(url) != .unsupported else { return false }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
    }

    func drop(_ urls: [URL]) -> Bool {
        guard let id = selectedID, urls.contains(where: acceptsDrop) else { return false }
        return add(urls, to: id)
    }

    @discardableResult
    private func add(_ urls: [URL], to id: String, selectAdded: Bool = false,
                     activateIfEmpty: Bool = true, presentsErrors: Bool = true) -> Bool {
        guard let screen = NSScreen.screens.first(where: { SettingsManager.screenIdentifier($0) == id }) else {
            if presentsErrors { showError(WallpaperError.screenNotFound) }
            return false
        }
        do {
            try manager.addWallpapers(urls, to: screen, selectAdded: selectAdded, activateIfEmpty: activateIfEmpty)
            refresh()
            (NSApp.delegate as? AppDelegate)?.rebuildRecentMenu()
            return true
        } catch {
            if presentsErrors { showError(error) }
            return false
        }
    }

    func addFeaturedWallpaper(_ url: URL, to id: String) -> Bool {
        add([url], to: id, activateIfEmpty: false, presentsErrors: false)
    }

    func applyFeaturedWallpaper(_ url: URL, to id: String) -> Bool {
        guard add([url], to: id, selectAdded: true) else { return false }
        selectDisplay(id)
        return true
    }

    func openFeaturedWallpaperDirectory() {
        let directory = settings.featuredWallpaperDirectory
        do {
            if !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            NSWorkspace.shared.open(directory)
        } catch {
            showError(error)
        }
    }

    @MainActor func setGitHubConfig(owner: String, repo: String, branch: String, token: String) -> String? {
        let trimmedOwner = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRepo = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBranch = rawBranch.isEmpty ? FeaturedWallpaperCatalog.defaultBranch : rawBranch
        guard FeaturedWallpaperCatalog.isValidRepositoryName(trimmedOwner),
              FeaturedWallpaperCatalog.isValidRepositoryName(trimmedRepo),
              FeaturedWallpaperCatalog.isValidBranch(trimmedBranch) else {
            return "prefs.invalidRepo".localized
        }
        let changed = settings.githubOwner != trimmedOwner || settings.githubRepo != trimmedRepo || settings.githubBranch != trimmedBranch
        settings.githubOwner = trimmedOwner
        settings.githubRepo = trimmedRepo
        settings.githubBranch = trimmedBranch
        GitHubTokenStore.save(token)
        if changed { featuredBrowser().repositoryChanged() }
        uploaderModel().reloadConfiguration()
        refresh()
        return nil
    }

    @MainActor func setFeaturedCacheLimit(_ megabytes: Int) {
        settings.featuredCacheLimitMB = max(0, megabytes)
        featuredBrowser().updateCacheLimit()
        refresh()
    }

    func chooseFeaturedWallpaperDirectory() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = "featured.downloadLocation".localized
        panel.prompt = "featured.chooseFolder".localized
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        let current = settings.featuredWallpaperDirectory
        if FileManager.default.fileExists(atPath: current.path) { panel.directoryURL = current }
        panel.beginSheetModal(for: window.attachedSheet ?? window) { [weak self, weak panel] response in
            guard response == .OK, let self, let url = panel?.url else { return }
            self.settings.featuredWallpaperDirectory = url
            self.refresh()
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert(error: error)
        if let window, window.attachedSheet == nil { alert.beginSheetModal(for: window) }
        else { alert.runModal() }
    }

    func removeWallpaper(_ url: URL) {
        guard let screen = selectedScreen else { return }
        manager.removeWallpaper(url, from: screen)
        refresh()
    }

    func selectItem(_ url: URL) {
        guard let index = state.playlist.firstIndex(of: url) else { return }
        selectItem(index)
    }

    private func selectItem(_ index: Int) {
        guard state.playlist.indices.contains(index), state.file != state.playlist[index], let screen = selectedScreen else { return }
        manager.selectPlaylistItem(at: index, for: screen)
        refresh()
    }

    func step(by delta: Int) {
        let count = state.playlist.count
        guard count > 1 else { return }
        let index = delta > 0
            ? PlaylistBuilder.nextIndex(currentIndex: state.index, itemCount: count, shuffle: state.config.isShuffleMode)
            : (state.index + count - 1) % count
        selectItem(index)
    }

    func togglePlayback() {
        guard let screen = selectedScreen else { return }
        if state.playlist.count > 1 {
            setRotation(!state.config.isRotationEnabled)
        } else if manager.isPaused {
            manager.resume()
        } else if manager.isScreenPaused(screen) {
            manager.resumeScreen(screen)
        } else {
            manager.pauseScreen(screen)
        }
        refresh()
    }

    private func changeConfig(_ edit: (inout Screen_Config) -> Void) {
        guard let id = selectedID else { return }
        var config = settings.screenConfig(for: id)
        edit(&config)
        settings.setScreenConfig(config, for: id)
        manager.propagateSettingsToSyncGroup(fromScreenID: id)
    }

    func setRotation(_ enabled: Bool) {
        changeConfig { $0.isRotationEnabled = enabled }
        manager.startRotationTimer()
        refresh()
    }

    func setShuffle(_ enabled: Bool) {
        changeConfig { $0.isShuffleMode = enabled }
        manager.startRotationTimer()
        refresh()
    }

    func setInterval(_ minutes: Int) {
        changeConfig { $0.rotationIntervalMinutes = max(1, min(1440, minutes)) }
        manager.startRotationTimer()
        refresh()
    }

    func setFit(_ fit: WallpaperFitMode) {
        guard let screen = selectedScreen, state.config.wallpaperFit != fit else { return }
        let targets = state.config.isSynced ? NSScreen.screens.filter {
            $0 == screen || settings.screenConfig(for: SettingsManager.screenIdentifier($0)).isSynced
        } : [screen]
        for target in targets {
            let id = SettingsManager.screenIdentifier(target)
            var config = settings.screenConfig(for: id)
            config.wallpaperFit = fit
            settings.setScreenConfig(config, for: id)
            manager.refreshWallpaperFit(for: target)
        }
        refresh()
    }

    func setLinked(_ linked: Bool, id: String) {
        guard let screen = NSScreen.screens.first(where: { SettingsManager.screenIdentifier($0) == id }) else { return }
        manager.setSynced(linked, for: screen)
        refresh()
    }

    func setLaunchAtLogin(_ enabled: Bool) { settings.launchAtLogin = enabled; refresh() }
    func setNewScreenPolicy(_ policy: New_Screen_Policy) { settings.newScreenPolicy = policy; refresh() }
    func setPauseWhenInvisible(_ enabled: Bool) {
        settings.pauseWhenInvisible = enabled
        manager.checkPlaybackState()
        refresh()
    }
    func setDesktopSync(_ enabled: Bool) {
        manager.setSyncDesktopWallpaperEnabled(enabled)
        refresh()
    }
    func setAppearance(_ mode: AppearanceMode) {
        settings.appearanceMode = mode
        applyAppearance()
        refresh()
    }
    func setLanguage(_ language: String) {
        settings.language = language
        refresh()
    }
    @MainActor func checkForUpdates() {
        UpdateChecker.shared.check(from: window)
    }
    func applyAppearance() {
        switch settings.appearanceMode {
        case .system: window?.appearance = nil
        case .light: window?.appearance = NSAppearance(named: .aqua)
        case .dark: window?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func updatePreview() {
        guard previewVisible, workspace == .display, let url = state.file, let id = selectedID else {
            if previewURL != nil { releasePreview() }
            return
        }
        if previewURL == url && previewID == id {
            if let screen = selectedScreen, let shared = manager.videoPlayer(for: screen, mediaURL: url),
               case .video(let current) = media, current !== shared {
                releasePreview()
                previewURL = url; previewID = id
                media = .video(shared)
            }
            updateOwnedPlayback()
            return
        }
        releasePreview()
        previewURL = url
        previewID = id
        let token = previewToken
        switch MediaType.detect(url) {
        case .image:
            media = .loading
            ThumbnailProvider.shared.requestThumbnail(for: url, size: NSSize(width: 1000, height: 560)) { [weak self] image in
                guard let self, self.previewToken == token else { return }
                self.media = image.map { .image($0, animated: false) } ?? .unavailable
            }
        case .gif:
            media = NSImage(contentsOf: url).map { .image($0, animated: true) } ?? .unavailable
        case .video:
            if let screen = selectedScreen, let player = manager.videoPlayer(for: screen, mediaURL: url) {
                media = .video(player)
            } else {
                let player = AVPlayer(url: url)
                player.isMuted = true
                ownedPlayer = player
                media = .video(player)
                endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                                     object: player.currentItem, queue: .main) { [weak self] _ in
                    self?.ownedPlayer?.seek(to: .zero)
                    self?.updateOwnedPlayback()
                }
                // A newly selected single file is attached to the desktop on a delayed callback.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    guard let self, self.previewToken == token else { return }
                    self.refresh()
                }
            }
        case .unsupported: media = .unavailable
        }
        updateOwnedPlayback()
    }

    private func updateOwnedPlayback() {
        if state.manuallyPaused || state.automaticallyPaused { ownedPlayer?.pause() } else { ownedPlayer?.play() }
    }

    private func releasePreview() {
        previewToken = UUID()
        previewID = nil
        previewURL = nil
        ownedPlayer?.pause()
        ownedPlayer = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if case .none = media {} else { media = .none }
    }
}

@MainActor
private final class UpdateChecker {
    static let shared = UpdateChecker()

    private struct Release: Decodable {
        let tagName: String
        let htmlURL: URL

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
        }
    }

    private var task: Task<Void, Never>?
    private let endpoint = URL(string: "https://api.github.com/repos/yueseqaz/SakuraWallpaper/releases/latest")!

    func check(from window: NSWindow?) {
        guard task == nil else { return }
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.3"
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("SakuraWallpaper", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        task = Task { [weak self, weak window] in
            defer { self?.task = nil }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let response = response as? HTTPURLResponse,
                      (200..<300).contains(response.statusCode) else {
                    throw UpdateError.invalidResponse
                }
                let release = try JSONDecoder().decode(Release.self, from: data)
                guard !release.tagName.isEmpty else { throw UpdateError.invalidResponse }
                if Self.isNewer(release.tagName, than: current) {
                    Self.presentAvailable(current: current, latest: release.tagName, url: release.htmlURL, from: window)
                } else {
                    Self.present(title: "update.upToDate", message: "update.upToDate.message".localized(current), from: window)
                }
            } catch is CancellationError {
                // The request was cancelled as the app closed.
            } catch {
                Self.present(title: "update.failed", message: "update.failed.message".localized, from: window)
            }
        }
    }

    private enum UpdateError: Error { case invalidResponse }

    private static func presentAvailable(current: String, latest: String, url: URL, from window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "update.available".localized
        alert.informativeText = "update.available.message".localized(current, latest)
        alert.alertStyle = .informational
        alert.addButton(withTitle: "update.openRelease".localized)
        alert.addButton(withTitle: "alert.cancel".localized)
        let openRelease: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
        }
        if let window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: openRelease)
        } else {
            openRelease(alert.runModal())
        }
    }

    private static func present(title: String, message: String, from window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = title.localized
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "alert.ok".localized)
        if let window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private static func isNewer(_ candidate: String, than current: String) -> Bool {
        func components(_ value: String) -> [Int] {
            value.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                .split(separator: ".")
                .map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let lhs = components(candidate)
        let rhs = components(current)
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        return false
    }
}

private extension NSScreen {
    var isBuiltIn: Bool {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(number.uint32Value) != 0
    }
}
