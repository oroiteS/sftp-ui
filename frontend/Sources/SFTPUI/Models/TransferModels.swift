import Foundation

/// Presentation model for a single item in the transfer queue drawer.
public struct TransferItemViewModel: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var batchId: String
    public var itemId: String
    public var connectionId: String
    public var hostKey: String?
    public var hostDisplayName: String?
    public var defaultConflictPolicy: ConflictPolicy
    public var isRestoredFromDisk: Bool
    public var direction: TransferDirection
    public var localPath: String
    public var remotePath: String
    public var isDir: Bool
    public var state: TransferItemState
    public var transferredBytes: Int64
    public var totalBytes: Int64
    public var speedBytesPerSec: Int64
    public var error: String?
    public var errorKey: String?
    public var createdAt: Date

    /// Creates a `TransferItemViewModel`.
    public init(
        batchId: String,
        itemId: String,
        connectionId: String = "",
        direction: TransferDirection,
        localPath: String,
        remotePath: String,
        isDir: Bool = false,
        state: TransferItemState = .queued,
        transferredBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        speedBytesPerSec: Int64 = 0,
        error: String? = nil,
        errorKey: String? = nil,
        createdAt: Date = Date(),
        hostKey: String? = nil,
        hostDisplayName: String? = nil,
        defaultConflictPolicy: ConflictPolicy = .ask,
        isRestoredFromDisk: Bool = false
    ) {
        self.id = "\(batchId)::\(itemId)"
        self.batchId = batchId
        self.itemId = itemId
        self.connectionId = connectionId
        self.direction = direction
        self.localPath = localPath
        self.remotePath = remotePath
        self.isDir = isDir
        self.state = state
        self.transferredBytes = transferredBytes
        self.totalBytes = totalBytes
        self.speedBytesPerSec = speedBytesPerSec
        self.error = error
        self.errorKey = errorKey
        self.createdAt = createdAt
        self.hostKey = hostKey
        self.hostDisplayName = hostDisplayName
        self.defaultConflictPolicy = defaultConflictPolicy
        self.isRestoredFromDisk = isRestoredFromDisk
    }

    /// Display file name extracted from the source path.
    public var fileName: String {
        let source = direction == .upload ? localPath : remotePath
        return URL(fileURLWithPath: source).lastPathComponent
    }

    /// Normalized progress value in `[0.0, 1.0]`.
    public var progress: Double {
        if state == .completed { return 1.0 }
        guard totalBytes > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(transferredBytes) / Double(totalBytes)))
    }

    /// Estimated remaining seconds based on live speed, or `nil` when indeterminate.
    public var estimatedRemainingSeconds: TimeInterval? {
        guard state == .running, speedBytesPerSec > 0, totalBytes > transferredBytes else {
            return nil
        }
        return TimeInterval(totalBytes - transferredBytes) / TimeInterval(speedBytesPerSec)
    }
}

/// Shared human-readable formatting helpers for bytes, speeds, durations, and dates.
public enum ByteFormatting {
    /// Formats a byte count into a compact human-readable string (e.g. `1.4 MB`).
    public static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    /// Formats a transfer rate in bytes per second (e.g. `2.5 MB/s` or `Unlimited`).
    public static func formatSpeed(_ bytesPerSec: Int64, zeroLabel: String = "0 B/s") -> String {
        guard bytesPerSec > 0 else { return zeroLabel }
        return "\(formatBytes(bytesPerSec))/s"
    }

    /// Formats an estimated remaining duration into a concise string (e.g. `1m 12s`).
    public static func formatETA(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--" }
        let rounded = Int(seconds.rounded())
        if rounded < 60 {
            return "\(rounded)s"
        }
        let mins = rounded / 60
        let secs = rounded % 60
        if mins < 60 {
            return "\(mins)m \(secs)s"
        }
        let hours = mins / 60
        return "\(hours)h \(mins % 60)m"
    }

    /// Formats a Unix timestamp (seconds) into a compact tabular date string.
    public static func formatTimestamp(_ unixSeconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
        return date.formatted(
            .dateTime
                .year()
                .month(.twoDigits)
                .day(.twoDigits)
                .hour(.twoDigits(amPM: .omitted))
                .minute(.twoDigits)
        )
    }

    /// Formats a POSIX permission bitmask into a 4-digit octal string (e.g. `0755`).
    public static func formatOctalMode(_ mode: UInt32) -> String {
        String(format: "%04o", mode & 0o7777)
    }
}
