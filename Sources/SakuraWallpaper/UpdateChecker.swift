import AppKit
import Foundation
import SwiftUI

final class UpdateChecker: ObservableObject {
    struct AvailableUpdate: Equatable, Identifiable {
        let version: String
        let tagName: String
        let name: String
        let notes: String
        let htmlURL: URL
        let dmgURL: URL?
        var id: String { tagName }
    }

    static let shared = UpdateChecker()

    @Published private(set) var availableUpdate: AvailableUpdate?
    @Published private(set) var isChecking = false
    @Published private(set) var isDownloading = false
    @Published private(set) var downloadProgress: Double = 0

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL
            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }
        let tagName: String
        let name: String?
        let body: String?
        let htmlURL: URL
        let assets: [Asset]?
        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case htmlURL = "html_url"
            case assets
        }
    }

    private enum UpdateError: Error { case invalidResponse }

    private let endpoint = URL(string: "https://api.github.com/repos/yueseqaz/SakuraWallpaper/releases/latest")!
    private var checkTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var hasScheduledSilentCheck = false

    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.3"
    }

    func scheduleSilentCheck() {
        guard !hasScheduledSilentCheck else { return }
        hasScheduledSilentCheck = true
        checkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.performCheck(userInitiated: false, window: nil)
        }
    }

    func check(from window: NSWindow?) {
        checkTask?.cancel()
        checkTask = Task { @MainActor [weak self] in
            await self?.performCheck(userInitiated: true, window: window)
        }
    }

    @MainActor
    private func performCheck(userInitiated: Bool, window: NSWindow?) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let version = currentVersion
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("SakuraWallpaper", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                throw UpdateError.invalidResponse
            }
            let release = try JSONDecoder().decode(Release.self, from: data)
            guard !release.tagName.isEmpty else { throw UpdateError.invalidResponse }
            let latestVersion = release.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            let dmgURL = release.assets?.first(where: { $0.name.lowercased().hasSuffix(".dmg") })?.browserDownloadURL
            if Self.isNewer(latestVersion, than: version) {
                let update = AvailableUpdate(version: latestVersion, tagName: release.tagName,
                                             name: release.name ?? release.tagName,
                                             notes: release.body ?? "", htmlURL: release.htmlURL, dmgURL: dmgURL)
                availableUpdate = update
                if userInitiated { presentAvailable(update, current: version, dmgURL: dmgURL, from: window) }
            } else {
                availableUpdate = nil
                if userInitiated {
                    Self.presentAlert(title: "update.upToDate".localized,
                                      message: "update.upToDate.message".localized(version), from: window)
                }
            }
        } catch is CancellationError {
            // Cancelled while closing.
        } catch {
            if userInitiated {
                Self.presentAlert(title: "update.failed".localized,
                                  message: "update.failed.message".localized, from: window)
            }
        }
    }

    @MainActor
    private func presentAvailable(_ update: AvailableUpdate, current: String, dmgURL: URL?, from window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "update.available".localized
        let notes = Self.notesPreview(update.notes)
        var message = "update.available.message".localized(current, update.version)
        if !notes.isEmpty { message += "\n\n" + notes }
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "update.download".localized)
        alert.addButton(withTitle: "update.openRelease".localized)
        alert.addButton(withTitle: "alert.cancel".localized)
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .alertFirstButtonReturn {
                if let dmgURL {
                    self?.downloadAndOpen(update, dmgURL: dmgURL, from: window)
                } else {
                    NSWorkspace.shared.open(update.htmlURL)
                }
            } else if response == .alertSecondButtonReturn {
                NSWorkspace.shared.open(update.htmlURL)
            }
        }
        if let window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    func downloadAndOpen(_ update: AvailableUpdate? = nil, from window: NSWindow? = nil) {
        guard let target = update ?? availableUpdate else { return }
        guard let dmgURL = target.dmgURL else {
            NSWorkspace.shared.open(target.htmlURL)
            return
        }
        downloadAndOpen(target, dmgURL: dmgURL, from: window)
    }

    private func downloadAndOpen(_ update: AvailableUpdate, dmgURL: URL, from window: NSWindow?) {
        guard !isDownloading else { return }
        isDownloading = true
        downloadProgress = 0
        downloadTask?.cancel()
        downloadTask = Task { @MainActor [weak self] in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.timeoutIntervalForRequest = 120
            configuration.timeoutIntervalForResource = 3600
            configuration.waitsForConnectivity = true
            let delegate = UpdateDownloadDelegate { [weak self] written, expected in
                Task { @MainActor in
                    guard let self, self.isDownloading else { return }
                    self.downloadProgress = expected > 0 ? min(1, Double(written) / Double(expected)) : 0
                }
            }
            let session = URLSession(configuration: configuration)
            var request = URLRequest(url: dmgURL)
            request.timeoutInterval = 1800
            do {
                let (file, response) = try await session.download(for: request, delegate: delegate)
                session.finishTasksAndInvalidate()
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw UpdateError.invalidResponse
                }
                let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                    ?? FileManager.default.temporaryDirectory
                let destination = downloads.appendingPathComponent("SakuraWallpaper-\(update.version).dmg")
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: file, to: destination)
                self?.isDownloading = false
                self?.downloadProgress = 1
                NSWorkspace.shared.open(destination)
            } catch {
                session.invalidateAndCancel()
                self?.isDownloading = false
                self?.downloadProgress = 0
                if !Task.isCancelled {
                    Self.presentAlert(title: "update.downloadFailed".localized,
                                      message: "update.downloadFailed.message".localized, from: window)
                }
            }
        }
    }

    private static func notesPreview(_ notes: String) -> String {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 1200 else { return trimmed }
        return String(trimmed.prefix(1200)) + "…"
    }

    @MainActor
    private static func presentAlert(title: String, message: String, from window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "alert.ok".localized)
        if let window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private static func isNewer(_ candidate: String, than current: String) -> Bool {
        func components(_ value: String) -> [Int] {
            value.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                .split(separator: ".")
                .map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let lhs = components(candidate)
        let rhs = components(current)
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        return false
    }
}

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void

    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The async download API owns the completed temporary file.
    }
}
