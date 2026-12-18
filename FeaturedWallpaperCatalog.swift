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
        let thumbnail: URL
        let download: URL
        let sha256: String
    }

    let schema: Int
    let tags: [Tag]
    let wallpapers: [Wallpaper]

    static let feed = URL(string: "https://raw.githubusercontent.com/yueseqaz/SakuraWallpaper/main/wallpaper-source/catalog.json")!
    static let maxCatalogBytes = 2 * 1024 * 1024
    static let maxWallpaperBytes: Int64 = 256 * 1024 * 1024

    static func decode(_ data: Data) throws -> Self {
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
                  Self.isReleaseAsset(item.thumbnail) && Self.isReleaseAsset(item.download) &&
                  MediaType.detect(item.download) != .unsupported && MediaType.detect(item.thumbnail) == .image
              }) else { throw InvalidCatalog() }
        return catalog
    }

    private static func isSlug(_ value: String) -> Bool {
        value.range(of: "^[a-z0-9][a-z0-9-]{0,63}$", options: .regularExpression) != nil
    }

    static func isReleaseAsset(_ url: URL) -> Bool {
        guard OnlineWallpaperSite.isSecureWebURL(url), url.host?.lowercased() == "github.com", (url.port ?? 443) == 443,
              url.query == nil, url.fragment == nil else { return false }
        // Match the encoded path too, so no escape can turn into an extra path component.
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        return path.range(of: #"^/yueseqaz/SakuraWallpaper/releases/download/wallpapers-[a-zA-Z0-9][a-zA-Z0-9._-]*/[a-zA-Z0-9][a-zA-Z0-9._-]*$"#,
                          options: .regularExpression) != nil
    }

    static func isReleaseCDN(_ url: URL) -> Bool {
        guard OnlineWallpaperSite.isSecureWebURL(url), (url.port ?? 443) == 443 else { return false }
        return ["release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(url.host?.lowercased())
    }

    private struct InvalidCatalog: Error {}
}
