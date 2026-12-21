import CoreGraphics
import Darwin
import Foundation

/// Loads libwebp at runtime (bundled into Frameworks when available) so encoding
/// stays optional and never blocks builds where the library is unavailable.
enum WebPEncoder {
    private typealias EncodeRGBA = @convention(c) (UnsafePointer<UInt8>, Int32, Int32, Int32, Float,
                                                  UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?) -> Int
    private typealias FreeBuffer = @convention(c) (UnsafeMutableRawPointer?) -> Void

    private struct Library {
        let encode: EncodeRGBA
        let free: FreeBuffer
    }

    private static let library: Library? = {
        var paths: [String] = []
        if let frameworks = Bundle.main.privateFrameworksURL {
            paths.append(frameworks.appendingPathComponent("libwebp.7.dylib").path)
        }
        paths.append(contentsOf: [
            "/opt/homebrew/lib/libwebp.7.dylib",
            "/usr/local/lib/libwebp.7.dylib",
            "@rpath/libwebp.7.dylib",
        ])
        for path in paths {
            guard let handle = dlopen(path, RTLD_NOW) else { continue }
            guard let encodeSymbol = dlsym(handle, "WebPEncodeRGBA"),
                  let freeSymbol = dlsym(handle, "WebPFree") else {
                dlclose(handle)
                continue
            }
            return Library(encode: unsafeBitCast(encodeSymbol, to: EncodeRGBA.self),
                           free: unsafeBitCast(freeSymbol, to: FreeBuffer.self))
        }
        return nil
    }()

    static var isAvailable: Bool { library != nil }

    static func encode(_ image: CGImage, quality: Float = 85) -> Data? {
        guard let library else { return nil }
        let width = image.width, height = image.height
        guard width > 0, height > 0, width <= 16_384, height <= 16_384,
              width * height <= 100_000_000 else { return nil }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                          space: colorSpace, bitmapInfo: bitmapInfo) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var output: UnsafeMutablePointer<UInt8>?
        let size = pixels.withUnsafeBufferPointer { buffer in
            library.encode(buffer.baseAddress!, Int32(width), Int32(height), Int32(bytesPerRow), quality, &output)
        }
        guard size > 0, let output else { return nil }
        defer { library.free(output) }
        return Data(bytes: output, count: size)
    }
}
