import Foundation

struct OnlineWallpaperSite: Identifiable, Equatable {
    let id: String
    let name: String
    let home: URL

    static let hao = Self(id: "haowallpaper", name: "哲风壁纸", home: URL(string: "https://haowallpaper.com/")!)

    /// An empty scheme is shorthand for HTTPS. Keep paths and query strings for gallery links.
    static func userSite(_ input: String) -> Self? {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !input.contains("\\"),
              input.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { return nil }
        let hasScheme = input.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://", options: .regularExpression) != nil
        let address = hasScheme ? input : "https://" + input
        guard var parts = URLComponents(string: address), let url = parts.url, isSecureWebURL(url),
              let host = url.host?.lowercased(), !host.hasSuffix(".") else { return nil }
        parts.scheme = "https"
        parts.host = parts.host?.lowercased()
        if parts.port == 443 { parts.port = nil }
        if parts.path.isEmpty { parts.path = "/" }
        guard let home = parts.url else { return nil }
        let label = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return Self(id: home.absoluteString, name: label, home: home)
    }

    func allowsPage(_ url: URL?) -> Bool {
        guard let url, Self.isSecureWebURL(url), let host = url.host?.lowercased(),
              let homeHost = home.host?.lowercased(), (url.port ?? 443) == (home.port ?? 443) else { return false }
        let domain = homeHost.hasPrefix("www.") ? String(homeHost.dropFirst(4)) : homeHost
        return host == domain || host.hasSuffix("." + domain)
    }

    /// WebKit can transfer a site's own blob or a secure CDN response. Foreign HTML is not shown.
    func allowsDownload(_ url: URL?) -> Bool {
        guard let url else { return false }
        if url.scheme?.lowercased() == "blob" {
            return allowsPage(URL(string: String(url.absoluteString.dropFirst("blob:".count))))
        }
        return Self.isSecureWebURL(url) && (allowsPage(url) || (url.port ?? 443) == 443)
    }

    static func isSecureWebURL(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host, !host.isEmpty,
              url.port.map({ (1...65535).contains($0) }) ?? true else { return false }
        return true
    }
}
