import Foundation

/// Abstract async RPC interface between the SwiftUI frontend and the `sftp-core` engine.
public protocol CoreClientProtocol: Sendable {
    /// Human-readable mode label (e.g. `sftp-core` or `Mock Engine`).
    var modeDescription: String { get }

    /// Whether this client is running in in-memory mock mode.
    var isMock: Bool { get }

    /// Stream of asynchronous events emitted by the backend core.
    var events: AsyncStream<CoreEvent> { get }

    /// Starts the client (spawning `sftp-core` and verifying `system.ping` when applicable).
    func start() async throws -> SystemPingResult

    /// Gracefully shuts down the underlying core process and cancels pending requests.
    func shutdown() async

    /// Sends `system.ping` to verify protocol liveness.
    func ping() async throws -> SystemPingResult

    /// Sends `system.cancel` to abort an in-flight backend request.
    func cancel(requestId: String) async throws -> SystemCancelResult

    /// Lists named host entries from `~/.ssh/config` and included files.
    func listConfigHosts() async throws -> [SSHConfigHost]

    /// Resolves effective OpenSSH parameters for an alias (`ssh -G`).
    func resolveAlias(_ alias: String) async throws -> SSHConfigHost

    /// Opens or reuses a pooled SSH/SFTP connection.
    func connect(_ params: SSHConnectParams) async throws -> SSHConnectResult

    /// Responds to an `ssh.hostKeyPrompt` verification event.
    func respondHostKey(_ params: SSHRespondHostKeyParams) async throws -> OKResult

    /// Releases a tab reference on an active connection.
    func disconnect(connectionId: String) async throws -> SSHDisconnectResult

    /// Queries connection liveness and latency.
    func connectionStatus(connectionId: String) async throws -> SSHStatusResult

    /// Lists entries inside a remote SFTP directory.
    func listRemote(connectionId: String, path: String, showHidden: Bool) async throws -> SFTPListResult

    /// Fetches metadata for a single remote path.
    func statRemote(connectionId: String, path: String) async throws -> SFTPStatResult

    /// Creates a new remote directory.
    func mkdirRemote(connectionId: String, path: String) async throws -> OKResult

    /// Creates an empty remote file.
    func createFileRemote(connectionId: String, path: String) async throws -> OKResult

    /// Renames or moves a remote file or directory.
    func renameRemote(connectionId: String, oldPath: String, newPath: String) async throws -> OKResult

    /// Deletes one or more remote files or directories.
    func deleteRemote(connectionId: String, paths: [String], recursive: Bool) async throws -> SFTPDeleteResult

    /// Updates POSIX permissions on a remote path.
    func chmodRemote(connectionId: String, path: String, mode: UInt32) async throws -> OKResult

    /// Enqueues a batch of upload or download transfers.
    func enqueueTransfer(_ params: TransferEnqueueParams) async throws -> TransferEnqueueResult

    /// Downloads a single remote file to the preview cache directory for local open.
    func downloadPreview(_ params: TransferDownloadPreviewParams) async throws -> TransferDownloadPreviewResult

    /// Resolves a paused transfer conflict prompt.
    func resolveConflict(_ params: TransferResolveConflictParams) async throws -> OKResult

    /// Pauses, resumes, cancels, or retries a transfer batch or item.
    func controlTransfer(_ params: TransferControlParams) async throws -> OKResult

    /// Discards partial data without enqueueing a restored item.
    func cleanupPartial(_ params: TransferCleanupPartialParams) async throws -> OKResult

    /// Updates global upload and download bandwidth limits in real time.
    func setRateLimit(_ params: TransferRateLimitPayload) async throws -> TransferRateLimitPayload

    /// Compresses local or remote files into `.zip` or `.tar.gz`.
    func compressArchive(_ params: ArchiveCompressParams) async throws -> ArchiveCompressResult

    /// Extracts a local or remote archive into `destDir`.
    func extractArchive(_ params: ArchiveExtractParams) async throws -> ArchiveExtractResult

    /// Compares a local directory against a remote directory recursively.
    func compareDiff(_ params: DiffCompareParams) async throws -> DiffCompareResult

    /// Updates transfer engine concurrency, skip-unchanged, and tar archive transfer options.
    func setTransferOptions(_ params: TransferOptionsPayload) async throws -> TransferOptionsPayload

    /// Updates SSH connection pool idle keep-alive duration after the last tab closes.
    func setSSHPoolOptions(_ params: SSHPoolOptionsPayload) async throws -> SSHPoolOptionsPayload

    /// Enables or disables backend SSH/SFTP diagnostic log writing.
    func setDiagnostics(_ params: SystemDiagnosticsPayload) async throws -> SystemDiagnosticsPayload

    /// Lists dated diagnostic log files inside the configured log directory.
    func listDiagnosticLogs(_ params: SystemListLogsParams) async throws -> SystemListLogsResult

    /// Reads the tail contents of a single diagnostic log file.
    func readDiagnosticLog(_ params: SystemReadLogParams) async throws -> SystemReadLogResult

    /// Clears all `.log` files inside the configured diagnostics directory.
    func clearDiagnosticLogs(_ params: SystemClearLogsParams) async throws -> SystemClearLogsResult
}
