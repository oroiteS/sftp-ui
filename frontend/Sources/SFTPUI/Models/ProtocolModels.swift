import Foundation

/// Empty JSON object `{}` used for parameterless JSON-RPC requests.
public struct EmptyParams: Codable, Sendable, Equatable {
    /// Creates an empty parameter struct.
    public init() {}
}

/// Generic `{ "ok": true }` acknowledgment result.
public struct OKResult: Codable, Sendable, Equatable {
    public var ok: Bool

    /// Creates an acknowledgment result.
    public init(ok: Bool = true) {
        self.ok = ok
    }
}

/// Shared representation of a local or remote filesystem entry.
public struct FileEntry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    public var path: String
    public var isDir: Bool
    public var isSymlink: Bool
    public var linkTarget: String?
    public var size: Int64
    public var modTime: Int64
    public var mode: UInt32
    public var modeString: String

    /// Unique identifier derived from the entry's full path.
    public var id: String { path }

    /// Creates a `FileEntry` matching the `docs/protocol.md` schema.
    public init(
        name: String,
        path: String,
        isDir: Bool,
        isSymlink: Bool = false,
        linkTarget: String? = nil,
        size: Int64,
        modTime: Int64,
        mode: UInt32,
        modeString: String
    ) {
        self.name = name
        self.path = path
        self.isDir = isDir
        self.isSymlink = isSymlink
        self.linkTarget = linkTarget
        self.size = size
        self.modTime = modTime
        self.mode = mode
        self.modeString = modeString
    }

    /// Returns whether this entry is a Unix hidden file or folder.
    public var isHidden: Bool {
        name.hasPrefix(".")
    }

    /// Returns the modification timestamp as a Foundation `Date`.
    public var modDate: Date {
        Date(timeIntervalSince1970: TimeInterval(modTime))
    }
}

/// Parsed `~/.ssh/config` host entry and resolved `ssh -G` alias payload.
public struct SSHConfigHost: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var alias: String
    public var hostName: String
    public var user: String?
    public var port: Int
    public var identityFiles: [String]?
    public var proxyJump: String?
    public var proxyCommand: String?
    public var sourceFile: String?
    public var forwardAgent: Bool?
    public var identitiesOnly: Bool?

    /// Unique identifier based on the SSH config alias.
    public var id: String { alias }

    /// Creates an `SSHConfigHost` entry.
    public init(
        alias: String,
        hostName: String,
        user: String? = nil,
        port: Int = 22,
        identityFiles: [String]? = nil,
        proxyJump: String? = nil,
        proxyCommand: String? = nil,
        sourceFile: String? = nil,
        forwardAgent: Bool? = nil,
        identitiesOnly: Bool? = nil
    ) {
        self.alias = alias
        self.hostName = hostName
        self.user = user
        self.port = port
        self.identityFiles = identityFiles
        self.proxyJump = proxyJump
        self.proxyCommand = proxyCommand
        self.sourceFile = sourceFile
        self.forwardAgent = forwardAgent
        self.identitiesOnly = identitiesOnly
    }
}

/// Metadata snapshot of a source or target file in conflicts and directory diffs.
public struct TransferFileMeta: Codable, Sendable, Equatable, Hashable {
    public var path: String
    public var size: Int64
    public var modTime: Int64
    public var isDir: Bool

    /// Creates a `TransferFileMeta` snapshot.
    public init(path: String, size: Int64, modTime: Int64, isDir: Bool) {
        self.path = path
        self.size = size
        self.modTime = modTime
        self.isDir = isDir
    }

    /// Returns the modification time as a `Date`.
    public var modDate: Date {
        Date(timeIntervalSince1970: TimeInterval(modTime))
    }
}

/// Exact directory diff classification strings defined in `docs/protocol.md`.
public enum DiffStatus: String, Codable, Sendable, CaseIterable, Identifiable {
    case localOnly = "local_only"
    case remoteOnly = "remote_only"
    case localNewer = "local_newer"
    case remoteNewer = "remote_newer"
    case sizeMismatch = "size_mismatch"
    case same = "same"

    /// Identifiable conformance using the raw status value.
    public var id: String { rawValue }

