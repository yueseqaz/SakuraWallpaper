import AppKit
import AVFoundation
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Token storage

enum GitHubTokenStore {
    private static let key = "sakurawallpaper_github_token"

    static func read() -> String {
        UserDefaults.standard.string(forKey: key) ?? ""
    }

    static func save(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(trimmed, forKey: key)
        }
    }

    static func delete() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - Draft model

struct WallpaperUploadDraft: Identifiable {
    let id = UUID()
    let sourceURL: URL
    let mediaType: MediaType
    let width: Int
    let height: Int
    let bytes: Int64
    let thumbnail: NSImage?
    var title: String
    var wallpaperID: String
    var tags: Set<String>

    static let defaultTags: [FeaturedWallpaperCatalog.Tag] = [
        .init(id: "sakura", names: ["en": "Sakura", "zh-Hans": "樱花"]),
        .init(id: "nature", names: ["en": "Nature", "zh-Hans": "自然"]),
        .init(id: "city", names: ["en": "City", "zh-Hans": "城市"]),
        .init(id: "night", names: ["en": "Night", "zh-Hans": "夜景"]),
        .init(id: "minimal", names: ["en": "Minimal", "zh-Hans": "极简"]),
        .init(id: "anime", names: ["en": "Anime", "zh-Hans": "动漫"]),
        .init(id: "video", names: ["en": "Video", "zh-Hans": "视频"]),
        .init(id: "portrait", names: ["en": "Portrait", "zh-Hans": "人像"]),
    ]
}

enum GitHubUploadError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case let .message(value): return value }
    }
}

// MARK: - Uploader model

@MainActor
final class WallpaperUploaderModel: ObservableObject {
    @Published var drafts: [WallpaperUploadDraft] = []
    @Published private(set) var availableTags: [FeaturedWallpaperCatalog.Tag] = WallpaperUploadDraft.defaultTags
    @Published private(set) var targetOwner = ""
    @Published private(set) var targetRepo = ""
    @Published private(set) var targetBranch = FeaturedWallpaperCatalog.defaultBranch
    @Published private(set) var hasToken = false
    @Published private(set) var isUploading = false
    @Published private(set) var uploadProgress: Double = 0
    @Published private(set) var statusMessage = ""
    @Published var errorMessage = ""

    private weak var studio: WallpaperStudioModel?
    private let settings: SettingsManager

    init(studio: WallpaperStudioModel?, settings: SettingsManager = .shared) {
        self.studio = studio
        self.settings = settings
        targetOwner = settings.githubOwner
        targetRepo = settings.githubRepo
        targetBranch = settings.githubBranch
    }

    var hasRepositoryConfiguration: Bool {
        FeaturedWallpaperCatalog.isValidRepositoryName(targetOwner) && FeaturedWallpaperCatalog.isValidRepositoryName(targetRepo)
    }

    var isConfigured: Bool {
        hasToken && hasRepositoryConfiguration
    }

