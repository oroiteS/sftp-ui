import Foundation

/// Outgoing JSON-RPC 2.0 request envelope serialized as a single NDJSON line.
private struct JSONRPCRequest<Params: Encodable & Sendable>: Encodable, Sendable {
    let jsonrpc: String = "2.0"
    let id: String
    let method: String
    let params: Params
}

/// Minimal header envelope used to classify incoming JSON-RPC frames.
private struct JSONRPCIncomingEnvelope: Decodable {
    let jsonrpc: String?
    let id: String?
    let method: String?
    let error: CoreError?
}

/// Wrapper used to extract raw JSON `result` payloads from JSON-RPC response frames.
private struct JSONRPCResultBox<Result: Decodable>: Decodable {
    let result: Result
}

/// NDJSON JSON-RPC 2.0 client managing the embedded `sftp-core` Go subprocess over stdin/stdout pipes.
public actor ProcessCoreClient: CoreClientProtocol {
    public nonisolated let modeDescription: String = "sftp-core"
    public nonisolated let isMock: Bool = false
    public nonisolated let events: AsyncStream<CoreEvent>

    private let eventContinuation: AsyncStream<CoreEvent>.Continuation
    private let explicitBinaryPath: String?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutConsumer: Task<Void, Never>?
    private var stdoutContinuation: AsyncStream<Data>.Continuation?
    private var stderrHandle: FileHandle?
    private var requestCounter: UInt64 = 0
    private var pendingRequests: [String: CheckedContinuation<Data, Error>] = [:]
    private var isShutDown = false

    /// Creates a `ProcessCoreClient` with an optional explicit path to `sftp-core`.
    public init(binaryPath: String? = nil) {
        self.explicitBinaryPath = binaryPath
        var continuation: AsyncStream<CoreEvent>.Continuation?
        self.events = AsyncStream<CoreEvent> { cont in
            continuation = cont
        }
        self.eventContinuation = continuation!
    }

    /// Resolves the `sftp-core` binary path following the architecture lookup order.
    public static func locateBinaryPath(explicitPath: String? = nil) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        if let explicitPath, !explicitPath.isEmpty {
            candidates.append(explicitPath)
        }
        if let envPath = ProcessInfo.processInfo.environment["SFTP_CORE_PATH"], !envPath.isEmpty {
            candidates.append(envPath)
        }

        let bundleHelper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/sftp-core")
            .path
        candidates.append(bundleHelper)

        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("../backend/bin/sftp-core").standardizedFileURL.path)
        candidates.append(cwd.appendingPathComponent("backend/bin/sftp-core").standardizedFileURL.path)

        if let executableURL = Bundle.main.executableURL {
            var dir = executableURL.deletingLastPathComponent()
            for _ in 0..<5 {
                candidates.append(dir.appendingPathComponent("../backend/bin/sftp-core").standardizedFileURL.path)
                candidates.append(dir.appendingPathComponent("backend/bin/sftp-core").standardizedFileURL.path)
                dir = dir.deletingLastPathComponent()
            }
        }

        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    /// Builds the subprocess environment, appending standard macOS/Homebrew tool directories to `PATH`
    /// so `ssh -G` Match exec probes and `ProxyCommand` helpers resolve reliably when launched as a GUI app.
    private static func buildSubprocessEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        let existing = (env["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        var seen = Set(existing)
        var merged = existing
        let fallbackDirs = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/local/sbin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        for dir in fallbackDirs where !seen.contains(dir) {
            seen.insert(dir)
            merged.append(dir)
        }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }

    /// Launches `sftp-core` and performs the initial `system.ping` handshake.
    public func start() async throws -> SystemPingResult {
        if process?.isRunning == true {
            return try await ping()
        }

        guard let binaryPath = Self.locateBinaryPath(explicitPath: explicitBinaryPath) else {
            throw CoreError.internalError(
                "Could not locate `sftp-core` executable.",
                detail: "Set SFTP_CORE_PATH or build ../backend/bin/sftp-core, or launch with --mock."
            )
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.environment = Self.buildSubprocessEnvironment()

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        proc.terminationHandler = { [weak self] terminatedProcess in
            let status = terminatedProcess.terminationStatus
            Task { [weak self] in
                await self?.handleProcessTermination(exitCode: status)
            }
        }

        do {
            try proc.run()
        } catch {
            throw CoreError.internalError(
                "Failed to launch `sftp-core` at \(binaryPath)",
                detail: error.localizedDescription
            )
        }

        self.process = proc
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.stderrHandle = stderrPipe.fileHandleForReading
        self.isShutDown = false

        startStdoutReader(handle: stdoutPipe.fileHandleForReading)
        startStderrDrain(handle: stderrPipe.fileHandleForReading)

        return try await ping()
    }

    /// Closes the stdin pipe so `sftp-core` exits gracefully, then cleans up pending requests.
    public func shutdown() async {
        guard !isShutDown else { return }
        isShutDown = true

        try? stdinHandle?.close()
        stdinHandle = nil

        if let proc = process, proc.isRunning {
            for _ in 0..<44 where proc.isRunning {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if proc.isRunning {
                proc.terminate()
            }
        }
        process = nil
        stdoutConsumer?.cancel()
        stdoutContinuation?.finish()
        failAllPending(with: CoreError.internalError("Core engine shut down."))
        eventContinuation.finish()
    }

    // MARK: - Protocol Methods

    /// Sends `system.ping`.
    public func ping() async throws -> SystemPingResult {
        try await call(method: "system.ping", params: EmptyParams())
    }

    /// Sends `system.cancel`.
    public func cancel(requestId: String) async throws -> SystemCancelResult {
        try await call(method: "system.cancel", params: SystemCancelParams(requestId: requestId))
    }

    /// Sends `ssh.listConfigHosts`.
    public func listConfigHosts() async throws -> [SSHConfigHost] {
        let result: SSHListConfigHostsResult = try await call(method: "ssh.listConfigHosts", params: EmptyParams())
        return result.hosts
    }

    /// Sends `ssh.resolveAlias`.
    public func resolveAlias(_ alias: String) async throws -> SSHConfigHost {
        try await call(method: "ssh.resolveAlias", params: SSHResolveAliasParams(alias: alias))
    }

    /// Sends `ssh.connect`.
    public func connect(_ params: SSHConnectParams) async throws -> SSHConnectResult {
        try await call(method: "ssh.connect", params: params)
    }

    /// Sends `ssh.respondHostKey`.
    public func respondHostKey(_ params: SSHRespondHostKeyParams) async throws -> OKResult {
        try await call(method: "ssh.respondHostKey", params: params)
    }

    /// Sends `ssh.disconnect`.
    public func disconnect(connectionId: String) async throws -> SSHDisconnectResult {
        try await call(method: "ssh.disconnect", params: SSHConnectionParams(connectionId: connectionId))
    }

    /// Sends `ssh.status`.
    public func connectionStatus(connectionId: String) async throws -> SSHStatusResult {
        try await call(method: "ssh.status", params: SSHConnectionParams(connectionId: connectionId))
    }

    /// Sends `sftp.list`.
    public func listRemote(connectionId: String, path: String, showHidden: Bool) async throws -> SFTPListResult {
        try await call(
            method: "sftp.list",
            params: SFTPListParams(connectionId: connectionId, path: path, showHidden: showHidden)
        )
    }

    /// Sends `sftp.stat`.
    public func statRemote(connectionId: String, path: String) async throws -> SFTPStatResult {
        try await call(method: "sftp.stat", params: SFTPPathParams(connectionId: connectionId, path: path))
    }

    /// Sends `sftp.mkdir`.
    public func mkdirRemote(connectionId: String, path: String) async throws -> OKResult {
        try await call(method: "sftp.mkdir", params: SFTPPathParams(connectionId: connectionId, path: path))
    }

    /// Sends `sftp.createFile`.
    public func createFileRemote(connectionId: String, path: String) async throws -> OKResult {
        try await call(method: "sftp.createFile", params: SFTPPathParams(connectionId: connectionId, path: path))
    }

    /// Sends `sftp.rename`.
    public func renameRemote(connectionId: String, oldPath: String, newPath: String) async throws -> OKResult {
        try await call(
            method: "sftp.rename",
            params: SFTPRenameParams(connectionId: connectionId, oldPath: oldPath, newPath: newPath)
        )
    }

    /// Sends `sftp.delete`.
    public func deleteRemote(connectionId: String, paths: [String], recursive: Bool) async throws -> SFTPDeleteResult {
        try await call(
            method: "sftp.delete",
            params: SFTPDeleteParams(connectionId: connectionId, paths: paths, recursive: recursive)
        )
    }

    /// Sends `sftp.chmod`.
    public func chmodRemote(connectionId: String, path: String, mode: UInt32) async throws -> OKResult {
        try await call(
            method: "sftp.chmod",
            params: SFTPChmodParams(connectionId: connectionId, path: path, mode: mode)
        )
    }

    /// Sends `transfer.enqueue`.
    public func enqueueTransfer(_ params: TransferEnqueueParams) async throws -> TransferEnqueueResult {
        try await call(method: "transfer.enqueue", params: params)
    }

    /// Sends `transfer.downloadPreview`.
    public func downloadPreview(_ params: TransferDownloadPreviewParams) async throws -> TransferDownloadPreviewResult {
        try await call(method: "transfer.downloadPreview", params: params)
    }

    /// Sends `transfer.resolveConflict`.
    public func resolveConflict(_ params: TransferResolveConflictParams) async throws -> OKResult {
        try await call(method: "transfer.resolveConflict", params: params)
    }

    /// Sends `transfer.control`.
    public func controlTransfer(_ params: TransferControlParams) async throws -> OKResult {
        try await call(method: "transfer.control", params: params)
    }

    /// Sends `transfer.cleanupPartial`.
    public func cleanupPartial(_ params: TransferCleanupPartialParams) async throws -> OKResult {
        try await call(method: "transfer.cleanupPartial", params: params)
    }

    /// Sends `transfer.setRateLimit`.
    public func setRateLimit(_ params: TransferRateLimitPayload) async throws -> TransferRateLimitPayload {
        try await call(method: "transfer.setRateLimit", params: params)
    }

    /// Sends `archive.compress`.
    public func compressArchive(_ params: ArchiveCompressParams) async throws -> ArchiveCompressResult {
        try await call(method: "archive.compress", params: params)
    }

    /// Sends `archive.extract`.
    public func extractArchive(_ params: ArchiveExtractParams) async throws -> ArchiveExtractResult {
        try await call(method: "archive.extract", params: params)
    }

    /// Sends `diff.compare` with automatic `system.cancel` propagation on Swift Task cancellation.
    public func compareDiff(_ params: DiffCompareParams) async throws -> DiffCompareResult {
        try await call(method: "diff.compare", params: params)
    }

    /// Sends `transfer.setOptions`.
    public func setTransferOptions(_ params: TransferOptionsPayload) async throws -> TransferOptionsPayload {
        try await call(method: "transfer.setOptions", params: params)
    }

    /// Sends `ssh.setPoolOptions`.
    public func setSSHPoolOptions(_ params: SSHPoolOptionsPayload) async throws -> SSHPoolOptionsPayload {
        try await call(method: "ssh.setPoolOptions", params: params)
    }

    /// Sends `system.setDiagnostics`.
    public func setDiagnostics(_ params: SystemDiagnosticsPayload) async throws -> SystemDiagnosticsPayload {
        try await call(method: "system.setDiagnostics", params: params)
    }

    /// Sends `system.listLogs`.
    public func listDiagnosticLogs(_ params: SystemListLogsParams) async throws -> SystemListLogsResult {
        try await call(method: "system.listLogs", params: params)
    }

    /// Sends `system.readLog`.
    public func readDiagnosticLog(_ params: SystemReadLogParams) async throws -> SystemReadLogResult {
        try await call(method: "system.readLog", params: params)
    }

    /// Sends `system.clearLogs`.
    public func clearDiagnosticLogs(_ params: SystemClearLogsParams) async throws -> SystemClearLogsResult {
        try await call(method: "system.clearLogs", params: params)
    }

    // MARK: - Transport Internals

    /// Allocates the next unique JSON-RPC request identifier.
    private func nextRequestId() -> String {
        requestCounter += 1
        return "req-\(requestCounter)"
    }

    /// Serializes and sends a single NDJSON JSON-RPC 2.0 request and awaits its decoded result.
    private func call<Params: Encodable & Sendable, Result: Decodable & Sendable>(
        method: String,
        params: Params
    ) async throws -> Result {
        guard let stdinHandle, process?.isRunning == true else {
            throw CoreError.internalError("`sftp-core` process is not running.")
        }

        let requestId = nextRequestId()
        let envelope = JSONRPCRequest(id: requestId, method: method, params: params)
        var payload = try encoder.encode(envelope)
        payload.append(0x0A) // '\n'

        let responseData: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pendingRequests[requestId] = continuation
                do {
                    try stdinHandle.write(contentsOf: payload)
                } catch {
                    if let pending = pendingRequests.removeValue(forKey: requestId) {
                        pending.resume(throwing: CoreError.internalError(
                            "Failed writing RPC frame for \(method)",
                            detail: error.localizedDescription
                        ))
                    }
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.sendBestEffortCancel(requestId: requestId)
            }
        }

        let boxed = try decoder.decode(JSONRPCResultBox<Result>.self, from: responseData)
        return boxed.result
    }

    /// Sends a fire-and-forget `system.cancel` frame when an awaiting Swift task is cancelled.
    private func sendBestEffortCancel(requestId: String) {
        guard let stdinHandle, process?.isRunning == true else { return }
        let cancelId = nextRequestId()
        let envelope = JSONRPCRequest(
            id: cancelId,
            method: "system.cancel",
            params: SystemCancelParams(requestId: requestId)
        )
        if var data = try? encoder.encode(envelope) {
            data.append(0x0A)
            try? stdinHandle.write(contentsOf: data)
        }
    }

    /// Splits stdout on the reader queue and delivers complete frames to one consumer in wire order.
    private func startStdoutReader(handle: FileHandle) {
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        stdoutContinuation = continuation
        stdoutConsumer = Task { [weak self] in
            for await line in stream {
                await self?.handleIncomingLine(line)
            }
        }
        let queue = DispatchQueue(label: "com.sftpui.core.stdout", qos: .userInitiated)
        queue.async {
            defer { continuation.finish() }
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty {
                    break
                }
                buffer.append(chunk)
                while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[..<newlineIndex])
                    buffer.removeSubrange(...newlineIndex)
                    if line.isEmpty { continue }
                    continuation.yield(line)
                }
            }
        }
    }

    /// Drains stderr output from `sftp-core` so its pipe buffer never blocks the subprocess.
    private nonisolated func startStderrDrain(handle: FileHandle) {
        let queue = DispatchQueue(label: "com.sftpui.core.stderr", qos: .utility)
        queue.async {
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty {
                    break
                }
            }
        }
    }

    /// Routes an incoming NDJSON line as either a JSON-RPC response or an async notification event.
    private func handleIncomingLine(_ data: Data) {
        guard let envelope = try? decoder.decode(JSONRPCIncomingEnvelope.self, from: data) else {
            return
        }

        if let id = envelope.id {
            guard let continuation = pendingRequests.removeValue(forKey: id) else {
                return
            }
            if let rpcError = envelope.error {
                continuation.resume(throwing: rpcError)
            } else {
                continuation.resume(returning: data)
            }
            return
        }

        if let method = envelope.method,
           let rawObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let paramsObject = rawObject["params"],
           let paramsData = try? JSONSerialization.data(withJSONObject: paramsObject),
           let event = try? CoreEvent.decode(method: method, paramsData: paramsData, decoder: decoder) {
            eventContinuation.yield(event)
        }
    }

    /// Drains the last stdout frames before failing pending requests and ending the event stream.
    private func handleProcessTermination(exitCode: Int32) async {
        await stdoutConsumer?.value
        guard !isShutDown else { return }
        failAllPending(
            with: CoreError.internalError(
                "`sftp-core` exited unexpectedly (status \(exitCode))."
            )
        )
        eventContinuation.finish()
    }

    /// Fails all currently awaiting RPC continuations with the supplied error.
    private func failAllPending(with error: Error) {
        let pending = pendingRequests
        pendingRequests.removeAll()
        for (_, continuation) in pending {
            continuation.resume(throwing: error)
        }
    }
}