    /// Human-readable short badge label for the diff status.
    public var displayLabel: String {
        switch self {
        case .localOnly: return "Local Only"
        case .remoteOnly: return "Remote Only"
        case .localNewer: return "Local Newer"
        case .remoteNewer: return "Remote Newer"
        case .sizeMismatch: return "Size Mismatch"
        case .same: return "Identical"
        }
    }
}

/// Individual file or directory diff result item.
public struct DiffItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var relativePath: String
    public var isDir: Bool
    public var status: DiffStatus
    public var localMeta: TransferFileMeta?
    public var remoteMeta: TransferFileMeta?

    /// Unique identifier derived from the relative path.
    public var id: String { relativePath }

    /// Creates a `DiffItem`.
    public init(
        relativePath: String,
        isDir: Bool,
        status: DiffStatus,
        localMeta: TransferFileMeta? = nil,
        remoteMeta: TransferFileMeta? = nil
    ) {
        self.relativePath = relativePath
        self.isDir = isDir
        self.status = status
        self.localMeta = localMeta
        self.remoteMeta = remoteMeta
    }
}

/// Aggregate counters returned by `diff.compare`.
public struct DiffSummary: Codable, Sendable, Equatable {
    public var totalCount: Int
    public var localOnlyCount: Int
    public var remoteOnlyCount: Int
    public var localNewerCount: Int
    public var remoteNewerCount: Int
    public var sizeMismatchCount: Int
    public var sameCount: Int

    /// Creates a `DiffSummary`.
    public init(
        totalCount: Int = 0,
        localOnlyCount: Int = 0,
        remoteOnlyCount: Int = 0,
        localNewerCount: Int = 0,
        remoteNewerCount: Int = 0,
        sizeMismatchCount: Int = 0,
        sameCount: Int = 0
    ) {
        self.totalCount = totalCount
        self.localOnlyCount = localOnlyCount
        self.remoteOnlyCount = remoteOnlyCount
        self.localNewerCount = localNewerCount
        self.remoteNewerCount = remoteNewerCount
        self.sizeMismatchCount = sizeMismatchCount
        self.sameCount = sameCount
    }
}

// MARK: - System RPC

/// Response payload for `system.ping`.
public struct SystemPingResult: Codable, Sendable, Equatable {
    public var version: String
    public var protocolVersion: String
    public var pid: Int

    /// Creates a `SystemPingResult`.
    public init(version: String, protocolVersion: String, pid: Int) {
        self.version = version
        self.protocolVersion = protocolVersion
        self.pid = pid
    }
}

/// Request payload for `system.cancel`.
public struct SystemCancelParams: Codable, Sendable, Equatable {
    public var requestId: String

    /// Creates a `SystemCancelParams`.
    public init(requestId: String) {
        self.requestId = requestId
    }
}

/// Response payload for `system.cancel`.
public struct SystemCancelResult: Codable, Sendable, Equatable {
    public var cancelled: Bool

    /// Creates a `SystemCancelResult`.
    public init(cancelled: Bool) {
        self.cancelled = cancelled
    }
}

// MARK: - SSH RPC

/// Supported SSH authentication strategies in `ssh.connect`.
public enum SSHAuthType: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto = "auto"
    case agent = "agent"
    case key = "key"
    case password = "password"

    /// Identifiable conformance.
    public var id: String { rawValue }

    /// Display name for UI pickers.
    public var displayName: String {
        switch self {
        case .auto: return "Auto (Agent -> Key -> Password)"
        case .agent: return "SSH Agent"
        case .key: return "Private Key"
        case .password: return "Password"
        }
    }
}

/// Response payload for `ssh.listConfigHosts`.
public struct SSHListConfigHostsResult: Codable, Sendable, Equatable {
    public var hosts: [SSHConfigHost]

    /// Creates an `SSHListConfigHostsResult`.
    public init(hosts: [SSHConfigHost]) {
        self.hosts = hosts
    }
}

/// Request payload for `ssh.resolveAlias`.
public struct SSHResolveAliasParams: Codable, Sendable, Equatable {
    public var alias: String

    /// Creates an `SSHResolveAliasParams`.
    public init(alias: String) {
        self.alias = alias
    }
}