    var validationMessage: String? {
        if !hasToken { return "upload.needsConfig".localized }
        var seen = Set<String>()
        for draft in drafts {
            let identifier = draft.wallpaperID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard identifier.range(of: "^[a-z0-9][a-z0-9-]{0,63}$", options: .regularExpression) != nil,
                  seen.insert(identifier).inserted else { return "upload.invalidID".localized }
            guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "upload.needTitle".localized }
            guard !draft.tags.isEmpty else { return "upload.needsTag".localized }
        }
        return nil
    }

    func reloadConfiguration() {
        targetOwner = settings.githubOwner
        targetRepo = settings.githubRepo
        targetBranch = settings.githubBranch
        hasToken = !GitHubTokenStore.read().isEmpty
        let owner = targetOwner, repo = targetRepo, branch = targetBranch
        Task { [weak self] in
            await self?.loadTags(owner: owner, repo: repo, branch: branch)
        }
    }

    private func loadTags(owner: String, repo: String, branch: String) async {
        let token = GitHubTokenStore.read()
        guard !token.isEmpty, FeaturedWallpaperCatalog.isValidRepositoryName(owner),
              FeaturedWallpaperCatalog.isValidRepositoryName(repo) else {
            availableTags = WallpaperUploadDraft.defaultTags
            return
        }
        let client = GitHubClient(token: token, owner: owner, repo: repo, branch: branch.isEmpty ? FeaturedWallpaperCatalog.defaultBranch : branch)
        if let file = try? await client.fetchCatalog(),
           let catalog = try? FeaturedWallpaperCatalog.decode(file.data, owner: owner, repo: repo) {
            availableTags = catalog.tags
        } else {
            availableTags = WallpaperUploadDraft.defaultTags
        }
    }

    func addFiles(_ urls: [URL]) {
        let stamp = Self.batchStamp()
        let startingIndex = drafts.count
        Task { [weak self] in
            var skipped: [String] = []
            var offset = 0
            for url in urls {
                let media = MediaType.detect(url)
                guard media == .image || media == .gif || media == .video else {
                    skipped.append(url.lastPathComponent)
                    continue
                }
                offset += 1
                guard let info = await Self.inspect(url, media: media) else {
                    skipped.append(url.lastPathComponent)
                    continue
                }
                guard let self else { return }
                let thumbnail = info.thumbnail.map { NSImage(cgImage: $0, size: .zero) }
                let draft = WallpaperUploadDraft(sourceURL: url, mediaType: media, width: info.width, height: info.height,
                                                 bytes: info.bytes, thumbnail: thumbnail,
                                                 title: Self.suggestedTitle(for: url),
                                                 wallpaperID: "wallpaper-\(stamp)-\(startingIndex + offset)",
                                                 tags: [])
                self.drafts.append(draft)
            }
            if let self, !skipped.isEmpty {
                self.errorMessage = "upload.skipped".localized(skipped.joined(separator: ", "))
            }
        }
    }

    func removeAllDrafts() {
        guard !isUploading else { return }
        drafts.removeAll()
        errorMessage = ""
        statusMessage = ""
    }

    func upload() {
        guard !isUploading else { return }
        errorMessage = ""
        statusMessage = ""
        if let validationMessage {
            errorMessage = validationMessage
            return
        }
        let token = GitHubTokenStore.read()
        guard !token.isEmpty else { errorMessage = "upload.needsConfig".localized; return }
        let owner = settings.githubOwner, repo = settings.githubRepo
        let branch = settings.githubBranch.isEmpty ? FeaturedWallpaperCatalog.defaultBranch : settings.githubBranch
        guard let feed = FeaturedWallpaperCatalog.feedURL(owner: owner, repo: repo, branch: branch) else {
            errorMessage = "upload.needsConfig".localized
            return
        }
        _ = feed
        let client = GitHubClient(token: token, owner: owner, repo: repo, branch: branch)
        let snapshots = drafts
        isUploading = true
        uploadProgress = 0
        statusMessage = "upload.uploading".localized
        Task { [weak self] in
            do {
                _ = try await Self.publish(drafts: snapshots, client: client, progress: { [weak self] message in
                    self?.statusMessage = message
                }, uploadProgress: { [weak self] value in
                    self?.uploadProgress = min(1, max(0, value))
                })
                guard let self else { return }
                self.isUploading = false
                self.uploadProgress = 1
                self.statusMessage = "upload.published".localized(snapshots.count, owner, repo)
                self.drafts.removeAll()
                self.studio?.didPublishFeaturedWallpapers()
                self.reloadConfiguration()
            } catch {
                guard let self else { return }
                self.isUploading = false
                self.uploadProgress = 0
                self.statusMessage = ""
                self.errorMessage = "upload.failed".localized(error.localizedDescription)
            }
        }
    }

    // MARK: Inspection and publishing helpers

    private struct Inspection {
        let width: Int
        let height: Int
        let bytes: Int64
        let thumbnail: CGImage?
    }

    private static func inspect(_ url: URL, media: MediaType) async -> Inspection? {
        let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        if media == .image || media == .gif {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Double,
                  let height = properties[kCGImagePropertyPixelHeight] as? Double,
                  width > 0, height > 0 else { return nil }
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 180,
            ] as CFDictionary)
            return Inspection(width: Int(width), height: Int(height), bytes: bytes, thumbnail: thumbnail)
        }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let naturalSize = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return nil }
        let transformed = naturalSize.applying(transform)
        let width = max(1, Int(abs(transformed.width)))
        let height = max(1, Int(abs(transformed.height)))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 180, height: 180)
        let thumbnail = try? generator.copyCGImage(at: .zero, actualTime: nil)
        return Inspection(width: width, height: height, bytes: bytes, thumbnail: thumbnail)
    }

    private static func suggestedTitle(for url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        var title = stem.replacingOccurrences(of: "^【[^】]*】", with: "", options: .regularExpression)
        title = title.replacingOccurrences(of: "-壁纸$", with: "", options: .regularExpression)
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? stem : title
    }

    private static func batchStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    private static func publish(drafts: [WallpaperUploadDraft], client: GitHubClient,
                                progress: @escaping @MainActor (String) -> Void,
                                uploadProgress: @escaping @MainActor (Double) -> Void) async throws -> Int {
        let existing = try await client.fetchCatalog()
        var existingWallpapers: [[String: Any]] = []
        var tagObjects: [[String: Any]] = []
        var allowedTagIDs = Set(WallpaperUploadDraft.defaultTags.map(\.id))
        var existingIDs = Set<String>()
        if let existing {
            guard let root = try JSONSerialization.jsonObject(with: existing.data) as? [String: Any],
                  let catalog = try? FeaturedWallpaperCatalog.decode(existing.data, owner: client.owner, repo: client.repo) else {
                throw GitHubUploadError.message("upload.invalidCatalog".localized)
            }
            existingWallpapers = root["wallpapers"] as? [[String: Any]] ?? []
            tagObjects = root["tags"] as? [[String: Any]] ?? []
            allowedTagIDs = Set(catalog.tags.map(\.id))
            existingIDs = Set(existingWallpapers.compactMap { $0["id"] as? String })
        } else {
            tagObjects = WallpaperUploadDraft.defaultTags.map { ["id": $0.id, "names": $0.names] }
        }
        for draft in drafts {
            let identifier = draft.wallpaperID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !existingIDs.contains(identifier) else {
                throw GitHubUploadError.message("upload.duplicateID".localized(identifier))
            }
            guard draft.tags.isSubset(of: allowedTagIDs) else {
                throw GitHubUploadError.message("upload.invalidTags".localized)
            }
        }

        let tag = "wallpapers-\(batchStamp())"
        let release = try await client.createRelease(tag: tag, title: "精选壁纸 \(tag.replacingOccurrences(of: "wallpapers-", with: ""))",
                                                       notes: "通过 SakuraWallpaper 壁纸上传套件发布")
        var records: [[String: Any]] = []
        let uploadWeight = 0.92
        let perDraft = uploadWeight / Double(drafts.count)
        for (index, draft) in drafts.enumerated() {
            progress("upload.uploadingItem".localized(index + 1, drafts.count, draft.title))
            let base = Double(index) * perDraft
            let identifier = draft.wallpaperID.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let ext = draft.sourceURL.pathExtension.lowercased()
            let originalName = "\(identifier).original.\(ext)"
            guard let preview = await makePreviewData(for: draft) else {
                throw GitHubUploadError.message("upload.previewFailed".localized(title))
            }
            let previewName = "\(identifier).preview.\(preview.ext)"
            let originalPart = perDraft * 0.88
            let previewPart = perDraft * 0.12
            let originalCallback: @Sendable (Int64, Int64) -> Void = { sent, total in
                let ratio = total > 0 ? min(1, Double(sent) / Double(total)) : 0
                Task { @MainActor in uploadProgress(base + originalPart * ratio) }
            }
            _ = try await client.uploadAsset(release.uploadURL, name: originalName, fileURL: draft.sourceURL,
                                              progress: originalCallback)
            let previewCallback: @Sendable (Int64, Int64) -> Void = { sent, total in
                let ratio = total > 0 ? min(1, Double(sent) / Double(total)) : 0
                Task { @MainActor in uploadProgress(base + originalPart + previewPart * ratio) }
            }
            _ = try await client.uploadAsset(release.uploadURL, name: previewName, data: preview.data,
                                              progress: previewCallback)
            uploadProgress(base + originalPart + previewPart)
            guard let sha = await sha256Hex(of: draft.sourceURL) else {
                throw GitHubUploadError.message("upload.readFailed".localized(draft.sourceURL.lastPathComponent))
            }
            let bytes = Int64((try? draft.sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int(draft.bytes))
            let releaseBase = "https://github.com/\(client.owner)/\(client.repo)/releases/download/\(tag)/"
            records.append([
                "id": identifier, "title": title, "width": draft.width, "height": draft.height,
                "bytes": bytes, "tags": Array(draft.tags).sorted(),
                "preview": releaseBase + previewName, "download": releaseBase + originalName, "sha256": sha,
            ])
        }
        uploadProgress(0.95)
        let merged: [String: Any] = ["schema": 1, "tags": tagObjects, "wallpapers": records + existingWallpapers]
        let data = try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys])
        guard data.count <= FeaturedWallpaperCatalog.maxCatalogBytes else {
            throw GitHubUploadError.message("upload.catalogTooLarge".localized)
        }
        try await client.putCatalog(data: data, sha: existing?.sha)
        return drafts.count
    }

    private static func makePreviewData(for draft: WallpaperUploadDraft) async -> (data: Data, ext: String)? {
        let cgImage: CGImage? = await Task.detached(priority: .utility) { () -> CGImage? in
            switch draft.mediaType {
            case .image, .gif:
                guard let source = CGImageSourceCreateWithURL(draft.sourceURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                      CGImageSourceGetCount(source) > 0 else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2048,
                ] as CFDictionary)
            case .video:
                let asset = AVURLAsset(url: draft.sourceURL)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 2048, height: 2048)
                return try? generator.copyCGImage(at: .zero, actualTime: nil)
            case .unsupported:
                return nil
            }
        }.value
        guard let cgImage else { return nil }
        if let webp = WebPEncoder.encode(cgImage, quality: 85) { return (webp, "webp") }
        if let jpeg = jpegData(from: cgImage) { return (jpeg, "jpg") }
        return nil
    }

    private static func jpegData(from image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    private static func sha256Hex(of url: URL) async -> String? {
        await Task.detached(priority: .utility) { () -> String? in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            var hash = SHA256()
            do {
                while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                    if Task.isCancelled { return nil }
                    hash.update(data: data)
                }
            } catch { return nil }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void

    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        onProgress(totalBytesSent, totalBytesExpectedToSend)
    }
}

