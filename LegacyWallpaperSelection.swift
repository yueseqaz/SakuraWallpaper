import Foundation

/// Restores only the selections still owned by the retired lock-screen provider.
enum LegacyWallpaperSelection {
    private static let fileManager = FileManager.default
    private static let exchangeDirectory = fileManager.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SakuraWallpaper/LockScreenExchange", isDirectory: true)
    private static let backupURL = exchangeDirectory.appendingPathComponent("wallpaper-store.backup.plist")
    private static let storeURL = fileManager.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")

    private static let retiredProvider = "com.sakura.wallpaper.extension"

    static func restoreIfNeeded() {
        guard fileManager.fileExists(atPath: backupURL.path) else { return }
        do {
            let original = try Data(contentsOf: storeURL)
            let current = try PropertyListSerialization.propertyList(from: original, format: nil)
            let backup = try PropertyListSerialization.propertyList(from: Data(contentsOf: backupURL), format: nil)
            guard let current = current as? [String: Any], let backup = backup as? [String: Any] else { return }

            let result = restore(current, from: backup, fallback: backup["SystemDefault"] as? [String: Any])
            guard result.changed else { return }
            let data = try PropertyListSerialization.data(fromPropertyList: result.value, format: .binary, options: 0)
            // Do not overwrite a newer change from WallpaperAgent or System Settings.
            guard try Data(contentsOf: storeURL) == original else { return }
            try data.write(to: storeURL, options: .atomic)
            restartWallpaperAgent()
        } catch {
            print("SakuraWallpaper: failed to restore the prior wallpaper selection: \(error)")
        }
    }

    static func restore(_ current: [String: Any], from backup: [String: Any], fallback: [String: Any]?)
        -> (value: [String: Any], changed: Bool) {
        var result = current
        var changed = false
        for key in current.keys {
            if ["Desktop", "Idle", "Linked"].contains(key), owns(current[key]) {
                let candidates = key == "Idle" ? [key, "Linked"] : [key, "Linked", "Desktop"]
                if let replacement = [backup, fallback ?? [:]].lazy.compactMap({ entry in
                    candidates.lazy.compactMap { entry[$0] as? [String: Any] }.first { isUsableSelection($0) }
                }).first {
                    result[key] = replacement
                    changed = true
                }
            } else if let child = current[key] as? [String: Any] {
                let restored = restore(child, from: backup[key] as? [String: Any] ?? [:], fallback: fallback)
                if restored.changed {
                    result[key] = restored.value
                    changed = true
                }
            }
        }
        return (result, changed)
    }

    private static func choices(_ selection: Any?) -> [[String: Any]]? {
        let record = selection as? [String: Any]
        let content = record?["Content"] as? [String: Any]
        return content?["Choices"] as? [[String: Any]]
    }

    private static func owns(_ selection: Any?) -> Bool {
        guard let entries = choices(selection), entries.count == 1 else { return false }
        return entries[0]["Provider"] as? String == retiredProvider
    }

    private static func isUsableSelection(_ selection: [String: Any]) -> Bool {
        guard let entries = choices(selection), !entries.isEmpty else { return false }
        return entries.allSatisfy { ($0["Provider"] as? String).map { $0 != retiredProvider } == true }
    }

    private static func restartWallpaperAgent() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["WallpaperAgent"]
        try? process.run()
    }
}