/// Request payload for `ssh.connect`.
public struct SSHConnectParams: Codable, Sendable, Equatable {
    public var hostKey: String
    public var alias: String
    public var hostName: String
    public var port: Int
    public var user: String
    public var authType: SSHAuthType
    public var password: String
    public var keyPath: String
    public var passphrase: String
    public var proxyJump: String
    public var proxyCommand: String
    public var forceNew: Bool
    public var trustUnknownHost: Bool

    /// Creates an `SSHConnectParams` payload.
    public init(
        hostKey: String,
        alias: String = "",
        hostName: String = "",
        port: Int = 22,
        user: String = "",
        authType: SSHAuthType = .auto,
        password: String = "",
        keyPath: String = "",
        passphrase: String = "",
        proxyJump: String = "",
        proxyCommand: String = "",
        forceNew: Bool = false,
        trustUnknownHost: Bool = false
    ) {
        self.hostKey = hostKey
        self.alias = alias
        self.hostName = hostName
        self.port = port
        self.user = user
        self.authType = authType
        self.password = password
        self.keyPath = keyPath
        self.passphrase = passphrase
        self.proxyJump = proxyJump
        self.proxyCommand = proxyCommand
        self.forceNew = forceNew
        self.trustUnknownHost = trustUnknownHost
    }
}

/// Response payload for `ssh.connect`.
public struct SSHConnectResult: Codable, Sendable, Equatable {
    public var connectionId: String
    public var homeDir: String
    public var reused: Bool
    public var resolvedHost: String
    public var resolvedUser: String
    public var resolvedPort: Int

    /// Creates an `SSHConnectResult`.
    public init(
        connectionId: String,
        homeDir: String,
        reused: Bool,
        resolvedHost: String,
        resolvedUser: String,
        resolvedPort: Int
    ) {
        self.connectionId = connectionId
        self.homeDir = homeDir
        self.reused = reused
        self.resolvedHost = resolvedHost
        self.resolvedUser = resolvedUser
        self.resolvedPort = resolvedPort
    }
}

/// Request payload for `ssh.respondHostKey`.
public struct SSHRespondHostKeyParams: Codable, Sendable, Equatable {
    public var promptId: String
    public var accept: Bool
    public var saveToKnownHosts: Bool

    /// Creates an `SSHRespondHostKeyParams`.
    public init(promptId: String, accept: Bool, saveToKnownHosts: Bool) {
        self.promptId = promptId
        self.accept = accept
        self.saveToKnownHosts = saveToKnownHosts
    }
}

/// Request payload for `ssh.disconnect` and `ssh.status`.
public struct SSHConnectionParams: Codable, Sendable, Equatable {
    public var connectionId: String

    /// Creates an `SSHConnectionParams`.
    public init(connectionId: String) {
        self.connectionId = connectionId
    }
}

/// Response payload for `ssh.disconnect`.
public struct SSHDisconnectResult: Codable, Sendable, Equatable {
    public var disconnected: Bool
    public var remainingRefs: Int

    /// Creates an `SSHDisconnectResult`.
    public init(disconnected: Bool, remainingRefs: Int) {
        self.disconnected = disconnected
        self.remainingRefs = remainingRefs
    }
}

/// Response payload for `ssh.status`.
public struct SSHStatusResult: Codable, Sendable, Equatable {
    public var connected: Bool
    public var latencyMs: Int

    /// Creates an `SSHStatusResult`.
    public init(connected: Bool, latencyMs: Int) {
        self.connected = connected
        self.latencyMs = latencyMs
    }
}

// MARK: - SFTP RPC

/// Request payload for `sftp.list`.
public struct SFTPListParams: Codable, Sendable, Equatable {
    public var connectionId: String
    public var path: String
    public var showHidden: Bool

    /// Creates an `SFTPListParams`.
    public init(connectionId: String, path: String, showHidden: Bool) {
        self.connectionId = connectionId
        self.path = path
        self.showHidden = showHidden
    }
}

/// Response payload for `sftp.list`.
public struct SFTPListResult: Codable, Sendable, Equatable {
    public var path: String
    public var entries: [FileEntry]

