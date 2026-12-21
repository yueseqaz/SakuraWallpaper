import CryptoKit
import XCTest
@testable import SakuraWallpaperCore

final class FeaturedWallpaperFileTests: XCTestCase {
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII=")!

    func testFilenameUsesMIMEAndSanitizesSuggestedName() {
        XCTAssertEqual(FeaturedWallpaperFile.filename("photo", mimeType: "image/jpeg"), "photo.jpg")
        XCTAssertEqual(FeaturedWallpaperFile.filename("../a:b.png", mimeType: "image/png"), "ab.png")
        XCTAssertEqual(FeaturedWallpaperFile.filename("clip.mov", mimeType: nil), "clip.mov")
        XCTAssertNil(FeaturedWallpaperFile.filename("page", mimeType: "text/html"))
        XCTAssertNil(FeaturedWallpaperFile.filename("file.exe", mimeType: nil))
    }

    func testSaveValidatesChecksumAndDeduplicatesNames() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FeaturedWallpaperFileTests-\(UUID().uuidString)", isDirectory: true)
        let stagingFolder = root.appendingPathComponent("staging", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sha = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()

        let first = stagingFolder.appendingPathComponent("first.png")
        try png.write(to: first)
        let saved = await FeaturedWallpaperFile.save(first, named: "wall.png", in: destination,
                                                    integrity: (Int64(png.count), sha))
        let firstURL = try saved.get()
        XCTAssertEqual(firstURL.lastPathComponent, "wall.png")
        XCTAssertEqual(try Data(contentsOf: firstURL), png)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))

        let second = stagingFolder.appendingPathComponent("second.png")
        try png.write(to: second)
        let duplicate = await FeaturedWallpaperFile.save(second, named: "wall.png", in: destination,
                                                         integrity: (Int64(png.count), sha))
        XCTAssertEqual(try duplicate.get().lastPathComponent, "wall (2).png")

        let bad = stagingFolder.appendingPathComponent("bad.png")
        try png.write(to: bad)
        let rejected = await FeaturedWallpaperFile.save(bad, named: "bad.png", in: destination,
                                                       integrity: (Int64(png.count), String(repeating: "0", count: 64)))
        XCTAssertThrowsError(try rejected.get())
    }

    func testCopyLeavesSourceInPlace() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FeaturedWallpaperFileCopyTests-\(UUID().uuidString)", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sha = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        let cached = root.appendingPathComponent("cached.png")
        try png.write(to: cached)

        let copied = await FeaturedWallpaperFile.copy(cached, named: "wallpaper.png", in: destination,
                                                      integrity: (Int64(png.count), sha))
        XCTAssertEqual(try copied.get().lastPathComponent, "wallpaper.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cached.path))
    }
}
