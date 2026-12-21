import Foundation
import XCTest
@testable import SakuraWallpaperCore

final class FeaturedWallpaperCatalogTests: XCTestCase {
    private let asset = "https://github.com/yueseqaz/SakuraWallpaper/releases/download/wallpapers-test/sakura.original.jpg"

    func testDecodesWallpaperAndLocalizesTags() throws {
        let catalog = try FeaturedWallpaperCatalog.decode(fixture())
        XCTAssertEqual(catalog.wallpapers.first?.id, "sakura")
        XCTAssertEqual(catalog.wallpapers.first?.download.absoluteString, asset)
        XCTAssertEqual(catalog.tags.first?.title(language: "zh-Hans"), "樱花")
        XCTAssertEqual(catalog.tags.first?.title(language: "ja"), "Sakura")
    }

    func testRejectsUnknownTagsOversizedFilesAndBadChecksums() throws {
        XCTAssertThrowsError(try FeaturedWallpaperCatalog.decode(fixture(tags: ["missing"])))
        XCTAssertThrowsError(try FeaturedWallpaperCatalog.decode(fixture(bytes: 268_435_457)))
        XCTAssertThrowsError(try FeaturedWallpaperCatalog.decode(fixture(sha: "bad")))
        XCTAssertThrowsError(try FeaturedWallpaperCatalog.decode(fixture(schema: 2)))
        XCTAssertThrowsError(try FeaturedWallpaperCatalog.decode(fixture(preview: "https://example.com/preview.webp")))
    }

    func testOnlyAcceptsThisRepositorysWallpaperReleaseAssets() throws {
        for address in [asset.replacingOccurrences(of: "https:", with: "http:"),
                        asset.replacingOccurrences(of: "yueseqaz", with: "another-owner"),
                        asset.replacingOccurrences(of: "wallpapers-test", with: "latest"),
                        asset.replacingOccurrences(of: "sakura.original.jpg", with: "%2e%2e%2fother.jpg"),
                        asset + "?a=1", asset + "#asset", asset.replacingOccurrences(of: "github.com", with: "github.com.evil.example")] {
            XCTAssertThrowsError(try FeaturedWallpaperCatalog.decode(fixture(download: address)), address)
        }
        XCTAssertTrue(FeaturedWallpaperCatalog.isReleaseCDN(URL(string: "https://release-assets.githubusercontent.com/asset?signature=1")!))
        XCTAssertFalse(FeaturedWallpaperCatalog.isReleaseCDN(URL(string: "https://release-assets.githubusercontent.com.evil.example/asset")!))
    }

    private func fixture(tags: [String] = ["sakura"], bytes: Int = 4096, sha: String = String(repeating: "0", count: 64),
                         schema: Int = 1, download: String? = nil, preview: String? = nil) throws -> Data {
        var wallpaper: [String: Any] = ["id": "sakura", "title": "Sakura Evening", "width": 3840, "height": 2160,
                                        "tags": tags, "bytes": bytes, "sha256": sha, "download": download ?? asset]
        if let preview { wallpaper["preview"] = preview } else {
            wallpaper["preview"] = asset.replacingOccurrences(of: "original.jpg", with: "preview.webp")
        }
        return try JSONSerialization.data(withJSONObject: [
            "schema": schema,
            "tags": [["id": "sakura", "names": ["en": "Sakura", "zh-Hans": "樱花"]]],
            "wallpapers": [wallpaper],
        ])
    }
}
