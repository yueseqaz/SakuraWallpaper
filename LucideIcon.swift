import AppKit

// Lucide 0.468.0 icons, bundled as vector PDFs for AppKit.
enum LucideIcon: String, CaseIterable {
    case flower
    case heart
    case link = "link-2"
    case shuffle
    case laptop
    case monitor
    case image
    case expand = "maximize"
    case previous = "skip-back"
    case next = "skip-forward"
    case pause
    case play
    case repeatIcon = "repeat"
    case sliders = "sliders-horizontal"
    case close = "x"
    case chevronDown = "chevron-down"
    case list
    case plus
    case globe
    case arrowLeft = "arrow-left"
    case refresh = "refresh-cw"
    case download

    private static let images: [Self: NSImage] = {
        var images: [Self: NSImage] = [:]
        for icon in allCases {
            guard let url = Bundle.main.url(forResource: icon.rawValue, withExtension: "pdf", subdirectory: "Lucide"),
                  let image = NSImage(contentsOf: url) else { continue }
            image.isTemplate = true
            images[icon] = image
        }
        return images
    }()

    func image(at size: CGFloat, accessibilityDescription: String? = nil) -> NSImage? {
        guard let image = Self.images[self]?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: size, height: size)
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}
