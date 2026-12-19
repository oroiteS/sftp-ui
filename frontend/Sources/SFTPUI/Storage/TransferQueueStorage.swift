import Foundation

/// Keeps resumable work separate from preferences and process-local connection handles.
public struct TransferQueueStorage: Sendable {
    public let fileURL: URL
    public var checkpointDirectory: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("transfer-checkpoints", isDirectory: true)
    }

    /// Accepts a private queue file for tests or a custom application support directory.
    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Atomically replaces the unfinished queue, omitting transient diagnostic messages.
    public func save(_ items: [TransferItemViewModel]) throws {
        let pending = items.filter { !$0.state.isTerminal || $0.state == .failed }.map { item in
            var row = item
            row.connectionId = ""
            row.speedBytesPerSec = 0
            row.error = nil
            row.errorKey = nil
            return row
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(pending).write(to: fileURL, options: .atomic)
    }

    /// Namespace old IDs so a new process can safely reuse its batch and item counters.
    public func load() throws -> [TransferItemViewModel] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let rows = try JSONDecoder().decode([TransferItemViewModel].self, from: Data(contentsOf: fileURL))
        return rows.filter { !$0.state.isTerminal || $0.state == .failed }.map { item in
            var row = item
            row.id = "restored-\(UUID().uuidString)"
            row.state = .paused
            row.isRestoredFromDisk = true
            return row
        }
    }
}