    /// Creates an `SFTPListResult`.
    public init(path: String, entries: [FileEntry]) {
        self.path = path
        self.entries = entries
    }
}

/// Request payload for single-path SFTP operations (`sftp.stat`, `sftp.mkdir`, `sftp.createFile`).
public struct SFTPPathParams: Codable, Sendable, Equatable {
    public var connectionId: String
    public var path: String

    /// Creates an `SFTPPathParams`.
    public init(connectionId: String, path: String) {
        self.connectionId = connectionId
        self.path = path
    }
}

/// Response payload for `sftp.stat`.
public struct SFTPStatResult: Codable, Sendable, Equatable {
    public var entry: FileEntry

    /// Creates an `SFTPStatResult`.
    public init(entry: FileEntry) {
        self.entry = entry
    }
}

/// Request payload for `sftp.rename`.
public struct SFTPRenameParams: Codable, Sendable, Equatable {
    public var connectionId: String
    public var oldPath: String
    public var newPath: String

    /// Creates an `SFTPRenameParams`.
    public init(connectionId: String, oldPath: String, newPath: String) {
        self.connectionId = connectionId
        self.oldPath = oldPath
        self.newPath = newPath
    }
}

/// Request payload for `sftp.delete`.
public struct SFTPDeleteParams: Codable, Sendable, Equatable {
    public var connectionId: String
    public var paths: [String]
    public var recursive: Bool

    /// Creates an `SFTPDeleteParams`.
    public init(connectionId: String, paths: [String], recursive: Bool = true) {
        self.connectionId = connectionId
        self.paths = paths
        self.recursive = recursive
    }
}

/// Response payload for `sftp.delete`.
public struct SFTPDeleteResult: Codable, Sendable, Equatable {
    public var deletedCount: Int

    /// Creates an `SFTPDeleteResult`.
    public init(deletedCount: Int) {
        self.deletedCount = deletedCount
    }
}

/// Request payload for `sftp.chmod`.
public struct SFTPChmodParams: Codable, Sendable, Equatable {
    public var connectionId: String
    public var path: String
    public var mode: UInt32

    /// Creates an `SFTPChmodParams`.
    public init(connectionId: String, path: String, mode: UInt32) {
        self.connectionId = connectionId
        self.path = path
        self.mode = mode
    }
}

// MARK: - Transfer RPC

/// Direction of a transfer batch or item.
public enum TransferDirection: String, Codable, Sendable {
    case upload = "upload"
    case download = "download"
}

/// Default conflict policy supplied at enqueue time.
public enum ConflictPolicy: String, Codable, Sendable {
    case ask = "ask"
    case overwrite = "overwrite"
    case skip = "skip"
    case keepBoth = "keep_both"
}

/// User decision returned to `transfer.resolveConflict`.
public enum ConflictAction: String, Codable, Sendable {
    case overwrite = "overwrite"
    case skip = "skip"
    case keepBoth = "keep_both"
    case cancel = "cancel"
}

/// Lifecycle state of an individual transfer item.
public enum TransferItemState: String, Codable, Sendable {
    case queued = "queued"
    case running = "running"
    case paused = "paused"
    case waitingConflict = "waiting_conflict"
    case completed = "completed"
    case skipped = "skipped"
    case failed = "failed"
    case cancelled = "cancelled"

    /// Indicates whether the transfer item has reached a terminal state.
    public var isTerminal: Bool {
        switch self {
        case .completed, .skipped, .failed, .cancelled:
            return true
        case .queued, .running, .paused, .waitingConflict:
            return false
        }
    }
}

/// Control action sent via `transfer.control`.
public enum TransferControlAction: String, Codable, Sendable {
    case pause = "pause"
    case resume = "resume"
    case cancel = "cancel"
    case retry = "retry"
}

/// Single item requested in `transfer.enqueue`.
public struct TransferEnqueueItem: Codable, Sendable, Equatable {
    public var localPath: String
    public var remotePath: String
    public var isDir: Bool

    /// Creates a `TransferEnqueueItem`.
    public init(localPath: String, remotePath: String, isDir: Bool) {
        self.localPath = localPath
        self.remotePath = remotePath
        self.isDir = isDir
    }
}

