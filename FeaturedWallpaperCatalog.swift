import Foundation

/// The branch holds the catalog; immutable wallpaper-* releases hold the media.
struct FeaturedWallpaperCatalog: Decodable {
    struct Tag: Decodable, Identifiable {
        let id: String
        let names: [String: String]

        func title(language: String) -> String { names[language] ?? names["en"] ?? id }
    }

    struct Wallpaper: Decodable, Identifiable {
        let id: String
        let title: String
        let width: Int
        let height: Int
        let bytes: Int64
        let tags: [String]
        let preview: URL?
        let previewVideo: URL?
        let download: URL
        let sha256: String
    }

    let schema: Int
    let tags: [Tag]
    let wallpapers: [Wallpaper]

    static let defaultOwner = "yueseqaz"
    static let defaultRepo = "SakuraWallpaper"
    static let defaultBranch = "main"
    static let feed = feedURL(owner: defaultOwner, repo: defaultRepo, branch: defaultBranch)!
    static let maxCatalogBytes = 2 * 1024 * 1024
    static let maxWallpaperBytes: Int64 = 256 * 1024 * 1024

    static func isValidRepositoryName(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil
    }

    static func isValidBranch(_ value: String) -> Bool {
        guard value.range(of: "^[A-Za-z0-9._/-]+$", options: .regularExpression) != nil,
              !value.hasPrefix("/"), !value.hasSuffix("/"), !value.contains("//"), !value.contains("..") else { return false }
        return true
    }

    static func feedURL(owner: String, repo: String, branch: String) -> URL? {
        guard isValidRepositoryName(owner), isValidRepositoryName(repo), isValidBranch(branch) else { return nil }
        return URL(string: "https://raw.githubusercontent.com/\(owner)/\(repo)/\(branch)/wallpaper-source/catalog.json")
    }

    static func decode(_ data: Data, owner: String = defaultOwner, repo: String = defaultRepo) throws -> Self {
        guard data.count <= maxCatalogBytes else { throw InvalidCatalog() }
        let catalog = try JSONDecoder().decode(Self.self, from: data)
        let tagIDs = Set(catalog.tags.map(\.id))
        guard catalog.schema == 1,
              catalog.tags.count == tagIDs.count,
              catalog.wallpapers.count == Set(catalog.wallpapers.map(\.id)).count,
              catalog.tags.allSatisfy({ Self.isSlug($0.id) && $0.names["en"]?.isEmpty == false }),
              catalog.wallpapers.allSatisfy({ item in
                  Self.isSlug(item.id) && !item.title.isEmpty && item.width > 0 && item.height > 0 &&
                  (1...maxWallpaperBytes).contains(item.bytes) && Set(item.tags).isSubset(of: tagIDs) &&
                  item.sha256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil &&
                  Self.isReleaseAsset(item.download, owner: owner, repo: repo) && MediaType.detect(item.download) != .unsupported &&
                  (item.preview.map { Self.isReleaseAsset($0, owner: owner, repo: repo) && MediaType.detect($0) == .image } ?? true) &&
                  (item.previewVideo.map { Self.isReleaseAsset($0, owner: owner, repo: repo) && MediaType.detect($0) == .video } ?? true)
              }) else { throw InvalidCatalog() }
        return catalog
    }

    private static func isSlug(_ value: String) -> Bool {
        value.range(of: "^[a-z0-9][a-z0-9-]{0,63}$", options: .regularExpression) != nil
    }

    private static func isSecureWebURL(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host, !host.isEmpty,
              url.port.map({ (1...65535).contains($0) }) ?? true else { return false }
        return true
    }

    static func isReleaseAsset(_ url: URL, owner: String = defaultOwner, repo: String = defaultRepo) -> Bool {
        guard isValidRepositoryName(owner), isValidRepositoryName(repo),
              isSecureWebURL(url), url.host?.lowercased() == "github.com", (url.port ?? 443) == 443,
              url.query == nil, url.fragment == nil else { return false }
        // Match the encoded path too, so no escape can turn into an extra path component.
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        let prefix = "/\(owner)/\(repo)/releases/download/"
        guard path.hasPrefix(prefix) else { return false }
        let rest = path.dropFirst(prefix.count)
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        return parts[0].range(of: "^wallpapers-[a-zA-Z0-9][a-zA-Z0-9._-]*$", options: .regularExpression) != nil &&
               parts[1].range(of: "^[a-zA-Z0-9][a-zA-Z0-9._-]*$", options: .regularExpression) != nil
    }

    static func isReleaseCDN(_ url: URL) -> Bool {
        guard isSecureWebURL(url), (url.port ?? 443) == 443 else { return false }
        return ["release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(url.host?.lowercased())
    }

    private struct InvalidCatalog: Error {}
}
