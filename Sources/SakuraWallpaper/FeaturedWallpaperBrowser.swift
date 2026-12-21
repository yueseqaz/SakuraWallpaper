import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum WallpaperTransferState {
    case idle, downloading, saving, failed(String), saved(URL, displayID: String, added: Bool)
}

@MainActor
final class FeaturedWallpaperBrowser: ObservableObject {
    @Published private(set) var catalog: FeaturedWallpaperCatalog?
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    @Published private(set) var transferState = WallpaperTransferState.idle
    @Published private(set) var downloadingID: String?
    @Published private(set) var cacheBytes: Int64 = 0

    private weak var studio: WallpaperStudioModel?
    private let settings: SettingsManager
    private let appCacheDirectory: URL?
    private let displayCacheDirectory: URL?
    private let originalGate = FeaturedDownloadGate(limit: 3)
    private var reloadTask: Task<Void, Never>?
    private var reloadGeneration = 0
    private var pendingVideoPreviews: [String: Task<(url: URL, temporary: Bool)?, Never>] = [:]
    private var downloadTask: Task<Void, Never>?
    private let imageCache = NSCache<NSURL, NSImage>()

    init(studio: WallpaperStudioModel?, settings: SettingsManager = .shared) {
        self.studio = studio
        self.settings = settings
        let appCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "SakuraWallpaper", isDirectory: true)
        appCacheDirectory = appCache
        displayCacheDirectory = appCache?.appendingPathComponent("FeaturedDisplayCache", isDirectory: true)
        // Remove the old full-original browsing cache from earlier builds.
        if let legacy = appCache?.appendingPathComponent("FeaturedOriginals", isDirectory: true) {
            try? FileManager.default.removeItem(at: legacy)
        }
        imageCache.totalCostLimit = 128 * 1024 * 1024
        enforceCacheLimit()
    }

    var repositoryOwner: String { settings.configuredGitHubOwner }
    var repositoryName: String { settings.configuredGitHubRepo }
    var repositoryBranch: String { settings.configuredGitHubBranch }

    var catalogFeedURL: URL? {
        FeaturedWallpaperCatalog.feedURL(owner: repositoryOwner, repo: repositoryName, branch: repositoryBranch)
    }

    private var catalogCacheURL: URL? {
        guard let directory = appCacheDirectory else { return nil }
        let branch = repositoryBranch.replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent("featured-wallpapers-\(repositoryOwner)-\(repositoryName)-\(branch).json")
    }

    func loadIfNeeded() {
        if catalog == nil { reload() }
    }

    func repositoryChanged() {
        reloadGeneration += 1
        reloadTask?.cancel()
        reloadTask = nil
        isLoading = false
        loadFailed = false
        catalog = nil
        reload()
    }

    func reload() {
        guard reloadTask == nil else { return }
        guard let feed = catalogFeedURL else {
            loadFailed = true
            return
        }
        let owner = repositoryOwner
        let repo = repositoryName
        let cache = catalogCacheURL
        let generation = reloadGeneration
        isLoading = true
        loadFailed = false
        reloadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.reloadGeneration == generation {
                    self.isLoading = false
                    self.reloadTask = nil
                }
            }
            guard self.reloadGeneration == generation else { return }
            if self.catalog == nil, let cache,
               let size = (try? cache.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
               size <= FeaturedWallpaperCatalog.maxCatalogBytes, let data = try? Data(contentsOf: cache) {
                self.catalog = try? FeaturedWallpaperCatalog.decode(data, owner: owner, repo: repo)
            }
            do {
                let (file, _) = try await FeaturedWallpaperRequest.download(feed,
                    maxBytes: Int64(FeaturedWallpaperCatalog.maxCatalogBytes), catalogURL: feed, owner: owner, repo: repo)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                guard self.reloadGeneration == generation else { return }
                let data = try Data(contentsOf: file)
                self.catalog = try FeaturedWallpaperCatalog.decode(data, owner: owner, repo: repo)
                if let cache {
                    try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: cache, options: .atomic)
                }
            } catch {
                if !Task.isCancelled, self.reloadGeneration == generation { self.loadFailed = true }
            }
        }
    }

    /// Browsing uses a locally generated 2048 px display JPEG derived from the verified original.
    /// That keeps browsing sharp while storing a fraction of the original file size; the full
    /// original is only fetched and kept when the user explicitly downloads it.
    func image(for item: FeaturedWallpaperCatalog.Wallpaper) async -> NSImage? {
        let key = item.download as NSURL
        if let cached = imageCache.object(forKey: key) { return cached }

        if let displayFile = cachedDisplayFile(for: item) {
            if let decoded = await Task.detached(priority: .utility, operation: {
                FeaturedWallpaperDecoder.previewImage(from: displayFile, media: .image, maxPixel: 2048)
            }).value {
                let result = NSImage(cgImage: decoded, size: .zero)
                imageCache.setObject(result, forKey: key, cost: decoded.bytesPerRow * decoded.height)
                return result
            }
            try? FileManager.default.removeItem(at: displayFile)
            enforceCacheLimit()
        }

        guard !Task.isCancelled else { return nil }
        await originalGate.acquire()
        guard !Task.isCancelled else { await originalGate.release(); return nil }
        let isPreview = item.preview != nil
        let sourceURL = item.preview ?? item.download
        let maxBytes: Int64 = isPreview ? 8 * 1024 * 1024 : item.bytes
        let owner = repositoryOwner
        let repo = repositoryName
        let downloaded: (file: URL, response: URLResponse)
        do {
            downloaded = try await FeaturedWallpaperRequest.download(sourceURL, maxBytes: maxBytes, owner: owner, repo: repo)
        } catch {
            await originalGate.release()
            return nil
        }
        await originalGate.release()
        defer { try? FileManager.default.removeItem(at: downloaded.file) }
        guard !Task.isCancelled,
              let name = FeaturedWallpaperFile.filename(sourceURL.lastPathComponent, mimeType: downloaded.response.mimeType) else { return nil }
        let media = MediaType.detect(URL(fileURLWithPath: name))
        if isPreview {
            guard media == .image || media == .gif else { return nil }
        } else {
            guard media == .image || media == .gif || media == .video else { return nil }
        }

        let limit = cacheLimitBytes
        let destination = displayCacheURL(for: item)
        let directory = displayCacheDirectory
        let prepared: (CGImage?, Bool) = await Task.detached(priority: .utility, operation: {
            if isPreview {
                guard let decoded = FeaturedWallpaperDecoder.previewImage(from: downloaded.file, media: media, maxPixel: 2048) else {
                    return (nil, false)
                }
                var wrote = false
                if limit > 0, let destination, let directory {
                    let files = FileManager.default
                    do {
                        try files.createDirectory(at: directory, withIntermediateDirectories: true)
                        let temp = directory.appendingPathComponent(".\(UUID().uuidString).\(destination.pathExtension)")
                        defer { try? files.removeItem(at: temp) }
                        try files.copyItem(at: downloaded.file, to: temp)
                        if files.fileExists(atPath: destination.path) { try? files.removeItem(at: destination) }
                        try files.moveItem(at: temp, to: destination)
                        try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
                        wrote = true
                    } catch { wrote = false }
                }
                return (decoded, wrote)
            }
            guard FeaturedWallpaperFile.integrityMatches(downloaded.file, bytes: item.bytes, sha256: item.sha256),
                  let decoded = FeaturedWallpaperDecoder.previewImage(from: downloaded.file, media: media, maxPixel: 2048) else {
                return (nil, false)
            }
            var wrote = false
            if limit > 0, let destination, let directory {
                let files = FileManager.default
                do {
                    try files.createDirectory(at: directory, withIntermediateDirectories: true)
                    let temp = directory.appendingPathComponent(".\(UUID().uuidString).jpg")
                    defer { try? files.removeItem(at: temp) }
                    if FeaturedWallpaperDecoder.writeJPEG(decoded, to: temp) {
                        if files.fileExists(atPath: destination.path) { try? files.removeItem(at: destination) }
                        try files.moveItem(at: temp, to: destination)
                        try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
                        wrote = true
                    }
                } catch { wrote = false }
            }
            return (decoded, wrote)
        }).value
        if prepared.1 { enforceCacheLimit() }
        guard let decoded = prepared.0 else { return nil }
        let result = NSImage(cgImage: decoded, size: .zero)
        imageCache.setObject(result, forKey: key, cost: decoded.bytesPerRow * decoded.height)
        return result
    }

    func download(_ item: FeaturedWallpaperCatalog.Wallpaper) {
        guard downloadTask == nil else { return }
        guard let display = studio?.state.selectedID else {
            transferState = .failed("error.screenNotFound")
            return
        }
        let destination = settings.featuredWallpaperDirectory
        let owner = repositoryOwner
        let repo = repositoryName
        downloadingID = item.id
        transferState = .downloading
        downloadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.downloadTask = nil; self.downloadingID = nil }
            do {
                let (file, response) = try await FeaturedWallpaperRequest.download(item.download, maxBytes: item.bytes, owner: owner, repo: repo)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                guard let filename = FeaturedWallpaperFile.filename(item.download.lastPathComponent, mimeType: response.mimeType) else {
                    self.transferState = .failed("featured.unsupportedFile")
                    return
                }
                self.transferState = .saving
                let result = await Task.detached(priority: .utility) {
                    await FeaturedWallpaperFile.copy(file, named: filename, in: destination,
                                                    integrity: (item.bytes, item.sha256))
                }.value
                switch result {
                case let .success(url):
                    let added = self.studio?.addFeaturedWallpaper(url, to: display) == true
                    self.transferState = .saved(url, displayID: display, added: added)
                case let .failure(error): self.transferState = .failed(error.key)
                }
            } catch {
                self.transferState = Task.isCancelled ? .idle : .failed("featured.downloadFailed")
            }
        }
    }

    private var cacheLimitBytes: Int64 {
        Int64(max(0, settings.featuredCacheLimitMB)) * 1024 * 1024
    }

    private func displayCacheURL(for item: FeaturedWallpaperCatalog.Wallpaper) -> URL? {
        let ext: String
        if let preview = item.preview {
            let candidate = preview.pathExtension.lowercased()
            ext = ["webp", "jpg", "jpeg", "png", "gif"].contains(candidate) ? candidate : "jpg"
        } else {
            ext = "jpg"
        }
        return displayCacheDirectory?.appendingPathComponent("\(item.sha256).display.\(ext)")
    }

    private func cachedDisplayFile(for item: FeaturedWallpaperCatalog.Wallpaper) -> URL? {
        guard let url = displayCacheURL(for: item),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    private func videoPreviewCacheURL(for item: FeaturedWallpaperCatalog.Wallpaper) -> URL? {
        guard let preview = item.previewVideo else { return nil }
        let candidate = preview.pathExtension.lowercased()
        let ext = ["mp4", "mov", "m4v"].contains(candidate) ? candidate : "mp4"
        return displayCacheDirectory?.appendingPathComponent("\(item.sha256).motion.\(ext)")
    }

    func cachedVideoPreviewURL(for item: FeaturedWallpaperCatalog.Wallpaper) -> URL? {
        guard let url = videoPreviewCacheURL(for: item),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    func prefetchVideoPreview(for item: FeaturedWallpaperCatalog.Wallpaper) async {
        guard item.previewVideo != nil, cacheLimitBytes > 0 else { return }
        if cachedVideoPreviewURL(for: item) != nil { return }
        if let result = await videoPreview(for: item), result.temporary {
            try? FileManager.default.removeItem(at: result.url)
        }
    }

    /// Downloads the short muted preview clip for a video wallpaper. Returns a temporary
    /// file when caching is disabled or the clip exceeds the cache limit; callers must remove it.
    func videoPreview(for item: FeaturedWallpaperCatalog.Wallpaper) async -> (url: URL, temporary: Bool)? {
        if let cached = cachedVideoPreviewURL(for: item) { return (cached, false) }
        if let existing = pendingVideoPreviews[item.sha256] { return await existing.value }
        guard item.previewVideo != nil else { return nil }
        let task = Task { [weak self] in await self?.downloadVideoPreview(for: item) }
        pendingVideoPreviews[item.sha256] = task
        let result = await task.value
        pendingVideoPreviews.removeValue(forKey: item.sha256)
        return result
    }

    private func downloadVideoPreview(for item: FeaturedWallpaperCatalog.Wallpaper) async -> (url: URL, temporary: Bool)? {
        if let cached = cachedVideoPreviewURL(for: item) { return (cached, false) }
        guard let previewURL = item.previewVideo, !Task.isCancelled else { return nil }
        let owner = repositoryOwner
        let repo = repositoryName
        await originalGate.acquire()
        guard !Task.isCancelled else { await originalGate.release(); return nil }
        let downloaded: (file: URL, response: URLResponse)
        do {
            downloaded = try await FeaturedWallpaperRequest.download(previewURL, maxBytes: 16 * 1024 * 1024, owner: owner, repo: repo)
        } catch {
            await originalGate.release()
            return nil
        }
        await originalGate.release()
        guard !Task.isCancelled,
              let name = FeaturedWallpaperFile.filename(previewURL.lastPathComponent, mimeType: downloaded.response.mimeType),
              MediaType.detect(URL(fileURLWithPath: name)) == .video else {
            try? FileManager.default.removeItem(at: downloaded.file)
            return nil
        }
        let limit = cacheLimitBytes
        let size = Int64((try? downloaded.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard limit > 0, size > 0, size <= limit,
              let destination = videoPreviewCacheURL(for: item), let directory = displayCacheDirectory else {
            return (downloaded.file, true)
        }
        let files = FileManager.default
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            let temp = directory.appendingPathComponent(".\(UUID().uuidString).\(destination.pathExtension)")
            defer { try? files.removeItem(at: temp) }
            try files.copyItem(at: downloaded.file, to: temp)
            try? files.removeItem(at: downloaded.file)
            if files.fileExists(atPath: destination.path) { try? files.removeItem(at: destination) }
            try files.moveItem(at: temp, to: destination)
            try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
            enforceCacheLimit()
            if files.fileExists(atPath: destination.path) { return (destination, false) }
            return nil
        } catch {
            try? files.removeItem(at: downloaded.file)
            return nil
        }
    }

    func updateCacheLimit() {
        enforceCacheLimit()
    }

    func clearDisplayCache() {
        if let directory = displayCacheDirectory { try? FileManager.default.removeItem(at: directory) }
        imageCache.removeAllObjects()
        cacheBytes = 0
    }

    /// Keeps the display cache within the preference limit, evicting least-recently-used files first.
    private func enforceCacheLimit() {
        guard let directory = displayCacheDirectory else { cacheBytes = 0; return }
        let limit = cacheLimitBytes
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else {
            cacheBytes = 0
            return
        }
        var entries: [(url: URL, size: Int64, date: Date)] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            entries.append((url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
        }
        entries.sort { $0.date < $1.date }
        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        for entry in entries {
            if total <= limit { break }
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
        cacheBytes = max(0, total)
    }

    func cancelTransfer() {
        if case .downloading = transferState { downloadTask?.cancel() }
    }

    func dismissStatus() {
        if downloadTask == nil { transferState = .idle }
    }

    func applySavedWallpaper() -> Bool {
        guard case let .saved(url, display, _) = transferState else { return false }
        return studio?.applyFeaturedWallpaper(url, to: display) == true
    }

    func close() {
        reloadTask?.cancel()
        cancelTransfer()
        imageCache.removeAllObjects()
    }
}

/// Bounds how many original files are fetched at once for the masonry feed.
private actor FeaturedDownloadGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = max(1, limit) }

    func acquire() async {
        if active < limit { active += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { active -= 1 }
        else { waiters.removeFirst().resume() }
    }
}

/// Decode original media for the masonry feed without retaining full-size bitmaps.
private enum FeaturedWallpaperDecoder {
    static func previewImage(from file: URL, media: MediaType, maxPixel: Int) -> CGImage? {
        switch media {
        case .image, .gif:
            return stillImage(from: file, maxPixel: maxPixel)
        case .video:
            let asset = AVURLAsset(url: file)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
            return try? generator.copyCGImage(at: .zero, actualTime: nil)
        case .unsupported:
            return nil
        }
    }

    private static func stillImage(from file: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0, width * height <= 100_000_000,
              CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary)
    }

    static func writeJPEG(_ image: CGImage, to url: URL, quality: CGFloat = 0.9) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}

/// Static public assets only; the app sends no cookies or credentials to the CDN.
private final class FeaturedWallpaperRequest: NSObject, URLSessionDownloadDelegate, Sendable {
    private let maxBytes: Int64
    private let catalogURL: URL?
    private let owner: String
    private let repo: String

    private init(maxBytes: Int64, catalogURL: URL?, owner: String, repo: String) {
        self.maxBytes = maxBytes
        self.catalogURL = catalogURL
        self.owner = owner
        self.repo = repo
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 300
        return URLSession(configuration: configuration)
    }()

    static func download(_ url: URL, maxBytes: Int64, catalogURL: URL? = nil,
                         owner: String = FeaturedWallpaperCatalog.defaultOwner,
                         repo: String = FeaturedWallpaperCatalog.defaultRepo) async throws -> (URL, URLResponse) {
        if let catalogURL {
            guard url == catalogURL else { throw URLError(.unsupportedURL) }
        } else {
            guard FeaturedWallpaperCatalog.isReleaseAsset(url, owner: owner, repo: repo) else { throw URLError(.unsupportedURL) }
        }
        let delegate = FeaturedWallpaperRequest(maxBytes: maxBytes, catalogURL: catalogURL, owner: owner, repo: repo)
        let (file, response) = try await session.download(for: URLRequest(url: url), delegate: delegate)
        do {
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard let finalURL = response.url, delegate.allows(finalURL),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  size > 0, size <= maxBytes else { throw URLError(.badServerResponse) }
            return (file, response)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private func allows(_ url: URL) -> Bool {
        if let catalogURL { return url == catalogURL }
        return FeaturedWallpaperCatalog.isReleaseAsset(url, owner: owner, repo: repo) || FeaturedWallpaperCatalog.isReleaseCDN(url)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(allows) == true ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > maxBytes || totalBytesExpectedToWrite > maxBytes { downloadTask.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The async download API owns the completed temporary file.
    }
}
