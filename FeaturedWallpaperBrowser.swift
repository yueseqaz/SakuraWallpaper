import AppKit
import ImageIO
import SwiftUI

@MainActor
final class FeaturedWallpaperBrowser: ObservableObject {
    @Published private(set) var catalog: FeaturedWallpaperCatalog?
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    @Published private(set) var transferState = WallpaperTransferState.idle
    @Published private(set) var downloadingID: String?

    private weak var studio: WallpaperStudioModel?
    private let settings: SettingsManager
    private let cache: URL?
    private var reloadTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private let thumbnailCache = NSCache<NSURL, NSImage>()

    init(studio: WallpaperStudioModel?, settings: SettingsManager = .shared) {
        self.studio = studio
        self.settings = settings
        cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "SakuraWallpaper", isDirectory: true)
            .appendingPathComponent("featured-wallpapers.json")
        thumbnailCache.totalCostLimit = 32 * 1024 * 1024
    }

    func loadIfNeeded() {
        if catalog == nil { reload() }
    }

    func reload() {
        guard reloadTask == nil else { return }
        isLoading = true
        loadFailed = false
        reloadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isLoading = false; self.reloadTask = nil }
            if self.catalog == nil, let cache = self.cache,
               let size = (try? cache.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
               size <= FeaturedWallpaperCatalog.maxCatalogBytes, let data = try? Data(contentsOf: cache) {
                self.catalog = try? FeaturedWallpaperCatalog.decode(data)
            }
            do {
                let (file, _) = try await FeaturedWallpaperRequest.download(FeaturedWallpaperCatalog.feed,
                    maxBytes: Int64(FeaturedWallpaperCatalog.maxCatalogBytes), isCatalog: true)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                let data = try Data(contentsOf: file)
                self.catalog = try FeaturedWallpaperCatalog.decode(data)
                if let cache = self.cache {
                    try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: cache, options: .atomic)
                }
            } catch {
                if !Task.isCancelled { self.loadFailed = true }
            }
        }
    }

    func thumbnail(for url: URL) async -> NSImage? {
        if let result = thumbnailCache.object(forKey: url as NSURL) { return result }
        guard let (file, response) = try? await FeaturedWallpaperRequest.download(url, maxBytes: 2 * 1024 * 1024) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard !Task.isCancelled, let name = OnlineWallpaperFile.filename(url.lastPathComponent, mimeType: response.mimeType),
              MediaType.detect(URL(fileURLWithPath: name)) == .image,
              let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0, width * height <= 16_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 640,
              ] as CFDictionary) else { return nil }
        let result = NSImage(cgImage: image, size: .zero)
        thumbnailCache.setObject(result, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
        return result
    }

    func download(_ item: FeaturedWallpaperCatalog.Wallpaper) {
        guard downloadTask == nil else { return }
        guard let display = studio?.state.selectedID else {
            transferState = .failed("error.screenNotFound")
            return
        }
        let destination = settings.onlineWallpaperDirectory
        downloadingID = item.id
        transferState = .downloading
        downloadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.downloadTask = nil; self.downloadingID = nil }
            do {
                let (file, response) = try await FeaturedWallpaperRequest.download(item.download, maxBytes: item.bytes)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                guard let filename = OnlineWallpaperFile.filename(item.download.lastPathComponent, mimeType: response.mimeType) else {
                    self.transferState = .failed("online.unsupportedFile")
                    return
                }
                self.transferState = .saving
                let result = await Task.detached(priority: .utility) {
                    let files = FileManager.default
                    let folder = files.temporaryDirectory.appendingPathComponent("SakuraWallpaper-featured-\(UUID())", isDirectory: true)
                    do {
                        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                        defer { try? files.removeItem(at: folder) }
                        let staging = folder.appendingPathComponent(filename)
                        try files.moveItem(at: file, to: staging)
                        return await OnlineWallpaperFile.save(staging, named: filename, in: destination,
                                                              integrity: (item.bytes, item.sha256))
                    } catch { return .failure(.cannotSave) }
                }.value
                switch result {
                case let .success(url):
                    let added = self.studio?.addOnlineWallpaper(url, to: display) == true
                    self.transferState = .saved(url, displayID: display, added: added)
                case let .failure(error): self.transferState = .failed(error.key)
                }
            } catch {
                self.transferState = Task.isCancelled ? .idle : .failed("online.downloadFailed")
            }
        }
    }

    func cancelTransfer() {
        if case .downloading = transferState { downloadTask?.cancel() }
    }

    func dismissStatus() {
        if downloadTask == nil { transferState = .idle }
    }

    func applySavedWallpaper() -> Bool {
        guard case let .saved(url, display, _) = transferState else { return false }
        return studio?.applyOnlineWallpaper(url, to: display) == true
    }

    func close() {
        reloadTask?.cancel()
        cancelTransfer()
        thumbnailCache.removeAllObjects()
    }
}

/// Static public assets only; the app sends no cookies or credentials to the CDN.
private final class FeaturedWallpaperRequest: NSObject, URLSessionDownloadDelegate, Sendable {
    private let maxBytes: Int64
    private let isCatalog: Bool

    private init(maxBytes: Int64, isCatalog: Bool) {
        self.maxBytes = maxBytes
        self.isCatalog = isCatalog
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

    static func download(_ url: URL, maxBytes: Int64, isCatalog: Bool = false) async throws -> (URL, URLResponse) {
        guard isCatalog ? url == FeaturedWallpaperCatalog.feed : FeaturedWallpaperCatalog.isReleaseAsset(url) else {
            throw URLError(.unsupportedURL)
        }
        let delegate = FeaturedWallpaperRequest(maxBytes: maxBytes, isCatalog: isCatalog)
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
        if isCatalog { return url == FeaturedWallpaperCatalog.feed }
        return FeaturedWallpaperCatalog.isReleaseAsset(url) || FeaturedWallpaperCatalog.isReleaseCDN(url)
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