/// Request payload for `transfer.enqueue`.
public struct TransferEnqueueParams: Codable, Sendable, Equatable {
    public var connectionId: String
    public var direction: TransferDirection
    public var items: [TransferEnqueueItem]
    public var defaultConflictPolicy: ConflictPolicy?
    public var resume: Bool?

    /// Creates a `TransferEnqueueParams`.
    public init(
        connectionId: String,
        direction: TransferDirection,
        items: [TransferEnqueueItem],
        defaultConflictPolicy: ConflictPolicy? = .ask,
        resume: Bool? = nil
    ) {
        self.connectionId = connectionId
        self.direction = direction
        self.items = items
        self.defaultConflictPolicy = defaultConflictPolicy
        self.resume = resume
    }
}

/// Enqueued item summary returned by `transfer.enqueue`.
public struct TransferEnqueuedItem: Codable, Sendable, Equatable {
    public var itemId: String
    public var localPath: String
    public var remotePath: String
    public var isDir: Bool
    public var state: TransferItemState

    /// Creates a `TransferEnqueuedItem`.
    public init(
        itemId: String,
        localPath: String,
        remotePath: String,
        isDir: Bool,
        state: TransferItemState
    ) {
        self.itemId = itemId
        self.localPath = localPath
        self.remotePath = remotePath
        self.isDir = isDir
        self.state = state
    }
}

/// Response payload for `transfer.enqueue`.
public struct TransferEnqueueResult: Codable, Sendable, Equatable {
    public var batchId: String
    public var items: [TransferEnqueuedItem]

    /// Creates a `TransferEnqueueResult`.
    public init(batchId: String, items: [TransferEnqueuedItem]) {
        self.batchId = batchId
        self.items = items
    }
}

/// Request payload for `transfer.downloadPreview`.
public struct TransferDownloadPreviewParams: Codable, Sendable, Equatable {
    public var connectionId: String
    public var remotePath: String
    public var cacheDir: String

    /// Creates a `TransferDownloadPreviewParams`.
    public init(connectionId: String, remotePath: String, cacheDir: String) {
        self.connectionId = connectionId
        self.remotePath = remotePath
        self.cacheDir = cacheDir
    }
}

/// Response payload for `transfer.downloadPreview`.
public struct TransferDownloadPreviewResult: Codable, Sendable, Equatable {
    public var localPath: String
    public var size: Int64

    /// Creates a `TransferDownloadPreviewResult`.
    public init(localPath: String, size: Int64) {
        self.localPath = localPath
        self.size = size
    }
}

/// Request payload for `transfer.resolveConflict`.
public struct TransferResolveConflictParams: Codable, Sendable, Equatable {
    public var conflictId: String
    public var action: ConflictAction
    public var applyToAll: Bool

    /// Creates a `TransferResolveConflictParams`.
    public init(conflictId: String, action: ConflictAction, applyToAll: Bool) {
        self.conflictId = conflictId
        self.action = action
        self.applyToAll = applyToAll
    }
}

/// Request payload for `transfer.control`.
public struct TransferControlParams: Codable, Sendable, Equatable {
    public var batchId: String
    public var itemId: String?
    public var action: TransferControlAction
    public var connectionId: String?

    /// Creates a `TransferControlParams`.
    public init(
        batchId: String,
        itemId: String? = nil,
        action: TransferControlAction,
        connectionId: String? = nil
    ) {
        self.batchId = batchId
        self.itemId = itemId
        self.action = action
        self.connectionId = connectionId
    }
}

/// Removes partial data for a queue item restored without a live backend job.
public struct TransferCleanupPartialParams: Codable, Sendable, Equatable {
    public var connectionId: String?
    public var hostKey: String?
    public var direction: TransferDirection
    public var localPath: String
    public var remotePath: String
    public var isDir: Bool
}

/// Request and response payload for `transfer.setRateLimit`.
public struct TransferRateLimitPayload: Codable, Sendable, Equatable {
    public var uploadBytesPerSec: Int64
    public var downloadBytesPerSec: Int64

