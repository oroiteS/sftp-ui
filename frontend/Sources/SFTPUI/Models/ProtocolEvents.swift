import Foundation

/// Event payload for `ssh.hostKeyPrompt`.
public struct HostKeyPromptEvent: Codable, Sendable, Equatable, Identifiable {
    public var promptId: String
    public var hostName: String
    public var keyType: String
    public var fingerprint: String
    public var mismatch: Bool

    /// Identifiable conformance using `promptId`.
    public var id: String { promptId }

    /// Creates a `HostKeyPromptEvent`.
    public init(
        promptId: String,
        hostName: String,
        keyType: String,
        fingerprint: String,
        mismatch: Bool
    ) {
        self.promptId = promptId
        self.hostName = hostName
        self.keyType = keyType
        self.fingerprint = fingerprint
        self.mismatch = mismatch
    }
}

/// Event payload for `transfer.stateChanged`.
public struct TransferStateChangedEvent: Codable, Sendable, Equatable {
    public var batchId: String
    public var itemId: String
    public var direction: TransferDirection
    public var localPath: String
    public var remotePath: String
    public var state: TransferItemState
    public var totalBytes: Int64
    public var transferredBytes: Int64
    public var error: String?
    public var errorKey: String?

    /// Creates a `TransferStateChangedEvent`.
    public init(
        batchId: String,
        itemId: String,
        direction: TransferDirection,
        localPath: String,
        remotePath: String,
        state: TransferItemState,
        totalBytes: Int64,
        transferredBytes: Int64,
        error: String? = nil,
        errorKey: String? = nil
    ) {
        self.batchId = batchId
        self.itemId = itemId
        self.direction = direction
        self.localPath = localPath
        self.remotePath = remotePath
        self.state = state
        self.totalBytes = totalBytes
        self.transferredBytes = transferredBytes
        self.error = error
        self.errorKey = errorKey
    }
}

/// Event payload for `transfer.progress`.
public struct TransferProgressEvent: Codable, Sendable, Equatable {
    public var batchId: String
    public var itemId: String
    public var transferredBytes: Int64
    public var totalBytes: Int64
    public var speedBytesPerSec: Int64

    /// Creates a `TransferProgressEvent`.
    public init(
        batchId: String,
        itemId: String,
        transferredBytes: Int64,
        totalBytes: Int64,
        speedBytesPerSec: Int64
    ) {
        self.batchId = batchId
        self.itemId = itemId
        self.transferredBytes = transferredBytes
        self.totalBytes = totalBytes
        self.speedBytesPerSec = speedBytesPerSec
    }
}

/// Event payload for `transfer.conflict`.
public struct TransferConflictEvent: Codable, Sendable, Equatable, Identifiable {
    public var conflictId: String
    public var batchId: String
    public var itemId: String
    public var direction: TransferDirection
    public var source: TransferFileMeta
    public var target: TransferFileMeta

    /// Identifiable conformance using `conflictId`.
    public var id: String { conflictId }

    /// Creates a `TransferConflictEvent`.
    public init(
        conflictId: String,
        batchId: String,
        itemId: String,
        direction: TransferDirection,
        source: TransferFileMeta,
        target: TransferFileMeta
    ) {
        self.conflictId = conflictId
        self.batchId = batchId
        self.itemId = itemId
        self.direction = direction
        self.source = source
        self.target = target
    }
}

/// Event payload for `diff.progress`.
public struct DiffProgressEvent: Codable, Sendable, Equatable {
    public var scanId: String
    public var scannedLocal: Int
    public var scannedRemote: Int
    public var currentPath: String

    /// Creates a `DiffProgressEvent`.
    public init(scanId: String, scannedLocal: Int, scannedRemote: Int, currentPath: String) {
        self.scanId = scanId
        self.scannedLocal = scannedLocal
        self.scannedRemote = scannedRemote
        self.currentPath = currentPath
    }
}

/// Lifecycle state reported by `connection.stateChanged`.
public enum ConnectionLifecycleState: String, Codable, Sendable {
    case connected = "connected"
    case disconnected = "disconnected"
    case reconnecting = "reconnecting"
}

/// Event payload for `connection.stateChanged`.
public struct ConnectionStateChangedEvent: Codable, Sendable, Equatable {
    public var connectionId: String
    public var state: ConnectionLifecycleState
    public var reason: String?

    /// Creates a `ConnectionStateChangedEvent`.
    public init(connectionId: String, state: ConnectionLifecycleState, reason: String? = nil) {
        self.connectionId = connectionId
        self.state = state
        self.reason = reason
    }
}

/// Typed asynchronous notification emitted by `sftp-core`.
public enum CoreEvent: Sendable, Equatable {
    case sshHostKeyPrompt(HostKeyPromptEvent)
    case transferStateChanged(TransferStateChangedEvent)
    case transferProgress(TransferProgressEvent)
    case transferConflict(TransferConflictEvent)
    case diffProgress(DiffProgressEvent)
    case connectionStateChanged(ConnectionStateChangedEvent)

    /// Parses a JSON-RPC notification method name and raw JSON params object into a `CoreEvent`.
    public static func decode(method: String, paramsData: Data, decoder: JSONDecoder = JSONDecoder()) throws -> CoreEvent? {
        switch method {
        case "ssh.hostKeyPrompt":
            return .sshHostKeyPrompt(try decoder.decode(HostKeyPromptEvent.self, from: paramsData))
        case "transfer.stateChanged":
            return .transferStateChanged(try decoder.decode(TransferStateChangedEvent.self, from: paramsData))
        case "transfer.progress":
            return .transferProgress(try decoder.decode(TransferProgressEvent.self, from: paramsData))
        case "transfer.conflict":
            return .transferConflict(try decoder.decode(TransferConflictEvent.self, from: paramsData))
        case "diff.progress":
            return .diffProgress(try decoder.decode(DiffProgressEvent.self, from: paramsData))
        case "connection.stateChanged":
            return .connectionStateChanged(try decoder.decode(ConnectionStateChangedEvent.self, from: paramsData))
        default:
            return nil
        }
    }
}
