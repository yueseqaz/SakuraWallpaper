import XCTest
@testable import SakuraWallpaperCore

final class OnlineWallpaperSiteTests: XCTestCase {
    func testNormalizesHTTPSAndKeepsGalleryPath() throws {
        let site = try XCTUnwrap(OnlineWallpaperSite.userSite("  HTTPS://WWW.Example.com:443/gallery?page=2  "))
        XCTAssertEqual(site.home.absoluteString, "https://www.example.com/gallery?page=2")
        XCTAssertEqual(site.name, "example.com")
        XCTAssertEqual(OnlineWallpaperSite.userSite("example.com"), OnlineWallpaperSite.userSite("https://example.com/"))
    }

    func testRejectsNonHTTPSAndCredentials() {
        for address in ["", "https://", "http://example.com", "file:///tmp/example", "javascript:alert(1)",
                        "https://user@example.com", "https://example.com:65536", "example .com"] {
            XCTAssertNil(OnlineWallpaperSite.userSite(address), address)
        }
    }

    func testCustomSitesPersistInOrderWithoutAddingTheBuiltInSiteTwice() throws {
        let suite = "SakuraWallpaperTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = try XCTUnwrap(OnlineWallpaperSite.userSite("one.example/gallery"))
        let second = try XCTUnwrap(OnlineWallpaperSite.userSite("two.example"))
        let settings = SettingsManager(defaults: defaults)
        settings.customOnlineWallpaperSites = [.hao, first, second, first]
        XCTAssertEqual(SettingsManager(defaults: defaults).customOnlineWallpaperSites, [first, second])
        settings.customOnlineWallpaperSites = [second]
        XCTAssertEqual(SettingsManager(defaults: defaults).customOnlineWallpaperSites, [second])
    }

    func testPageScopeAndCDNDownloadsAreSeparate() throws {
        let site = try XCTUnwrap(OnlineWallpaperSite.userSite("https://www.example.com"))
        XCTAssertTrue(site.allowsPage(URL(string: "https://example.com/gallery")))
        XCTAssertTrue(site.allowsPage(URL(string: "https://images.example.com")))
        XCTAssertFalse(site.allowsPage(URL(string: "https://example.com.invalid")))
        XCTAssertFalse(site.allowsPage(URL(string: "https://cdn.example.net/media.jpg")))
        XCTAssertTrue(site.allowsDownload(URL(string: "https://cdn.example.net/media.jpg")))
        XCTAssertTrue(site.allowsDownload(URL(string: "blob:https://www.example.com/123")))
        XCTAssertFalse(site.allowsDownload(URL(string: "blob:https://others.example.net/123")))
        XCTAssertFalse(site.allowsDownload(URL(string: "http://cdn.example.net/media.jpg")))
        XCTAssertFalse(site.allowsDownload(URL(string: "file:///tmp/example.jpg")))
    }
}