    /// Creates a `TransferRateLimitPayload`.
    public init(uploadBytesPerSec: Int64, downloadBytesPerSec: Int64) {
        self.uploadBytesPerSec = uploadBytesPerSec
        self.downloadBytesPerSec = downloadBytesPerSec
    }
}

// MARK: - Archive RPC

/// Scope of an archive operation (`local` or `remote`).
public enum ArchiveScope: String, Codable, Sendable {
    case local = "local"
    case remote = "remote"
}

/// Supported archive output formats.
public enum ArchiveFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case zip = "zip"
    case tarGz = "tar.gz"

    /// Identifiable conformance.
    public var id: String { rawValue }

    /// File extension including leading dot.
    public var fileExtension: String {
        switch self {
        case .zip: return ".zip"
        case .tarGz: return ".tar.gz"
        }
    }

    /// Display label for UI menus and pickers.
    public var displayName: String {
        switch self {
        case .zip: return "ZIP (.zip)"
        case .tarGz: return "Gzipped Tar (.tar.gz)"
        }
    }
}

/// Request payload for `archive.compress`.
public struct ArchiveCompressParams: Codable, Sendable, Equatable {
    public var scope: ArchiveScope
    public var connectionId: String?
    public var workingDir: String
    public var targets: [String]
    public var outputName: String
    public var format: ArchiveFormat

    /// Creates an `ArchiveCompressParams`.
    public init(
        scope: ArchiveScope,
        connectionId: String? = nil,
        workingDir: String,
        targets: [String],
        outputName: String,
        format: ArchiveFormat
    ) {
        self.scope = scope
        self.connectionId = connectionId
        self.workingDir = workingDir
        self.targets = targets
        self.outputName = outputName
        self.format = format
    }
}

/// Response payload for `archive.compress`.
public struct ArchiveCompressResult: Codable, Sendable, Equatable {
    public var outputPath: String

    /// Creates an `ArchiveCompressResult`.
    public init(outputPath: String) {
        self.outputPath = outputPath
    }
}

/// Request payload for `archive.extract`.
public struct ArchiveExtractParams: Codable, Sendable, Equatable {
    public var scope: ArchiveScope
    public var connectionId: String?
    public var archivePath: String
    public var destDir: String

    /// Creates an `ArchiveExtractParams`.
    public init(
        scope: ArchiveScope,
        connectionId: String? = nil,
        archivePath: String,
        destDir: String
    ) {
        self.scope = scope
        self.connectionId = connectionId
        self.archivePath = archivePath
        self.destDir = destDir
    }
}

/// Response payload for `archive.extract`.
public struct ArchiveExtractResult: Codable, Sendable, Equatable {
    public var destDir: String

    /// Creates an `ArchiveExtractResult`.
    public init(destDir: String) {
        self.destDir = destDir
    }
}

// MARK: - Diff RPC

/// Request payload for `diff.compare`.
public struct DiffCompareParams: Codable, Sendable, Equatable {
    public var connectionId: String
    public var localDir: String
    public var remoteDir: String
    public var ignorePatterns: [String]
    public var mtimeToleranceSec: Int
    public var includeSame: Bool

    /// Creates a `DiffCompareParams`.
    public init(
        connectionId: String,
        localDir: String,
        remoteDir: String,
        ignorePatterns: [String],
        mtimeToleranceSec: Int = 2,
        includeSame: Bool = false
    ) {
        self.connectionId = connectionId
        self.localDir = localDir
        self.remoteDir = remoteDir
        self.ignorePatterns = ignorePatterns
        self.mtimeToleranceSec = mtimeToleranceSec
        self.includeSame = includeSame
    }
}

/// Response payload for `diff.compare`.
public struct DiffCompareResult: Codable, Sendable, Equatable {
    public var scanId: String
    public var localDir: String
    public var remoteDir: String
    public var summary: DiffSummary
    public var items: [DiffItem]

    /// Creates a `DiffCompareResult`.
    public init(
        scanId: String,
        localDir: String,
        remoteDir: String,
        summary: DiffSummary,
        items: [DiffItem]
    ) {
        self.scanId = scanId
        self.localDir = localDir
        self.remoteDir = remoteDir
        self.summary = summary
        self.items = items
    }
}