// MARK: - GitHub API

struct GitHubClient {
    let token: String
    let owner: String
    let repo: String
    let branch: String

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 600
        configuration.timeoutIntervalForResource = 3600
        configuration.waitsForConnectivity = true
        return URLSession(configuration: configuration)
    }()

    struct CatalogFile {
        let data: Data
        let sha: String
    }

    struct ReleaseInfo {
        let uploadURL: String
    }

    private struct RequestFailure: Error {
        let message: String
    }

    func fetchCatalog() async throws -> CatalogFile? {
        var components = URLComponents(string: "https://api.github.com/repos/\(owner)/\(repo)/contents/wallpaper-source/catalog.json")!
        components.queryItems = [URLQueryItem(name: "ref", value: branch)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.timeoutInterval = 600
        applyHeaders(&request)
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        try check(status: status, data: data)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? String,
              let sha = json["sha"] as? String,
              let decoded = Data(base64Encoded: content, options: .ignoreUnknownCharacters),
              decoded.count <= FeaturedWallpaperCatalog.maxCatalogBytes else {
            throw GitHubUploadError.message("upload.invalidCatalog".localized)
        }
        return CatalogFile(data: decoded, sha: sha)
    }

    func putCatalog(data: Data, sha: String?) async throws {
        var body: [String: Any] = [
            "message": "feat: publish featured wallpapers [skip ci]",
            "content": data.base64EncodedString(),
            "branch": branch,
        ]
        if let sha { body["sha"] = sha }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(owner)/\(repo)/contents/wallpaper-source/catalog.json")!)
        request.httpMethod = "PUT"
        request.timeoutInterval = 600
        applyHeaders(&request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (responseData, response) = try await Self.session.data(for: request)
        try check(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: responseData)
    }

    func createRelease(tag: String, title: String, notes: String) async throws -> ReleaseInfo {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        applyHeaders(&request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "tag_name": tag, "target_commitish": branch, "name": title, "body": notes,
            "draft": false, "prerelease": true,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        try check(status: status, data: data)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uploadURL = json["upload_url"] as? String else {
            throw GitHubUploadError.message("upload.failed".localized("missing upload_url"))
        }
        return ReleaseInfo(uploadURL: uploadURL)
    }

    @discardableResult
    func uploadAsset(_ uploadURL: String, name: String, fileURL: URL,
                     progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> String {
        try await withUploadRetry {
            let request = try assetRequest(uploadURL, name: name)
            let delegate = progress.map { UploadProgressDelegate(onProgress: $0) }
            let (data, response) = try await Self.session.upload(for: request, fromFile: fileURL, delegate: delegate)
            try checkUpload(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
            return name
        }
    }

    @discardableResult
    func uploadAsset(_ uploadURL: String, name: String, data: Data,
                     progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> String {
        try await withUploadRetry {
            let request = try assetRequest(uploadURL, name: name)
            let delegate = progress.map { UploadProgressDelegate(onProgress: $0) }
            let (responseData, response) = try await Self.session.upload(for: request, from: data, delegate: delegate)
            try checkUpload(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: responseData)
            return name
        }
    }

    private func assetRequest(_ uploadURL: String, name: String) throws -> URLRequest {
        let base = uploadURL.replacingOccurrences(of: "{?name,label}", with: "")
        guard var components = URLComponents(string: base) else {
            throw GitHubUploadError.message("upload.failed".localized("invalid upload URL"))
        }
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        guard let url = components.url else {
            throw GitHubUploadError.message("upload.failed".localized("invalid upload URL"))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        applyHeaders(&request)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func withUploadRetry<T>(_ operation: @escaping () async throws -> T) async throws -> T {
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                return try await operation()
            } catch let error as URLError where Self.retryableURLCodes.contains(error.code) {
                lastError = error
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(1 << attempt) * 1_000_000_000)
                }
            }
        }
        throw lastError ?? URLError(.timedOut)
    }

    private static let retryableURLCodes: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed,
        .notConnectedToInternet, .secureConnectionFailed, .cannotFindHost,
    ]

    private func checkUpload(status: Int, data: Data) throws {
        if status == 422, let text = String(data: data, encoding: .utf8), text.contains("already_exists") {
            return
        }
        try check(status: status, data: data)
    }

    private func applyHeaders(_ request: inout URLRequest) {
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("SakuraWallpaper", forHTTPHeaderField: "User-Agent")
    }

    private func check(status: Int, data: Data) throws {
        guard (200..<300).contains(status) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw GitHubUploadError.message(message ?? "HTTP \(status)")
        }
    }
}

// MARK: - Uploader page

struct WallpaperUploaderView: View {
    @ObservedObject var model: WallpaperStudioModel
    @ObservedObject var uploader: WallpaperUploaderModel
    @Environment(\.colorScheme) private var colorScheme
    private var colors: StudioColors { StudioColors(dark: colorScheme == .dark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("upload.title".localized)
                        .font(.system(size: StudioLayout.title, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(uploader.hasRepositoryConfiguration
                         ? "upload.target".localized(uploader.targetOwner, uploader.targetRepo,
                                                    uploader.targetBranch.isEmpty ? FeaturedWallpaperCatalog.defaultBranch : uploader.targetBranch)
                         : "upload.targetUnset".localized)
                        .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if !uploader.isConfigured {
                    Button("upload.configure".localized) { model.workspace = .preferences }
                        .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                }
                Button("upload.choose".localized) { chooseFiles() }
                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                    .disabled(uploader.isUploading)
                if !uploader.drafts.isEmpty {
                    Button("upload.clear".localized) { uploader.removeAllDrafts() }
                        .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                        .disabled(uploader.isUploading)
                }
                Button(isPublishingLabel) { uploader.upload() }
                    .buttonStyle(StudioButtonStyle(colors: colors, role: .primary))
                    .disabled(uploader.isUploading || uploader.drafts.isEmpty || uploader.validationMessage != nil)
            }
            if !uploader.hasToken {
                HStack(spacing: 8) {
                    StudioIcon(.download).foregroundColor(colors.muted)
                    Text("upload.needsConfig".localized).font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(colors.panel, in: RoundedRectangle(cornerRadius: StudioLayout.thumbRadius))
            }
            if uploader.drafts.isEmpty {
                VStack(spacing: 10) {
                    Spacer(minLength: 0)
                    StudioIcon(.image, size: 28).foregroundColor(colors.muted)
                    Text("upload.emptyTitle".localized).fontWeight(.semibold)
                    Text("upload.emptyDetail".localized)
                        .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                        .multilineTextAlignment(.center)
                    Button("upload.choose".localized) { chooseFiles() }
                        .buttonStyle(StudioButtonStyle(colors: colors, role: .primary))
                        .disabled(uploader.isUploading)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach($uploader.drafts) { $draft in
                            draftRow($draft)
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
            if let validation = uploader.validationMessage, !uploader.drafts.isEmpty, !uploader.isUploading {
                Text(validation).font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
            }
            if !uploader.errorMessage.isEmpty {
                Text(uploader.errorMessage)
                    .font(.system(size: StudioLayout.caption)).foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if uploader.isUploading {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(uploader.statusMessage)
                            .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Text("\(Int((uploader.uploadProgress * 100).rounded()))%")
                            .font(.system(size: StudioLayout.caption, design: .monospaced))
                            .foregroundColor(colors.muted)
                    }
                    ProgressView(value: uploader.uploadProgress)
                        .progressViewStyle(.linear)
                }
            } else if !uploader.statusMessage.isEmpty {
                Text(uploader.statusMessage)
                    .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { uploader.reloadConfiguration() }
    }

    private var isPublishingLabel: String {
        uploader.drafts.isEmpty ? "upload.publish".localized : "upload.publishCount".localized(uploader.drafts.count)
    }

    private var languageCode: String {
        let language = model.preferences.language
        return language == "system" ? (Bundle.main.preferredLocalizations.first ?? "en") : language
    }

    private func draftRow(_ draft: Binding<WallpaperUploadDraft>) -> some View {
        let value = draft.wrappedValue
        return HStack(alignment: .top, spacing: 12) {
            Group {
                if let thumbnail = value.thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFill()
                } else {
                    StudioIcon(.image).foregroundColor(colors.muted)
                }
            }
            .frame(width: 150, height: 84)
            .background(colors.control)
            .clipShape(RoundedRectangle(cornerRadius: StudioLayout.thumbRadius))
            .clipped()
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    labeledField("upload.titleField".localized, text: draft.title)
                    labeledField("upload.idField".localized, text: draft.wallpaperID, monospaced: true)
                    Spacer(minLength: 0)
                    Button { uploader.drafts.removeAll { $0.id == value.id } } label: {
                        StudioIcon(.close)
                    }
                    .buttonStyle(StudioButtonStyle(colors: colors, iconOnly: true))
                    .disabled(uploader.isUploading)
                    .help("upload.remove".localized)
                }
                HStack(spacing: 6) {
                    Text("\(value.width) × \(value.height)")
                        .font(.system(size: StudioLayout.caption, design: .monospaced)).foregroundColor(colors.muted)
                    Text(ByteCountFormatter.string(fromByteCount: value.bytes, countStyle: .file))
                        .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                    Spacer(minLength: 0)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(uploader.availableTags) { tag in
                                let selected = value.tags.contains(tag.id)
                                Button(tag.title(language: languageCode)) {
                                    if selected { draft.wrappedValue.tags.remove(tag.id) }
                                    else { draft.wrappedValue.tags.insert(tag.id) }
                                }
                                .buttonStyle(StudioButtonStyle(colors: colors, role: selected ? .selected : .normal))
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(colors.panel, in: RoundedRectangle(cornerRadius: StudioLayout.stageRadius))
        .overlay(RoundedRectangle(cornerRadius: StudioLayout.stageRadius).strokeBorder(colors.divider, lineWidth: StudioLayout.hairline))
    }

    private func labeledField(_ label: String, text: Binding<String>, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
            TextField(label, text: text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: StudioLayout.body, design: monospaced ? .monospaced : .default))
                .frame(width: monospaced ? 190 : 150)
                .disabled(uploader.isUploading)
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = "upload.choose".localized
        panel.allowedContentTypes = [.image, .movie]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { uploader.addFiles(panel.urls) }
        }
        if let window = model.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }
}
