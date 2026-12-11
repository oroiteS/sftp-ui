import Foundation

/// Persists non-sensitive SFTP UI state (hosts, bookmarks, diff preferences, rate limits) as JSON.
public final class AppStorageStore: Sendable {
    public let fileURL: URL

    /// Creates an `AppStorageStore` targeting a custom URL or the default Application Support path.
    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = Self.defaultStateFileURL()
        }
    }

    /// Computes the default persistence path `~/Library/Application Support/SFTPUI/state.json`.
    public static func defaultStateFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("SFTPUI", isDirectory: true)
            .appendingPathComponent("state.json", isDirectory: false)
    }

    /// Loads persisted application state, returning sensible defaults if no file exists yet.
    public func load() -> PersistedAppState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return PersistedAppState()
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            return try decoder.decode(PersistedAppState.self, from: data)
        } catch {
            return PersistedAppState()
        }
    }

    /// Atomically writes non-sensitive application state to disk, creating parent directories if needed.
    public func save(_ state: PersistedAppState) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: fileURL, options: .atomic)
    }
}
