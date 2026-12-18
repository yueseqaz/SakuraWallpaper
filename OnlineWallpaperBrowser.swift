import AppKit
import AVFoundation
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import WebKit

enum WallpaperTransferState {
    case idle, downloading, saving, failed(String), saved(URL, displayID: String, added: Bool)
}

/// WebKit transfers the response itself, preserving the site's cookies and headers.
@MainActor
final class OnlineWallpaperBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    enum PageState { case loading, ready, failed }

    @Published private(set) var sites: [OnlineWallpaperSite]
    @Published private(set) var selectedSite: OnlineWallpaperSite
    @Published private(set) var pageState = PageState.loading
    @Published private(set) var canGoBack = false
    @Published private(set) var transferState = WallpaperTransferState.idle
    @Published private(set) var isPickingImage = false

    var canPickImage: Bool { pageState == .ready && transfer == nil && pendingImageDownload == nil }

    var isSaving: Bool {
        if case .saving = transferState { return true }
        return false
    }

    private weak var studio: WallpaperStudioModel?
    private let settings: SettingsManager
    private var pages: [String: WKWebView] = [:]
    private var pageStates: [String: PageState] = [:]
    private var historyObservations: [String: NSKeyValueObservation] = [:]
    private var homeFallbackAttempts = Set<String>()
    private var transfer: Transfer?
    private var pickerID: UUID?
    private var pendingImageDownload: (token: UUID, site: OnlineWallpaperSite)?
    private static let pickerWorld = WKContentWorld.world(name: "SakuraWallpaperImagePicker")

    private final class Transfer {
        let download: WKDownload
        let site: OnlineWallpaperSite
        let displayID: String
        let destination: URL
        let imageOnly: Bool
        var staging: URL?
        var filename: String?
        var progress: NSKeyValueObservation?

        init(_ download: WKDownload, site: OnlineWallpaperSite, displayID: String, destination: URL, imageOnly: Bool) {
            self.download = download
            self.site = site
            self.displayID = displayID
            self.destination = destination
            self.imageOnly = imageOnly
        }
    }

    init(studio: WallpaperStudioModel?, settings: SettingsManager = .shared) {
        self.studio = studio
        self.settings = settings
        self.sites = [.hao] + settings.customOnlineWallpaperSites
        self.selectedSite = .hao
        super.init()
    }

    func addSite(_ site: OnlineWallpaperSite) {
        if let existing = sites.first(where: { $0.home == site.home }) {
            select(existing)
            return
        }
        sites.append(site)
        persistSites()
        select(site)
    }

    func removeSite(_ site: OnlineWallpaperSite) {
        guard site != .hao, sites.contains(site) else { return }
        if selectedSite == site { select(.hao) }
        if transfer?.site == site || pendingImageDownload?.site == site { cancelTransfer() }
        historyObservations.removeValue(forKey: site.id)
        pages.removeValue(forKey: site.id)?.stopLoading()
        pageStates.removeValue(forKey: site.id)
        sites.removeAll { $0 == site }
        persistSites()
    }

    private func persistSites() { settings.customOnlineWallpaperSites = sites.filter { $0 != .hao } }

    func select(_ site: OnlineWallpaperSite) {
        guard selectedSite != site else { return }
        cancelImagePicker()
        selectedSite = site
        pageState = pageStates[site.id] ?? .loading
        updateNavigationControls()
    }

    private func updateNavigationControls() {
        let back = pages[selectedSite.id]?.canGoBack ?? false
        if canGoBack != back { canGoBack = back }
    }

    func webView(for site: OnlineWallpaperSite) -> WKWebView {
        if let view = pages[site.id] { return view }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Keep popup links inside the single site tab; createWebViewWith never opens a new window.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        if site == .hao || Self.isHaoHost(site.home.host) {
            configuration.userContentController.addUserScript(Self.haoLayoutScript)
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.setAccessibilityLabel(site.name)
        pages[site.id] = view
        historyObservations[site.id] = view.observe(\.canGoBack) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateNavigationControls() }
        }
        view.load(URLRequest(url: site.home))
        return view
    }

    func goBack() {
        cancelImagePicker()
        pages[selectedSite.id]?.goBack()
    }

    func reload() {
        cancelImagePicker()
        homeFallbackAttempts.remove(selectedSite.id)
        let view = webView(for: selectedSite)
        if view.url != nil { view.reload() }
        else { view.load(URLRequest(url: selectedSite.home)) }
    }

    func toggleImagePicker() {
        if isPickingImage { cancelImagePicker(); return }
        guard canPickImage, let view = pages[selectedSite.id], selectedSite.allowsPage(view.url) else { return }
        let token = UUID()
        let site = selectedSite
        pickerID = token
        isPickingImage = true
        // The isolated world shares the DOM, not script state, with the website.
        view.callAsyncJavaScript(Self.imagePickerScript, arguments: [:], in: nil, in: Self.pickerWorld) { [weak self, weak view] result in
            guard let self, self.pickerID == token else { return }
            self.pickerID = nil
            self.isPickingImage = false
            guard let view, self.selectedSite == site, site.allowsPage(view.url), self.canPickImage else { return }
            guard case let .success(value) = result else {
                self.reportFailure("online.noSavableImage")
                return
            }
            guard let address = value as? String else { return } // Timed out or cancelled.
            guard address.utf8.count <= 8192, let url = URL(string: address),
                  OnlineWallpaperSite.isSecureWebURL(url), site.allowsDownload(url) else {
                self.reportFailure("online.noSavableImage")
                return
            }
            self.startImageDownload(url, in: view, site: site)
        }
    }

    func cancelImagePicker() {
        guard isPickingImage else { return }
        pickerID = nil
        isPickingImage = false
        pages[selectedSite.id]?.evaluateJavaScript("globalThis.sakuraCancelPicker?.()", in: nil, in: Self.pickerWorld, completionHandler: nil)
    }

    private static let imagePickerScript = """
        globalThis.sakuraCancelPicker?.();
        return await new Promise(resolve => {
            function finish(url) {
                clearTimeout(timer);
                window.removeEventListener('click', pick, true);
                globalThis.sakuraCancelPicker = undefined;
                resolve(url);
            }
            function pick(event) {
                if (!event.isTrusted || event.button !== 0) return;
                event.preventDefault();
                event.stopImmediatePropagation();
                const image = event.composedPath().find(node => node instanceof HTMLImageElement);
                finish(image?.complete && image.naturalWidth > 0 ? image.currentSrc : '');
            }
            const timer = setTimeout(() => finish(null), 30000);
            globalThis.sakuraCancelPicker = () => finish(null);
            window.addEventListener('click', pick, true);
        });
        """

    private func startImageDownload(_ url: URL, in view: WKWebView, site: OnlineWallpaperSite) {
        guard let id = studio?.state.selectedID else { reportFailure("error.screenNotFound"); return }
        let destination = settings.onlineWallpaperDirectory
        let token = UUID()
        pendingImageDownload = (token, site)
        transferState = .downloading
        view.startDownload(using: URLRequest(url: url)) { [weak self, weak view] download in
            guard let self, self.pendingImageDownload?.token == token, let view, self.pages[site.id] === view else {
                download.cancel(nil)
                return
            }
            self.pendingImageDownload = nil
            guard self.transfer == nil else { download.cancel(nil); return }
            self.transfer = Transfer(download, site: site, displayID: id, destination: destination, imageOnly: true)
            download.delegate = self
        }
    }

    private static func isHaoHost(_ host: String?) -> Bool {
        host == "haowallpaper.com" || host == "www.haowallpaper.com"
    }

    // CSS stays scoped to the Hao top-level document, including content rendered later by the SPA.
    private static let haoLayoutScript = WKUserScript(source: """
        (() => {
            if (location.hostname !== 'haowallpaper.com' && location.hostname !== 'www.haowallpaper.com') return;
            const install = () => {
                const root = document.documentElement;
                if (!root) return false;
                const style = document.createElement('style');
                // Keep the site's download controls in the detail column; hide only its other sections.
                style.textContent = `
                    .main-top,
                    .site-footer__main--three.site-footer__main,
                    .site-footer__bottom,
                    .col-4-son-1,
                    a.wcp.wcp-c,
                    .wc-body,
                    #wc-duo,
                    .sticky-social-buttons,
                    .col-4-son-2 .favorite-button-container,
                    .col-4-son-2 .wc-entry,
                    .ssc-host.software-card { display: none !important; }
                `;
                root.appendChild(style);
                return true;
            };
            if (install()) return;
            const observer = new MutationObserver(() => { if (install()) observer.disconnect(); });
            observer.observe(document, { childList: true });
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)

    func applySavedWallpaper() -> Bool {
        guard case let .saved(url, displayID, _) = transferState else { return false }
        return studio?.applyOnlineWallpaper(url, to: displayID) == true
    }

    func dismissStatus() {
        guard transfer == nil, pendingImageDownload == nil else { return }
        transferState = .idle
    }

    func close() {
        cancelImagePicker()
        cancelTransfer()
        dismissStatus()
        historyObservations.removeAll()
        pages.values.forEach { $0.stopLoading() }
        pages.removeAll()
        pageStates.removeAll()
        homeFallbackAttempts.removeAll()
        pageState = .loading
        updateNavigationControls()
    }

    func cancelTransfer() {
        if pendingImageDownload != nil {
            pendingImageDownload = nil
            transferState = .idle
        }
        // Once WebKit has finished, let validation and the final move complete.
        guard !isSaving, let transfer else { return }
        self.transfer = nil
        transfer.progress = nil
        let stagingDirectory = transfer.staging?.deletingLastPathComponent()
        transfer.download.cancel { _ in Self.removeStaging(stagingDirectory) }
        transferState = .idle
    }

    private func site(for webView: WKWebView) -> OnlineWallpaperSite? {
        sites.first { pages[$0.id] === webView }
    }

    private func setPageState(_ state: PageState, for view: WKWebView) {
        guard let site = site(for: view) else { return }
        pageStates[site.id] = state
        if site == selectedSite {
            pageState = state
            updateNavigationControls()
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let site = site(for: webView) else { decisionHandler(.cancel); return }
        let url = action.request.url
        if action.shouldPerformDownload {
            let permitted = action.sourceFrame.isMainFrame && site.allowsPage(action.sourceFrame.request.url)
                && site.allowsDownload(url)
            decisionHandler(permitted ? .download : .cancel)
            return
        }
        if action.targetFrame?.isMainFrame == false {
            // Allow HTTPS iframes to render, but never grant them their own download or app-launch access.
            decisionHandler(OnlineWallpaperSite.isSecureWebURL(url) || url?.absoluteString == "about:blank" ? .allow : .cancel)
            return
        }
        // The selected site's main page can point to a separate CDN. The response policy below
        // allows supported media from it, but never displays another site's HTML in this tab.
        let fromSite = action.sourceFrame.isMainFrame && site.allowsPage(action.sourceFrame.request.url)
        guard site.allowsPage(url) || (fromSite && site.allowsDownload(url)) else {
            decisionHandler(.cancel)
            return
        }
        // The UI delegate handles target=_blank in this same tab rather than creating a browser window.
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, action.sourceFrame.isMainFrame, let site = site(for: webView),
           site.allowsPage(action.sourceFrame.request.url), site.allowsPage(action.request.url) {
            webView.load(action.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        completionHandler(nil)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard let site = site(for: webView) else { decisionHandler(.cancel); return }
        let value = response.response
        let status = (value as? HTTPURLResponse)?.statusCode ?? 200
        let attachment = (value as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?
            .split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces).lowercased() == "attachment"
        let ext = OnlineWallpaperFile.extensionFor(name: value.suggestedFilename ?? "", mimeType: value.mimeType)
        if response.isForMainFrame, site.allowsDownload(value.url), (200..<300).contains(status),
           ext != nil, attachment || !response.canShowMIMEType || OnlineWallpaperFile.extensionForMIME(value.mimeType) != nil {
            decisionHandler(.download)
        } else if response.isForMainFrame, attachment || !response.canShowMIMEType {
            reportFailure("online.unsupportedFile")
            decisionHandler(.cancel)
            setPageState(.ready, for: webView)
        } else if !response.isForMainFrame || site.allowsPage(value.url) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
            setPageState(.ready, for: webView)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if pages[selectedSite.id] === webView { cancelImagePicker() }
        setPageState(.loading, for: webView)
    }
    // The page is already usable while slow third-party resources are still loading.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { setPageState(.ready, for: webView) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { setPageState(.ready, for: webView) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { navigationFailed(webView, error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(webView, error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { setPageState(.failed, for: webView) }

    private func navigationFailed(_ webView: WKWebView, _ error: Error) {
        let error = error as NSError
        let cancelled = (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && error.code == 102) // A navigation handed to a download.
        guard !cancelled else { return }
        if retryingAlternateHome(for: webView) { return }
        setPageState(.failed, for: webView)
    }

    /// A number of small sites publish only one of the apex/www hosts. Browsers commonly
    /// recover from that mismatch through their own navigation history; do the same once,
    /// without accepting HTTP or leaving the site's HTTPS host scope.
    private func retryingAlternateHome(for webView: WKWebView) -> Bool {
        guard let site = site(for: webView), !homeFallbackAttempts.contains(site.id),
              let host = site.home.host?.lowercased() else { return false }
        let alternateHost: String
        if host.hasPrefix("www.") {
            alternateHost = String(host.dropFirst(4))
        } else {
            alternateHost = "www." + host
        }
        guard var components = URLComponents(url: site.home, resolvingAgainstBaseURL: false) else { return false }
        components.host = alternateHost
        guard let alternate = components.url, alternate != site.home else { return false }
        homeFallbackAttempts.insert(site.id)
        setPageState(.loading, for: webView)
        webView.load(URLRequest(url: alternate))
        return true
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        begin(download, in: webView)
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        begin(download, in: webView)
    }

    private func begin(_ download: WKDownload, in webView: WKWebView) {
        setPageState(.ready, for: webView)
        guard transfer == nil, pendingImageDownload == nil else { download.cancel(nil); return }
        guard let site = site(for: webView), let id = studio?.state.selectedID else {
            download.cancel(nil)
            reportFailure("error.screenNotFound")
            return
        }
        transfer = Transfer(download, site: site, displayID: id, destination: settings.onlineWallpaperDirectory, imageOnly: false)
        transferState = .downloading
        download.delegate = self
    }

    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, decisionHandler: @escaping (WKDownload.RedirectPolicy) -> Void) {
        let permitted = transfer?.download === download && transfer?.site.allowsDownload(request.url) == true
        decisionHandler(permitted ? .allow : .cancel)
        if !permitted, transfer?.download === download { finishFailure("online.downloadFailed") }
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        guard let transfer, transfer.download === download else { completionHandler(nil); return }
        guard transfer.site.allowsDownload(response.url),
              (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 200),
              let filename = OnlineWallpaperFile.filename(suggestedFilename, mimeType: response.mimeType),
              !transfer.imageOnly || MediaType.detect(URL(fileURLWithPath: filename)) != .video else {
            finishFailure("online.unsupportedFile")
            completionHandler(nil)
            return
        }
        guard response.expectedContentLength <= OnlineWallpaperFile.sizeLimit else {
            finishFailure("online.fileTooLarge")
            completionHandler(nil)
            return
        }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SakuraWallpaper-download-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let staging = dir.appendingPathComponent(filename)
            transfer.filename = filename
            transfer.staging = staging
            transfer.progress = download.progress.observe(\.completedUnitCount, options: [.new]) { [weak self] progress, _ in
                guard progress.completedUnitCount > OnlineWallpaperFile.sizeLimit else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.transfer?.staging == staging else { return }
                    self.cancelTransfer()
                    self.reportFailure("online.fileTooLarge")
                }
            }
            completionHandler(staging)
        } catch {
            finishFailure("online.cannotSave")
            completionHandler(nil)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let transfer, transfer.download === download, let staging = transfer.staging,
              let filename = transfer.filename else { return }
        transfer.progress = nil
        transferState = .saving
        let destination = transfer.destination
        Task { [weak self, weak transfer] in
            let result = await Task.detached(priority: .utility) {
                await OnlineWallpaperFile.save(staging, named: filename, in: destination)
            }.value
            Self.removeStaging(staging.deletingLastPathComponent())
            guard let self, let transfer, self.transfer === transfer else { return }
            self.transfer = nil
            switch result {
            case let .success(url):
                let added = self.studio?.addOnlineWallpaper(url, to: transfer.displayID) == true
                self.transferState = .saved(url, displayID: transfer.displayID, added: added)
            case let .failure(error): self.reportFailure(error.key)
            }
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard transfer?.download === download else { return }
        finishFailure("online.downloadFailed")
    }

    private func reportFailure(_ key: String) {
        guard transfer == nil else { return }
        transferState = .failed(key)
    }

    private func finishFailure(_ key: String) {
        Self.removeStaging(transfer?.staging?.deletingLastPathComponent())
        transfer = nil
        reportFailure(key)
    }

    private static func removeStaging(_ directory: URL?) {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }
}

/// The container swaps retained WebKit views without losing either site's navigation history.
struct OnlineWallpaperWebSurface: NSViewRepresentable {
    let browser: OnlineWallpaperBrowser
    let site: OnlineWallpaperSite

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        let webView = browser.webView(for: site)
        guard webView.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }
}

enum OnlineWallpaperFile {
    static let sizeLimit = FeaturedWallpaperCatalog.maxWallpaperBytes
    private static let allowedMIME = [
        "image/jpeg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp",
        "image/heic": "heic", "image/heif": "heif", "image/bmp": "bmp", "image/tiff": "tiff",
        "video/mp4": "mp4", "video/quicktime": "mov", "video/x-m4v": "m4v",
    ]

    enum Failure: Error {
        case unsupported, oversized, cannotSave
        var key: String {
            switch self {
            case .unsupported: return "online.unsupportedFile"
            case .oversized: return "online.fileTooLarge"
            case .cannotSave: return "online.cannotSave"
            }
        }
    }

    static func extensionForMIME(_ mimeType: String?) -> String? { mimeType.flatMap { allowedMIME[$0.lowercased()] } }

    static func extensionFor(name: String, mimeType: String?) -> String? {
        if let ext = extensionForMIME(mimeType) { return ext }
        // Some CDNs send generic binary content. Never accept an HTML/error response by filename alone.
        let generic = mimeType == nil || ["application/octet-stream", "binary/octet-stream", "application/force-download"].contains(mimeType?.lowercased() ?? "")
        let ext = (name as NSString).pathExtension.lowercased()
        guard generic, !ext.isEmpty, MediaType.detect(URL(fileURLWithPath: "wallpaper.\(ext)")) != .unsupported else { return nil }
        return ext
    }

    static func filename(_ suggested: String, mimeType: String?) -> String? {
        guard let ext = extensionFor(name: suggested, mimeType: mimeType) else { return nil }
        let leaf = suggested.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let stem = (leaf as NSString).deletingPathExtension.unicodeScalars.filter {
            $0 != ":" && $0.properties.generalCategory != .format && !CharacterSet.controlCharacters.contains($0)
        }
        let clean = String(String.UnicodeScalarView(stem.prefix(48))).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return "\(clean.isEmpty ? "Wallpaper" : clean).\(ext)"
    }

    static func save(_ staging: URL, named filename: String, in folder: URL,
                     integrity: (bytes: Int64, sha256: String)? = nil) async -> Result<URL, Failure> {
        let files = FileManager.default
        do {
            let values = try staging.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let bytes = values.fileSize, bytes > 0 else { return .failure(.unsupported) }
            guard bytes <= sizeLimit else { return .failure(.oversized) }
            if let integrity {
                guard Int64(bytes) == integrity.bytes else { return .failure(.unsupported) }
                let file = try FileHandle(forReadingFrom: staging)
                defer { try? file.close() }
                var hash = SHA256()
                while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
                    try Task.checkCancellation()
                    hash.update(data: data)
                }
                guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == integrity.sha256 else {
                    return .failure(.unsupported)
                }
            }
            switch MediaType.detect(staging) {
            case .image, .gif:
                guard let source = CGImageSourceCreateWithURL(staging as CFURL, nil), CGImageSourceGetCount(source) > 0,
                      let identifier = CGImageSourceGetType(source), let actualType = UTType(identifier as String),
                      let expectedType = UTType(filenameExtension: staging.pathExtension),
                      actualType == expectedType || (actualType.conforms(to: .heif) && expectedType.conforms(to: .heif)),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Double,
                      let height = properties[kCGImagePropertyPixelHeight] as? Double,
                      width > 0, height > 0, width * height <= 100_000_000,
                      CGImageSourceGetStatus(source) == .statusComplete else { return .failure(.unsupported) }
            case .video:
                let asset = AVURLAsset(url: staging)
                guard (try? await asset.load(.isPlayable)) == true,
                      let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty else { return .failure(.unsupported) }
            case .unsupported: return .failure(.unsupported)
            }
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let stem = (filename as NSString).deletingPathExtension
            let ext = (filename as NSString).pathExtension
            for n in 1...1000 {
                let name = n == 1 ? filename : "\(stem) (\(n)).\(ext)"
                let target = folder.appendingPathComponent(name)
                if files.fileExists(atPath: target.path) { continue }
                do {
                    try files.moveItem(at: staging, to: target)
                    return .success(target)
                } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                    continue
                }
            }
            return .failure(.cannotSave)
        } catch { return .failure(.cannotSave) }
    }
}
