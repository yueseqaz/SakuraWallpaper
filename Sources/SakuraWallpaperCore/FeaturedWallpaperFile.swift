import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum FeaturedWallpaperFile {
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
            case .unsupported: return "featured.unsupportedFile"
            case .oversized: return "featured.fileTooLarge"
            case .cannotSave: return "featured.cannotSave"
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

    static func integrityMatches(_ file: URL, bytes: Int64, sha256: String) -> Bool {
        guard !Task.isCancelled,
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, Int64(values.fileSize ?? 0) == bytes,
              let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        var hash = SHA256()
        do {
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                if Task.isCancelled { return false }
                hash.update(data: data)
            }
        } catch { return false }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == sha256
    }

    static func copy(_ source: URL, named filename: String, in folder: URL,
                     integrity: (bytes: Int64, sha256: String)? = nil) async -> Result<URL, Failure> {
        let files = FileManager.default
        let stagingFolder = files.temporaryDirectory.appendingPathComponent("SakuraWallpaper-featured-\(UUID())", isDirectory: true)
        do {
            try files.createDirectory(at: stagingFolder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: stagingFolder) }
            let staging = stagingFolder.appendingPathComponent(filename)
            try files.copyItem(at: source, to: staging)
            return await save(staging, named: filename, in: folder, integrity: integrity)
        } catch { return .failure(.cannotSave) }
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