// MARK: - Settings, Pool & Diagnostics RPC

/// Request and response payload for `transfer.setOptions`.
public struct TransferOptionsPayload: Codable, Sendable, Equatable {
    public var maxConcurrentFiles: Int
    public var skipUnchanged: Bool
    public var mtimeToleranceSec: Int
    public var compressFolderUpload: Bool
    public var archiveFolderDownload: Bool
    public var checkpointDir: String?

    /// Creates a `TransferOptionsPayload`.
    public init(
        maxConcurrentFiles: Int = 4,
        skipUnchanged: Bool = false,
        mtimeToleranceSec: Int = 2,
        compressFolderUpload: Bool = false,
        archiveFolderDownload: Bool = false,
        checkpointDir: String? = nil
    ) {
        self.maxConcurrentFiles = max(1, min(12, maxConcurrentFiles))
        self.skipUnchanged = skipUnchanged
        self.mtimeToleranceSec = max(0, mtimeToleranceSec)
        self.compressFolderUpload = compressFolderUpload
        self.archiveFolderDownload = archiveFolderDownload
        self.checkpointDir = checkpointDir
    }
}

/// Request and response payload for `ssh.setPoolOptions`.
public struct SSHPoolOptionsPayload: Codable, Sendable, Equatable {
    public var keepAliveIdleSec: Int

    /// Creates an `SSHPoolOptionsPayload`.
    public init(keepAliveIdleSec: Int = 300) {
        self.keepAliveIdleSec = max(0, min(3600, keepAliveIdleSec))
    }
}

/// Request and response payload for `system.setDiagnostics`.
public struct SystemDiagnosticsPayload: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var logDir: String

    /// Creates a `SystemDiagnosticsPayload`.
    public init(enabled: Bool, logDir: String) {
        self.enabled = enabled
        self.logDir = logDir
    }
}

/// Summary descriptor of a single dated diagnostic log file returned by `system.listLogs`.
public struct DiagnosticLogFile: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var date: String
    public var path: String
    public var size: Int64
    public var entryCount: Int

    /// Identifiable conformance derived from the file path.
    public var id: String { path }

    /// Creates a `DiagnosticLogFile`.
    public init(date: String, path: String, size: Int64, entryCount: Int) {
        self.date = date
        self.path = path
        self.size = size
        self.entryCount = entryCount
    }
}

/// Request payload for `system.listLogs`.
public struct SystemListLogsParams: Codable, Sendable, Equatable {
    public var logDir: String

    /// Creates a `SystemListLogsParams`.
    public init(logDir: String) {
        self.logDir = logDir
    }
}

/// Response payload for `system.listLogs`.
public struct SystemListLogsResult: Codable, Sendable, Equatable {
    public var logDir: String
    public var files: [DiagnosticLogFile]

    /// Creates a `SystemListLogsResult`.
    public init(logDir: String, files: [DiagnosticLogFile]) {
        self.logDir = logDir
        self.files = files
    }
}

/// Request payload for `system.readLog`.
public struct SystemReadLogParams: Codable, Sendable, Equatable {
    public var path: String
    public var maxBytes: Int

    /// Creates a `SystemReadLogParams`.
    public init(path: String, maxBytes: Int = 65536) {
        self.path = path
        self.maxBytes = maxBytes
    }
}

/// Response payload for `system.readLog`.
public struct SystemReadLogResult: Codable, Sendable, Equatable {
    public var path: String
    public var content: String
    public var truncated: Bool

    /// Creates a `SystemReadLogResult`.
    public init(path: String, content: String, truncated: Bool) {
        self.path = path
        self.content = content
        self.truncated = truncated
    }
}

/// Request payload for `system.clearLogs`.
public struct SystemClearLogsParams: Codable, Sendable, Equatable {
    public var logDir: String

    /// Creates a `SystemClearLogsParams`.
    public init(logDir: String) {
        self.logDir = logDir
    }
}

/// Response payload for `system.clearLogs`.
public struct SystemClearLogsResult: Codable, Sendable, Equatable {
    public var removedCount: Int

    /// Creates a `SystemClearLogsResult`.
    public init(removedCount: Int) {
        self.removedCount = removedCount
    }
}
