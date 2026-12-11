import Foundation

/// Rich in-memory mock implementation of `CoreClientProtocol` for standalone UI demos and unit tests.
public actor MockCoreClient: CoreClientProtocol {
    public nonisolated let modeDescription: String = "Mock Engine"
    public nonisolated let isMock: Bool = true
    public nonisolated let events: AsyncStream<CoreEvent>

    private let eventContinuation: AsyncStream<CoreEvent>.Continuation

    private var configHosts: [SSHConfigHost]
    private var connections: [String: MockConnection] = [:]
    private var connectionRefs: [String: Int] = [:]
    private var hostKeyToConnectionId: [String: String] = [:]
    private var remoteTrees: [String: [String: [FileEntry]]] = [:]
    private var trustedHosts: Set<String> = ["prod-web", "staging-api", "db-bastion", "legacy-sftp-only"]
    private var pendingHostKeyPrompts: [String: CheckedContinuation<Bool, Never>] = [:]

    private var rateLimit = TransferRateLimitPayload(uploadBytesPerSec: 0, downloadBytesPerSec: 0)
    private var transferOptions = TransferOptionsPayload()
    private var poolOptions = SSHPoolOptionsPayload()
    private var diagnosticsConfig = SystemDiagnosticsPayload(enabled: false, logDir: "\(NSHomeDirectory())/Library/Logs/SFTPUI")
    private var mockLogFiles: [DiagnosticLogFile] = []
    private var mockLogContents: [String: String] = [:]
    private var batchPolicies: [String: ConflictAction] = [:]
    private var pendingConflicts: [String: CheckedContinuation<(ConflictAction, Bool), Never>] = [:]
    private var transferStates: [String: MockTransferControlState] = [:]
    private var transferTasks: [String: Task<Void, Never>] = [:]
    private var cancelledRequests: Set<String> = []

    private var connectionCounter = 0
    private var batchCounter = 0
    private var itemCounter = 0
    private var conflictCounter = 0
    private var promptCounter = 0
    private var scanCounter = 0

    private struct MockConnection {
        let id: String
        let hostKey: String
        let alias: String
        let hostName: String
        let user: String
        let port: Int
        let homeDir: String
        let missingZip: Bool
        let execUnsupported: Bool
    }

    private struct MockTransferControlState {
        var paused: Bool = false
        var cancelled: Bool = false
    }

    /// Creates a `MockCoreClient` pre-populated with realistic hosts and virtual remote trees.
    public init() {
        var continuation: AsyncStream<CoreEvent>.Continuation?
        self.events = AsyncStream<CoreEvent> { cont in
            continuation = cont
        }
        self.eventContinuation = continuation!

        self.configHosts = [
            SSHConfigHost(
                alias: "prod-web",
                hostName: "10.0.1.24",
                user: "deploy",
                port: 22,
                identityFiles: ["\(NSHomeDirectory())/.ssh/id_ed25519"],
                proxyJump: "bastion",
                sourceFile: "\(NSHomeDirectory())/.ssh/config",
                forwardAgent: true,
                identitiesOnly: true
            ),
            SSHConfigHost(
                alias: "staging-api",
                hostName: "10.0.2.88",
                user: "ubuntu",
                port: 2222,
                identityFiles: ["\(NSHomeDirectory())/.ssh/id_ed25519"],
                proxyJump: "",
                sourceFile: "\(NSHomeDirectory())/.ssh/config",
                forwardAgent: false,
                identitiesOnly: true
            ),
            SSHConfigHost(
                alias: "db-bastion",
                hostName: "192.168.50.10",
                user: "ops",
                port: 22,
                identityFiles: ["\(NSHomeDirectory())/.ssh/id_rsa"],
                proxyJump: "",
                sourceFile: "\(NSHomeDirectory())/.ssh/config.d/infra.conf",
                forwardAgent: true,
                identitiesOnly: false
            ),
            SSHConfigHost(
                alias: "legacy-sftp-only",
                hostName: "sftp.partner.example",
                user: "partner",
                port: 22,
                identityFiles: [],
                proxyJump: "",
                sourceFile: "\(NSHomeDirectory())/.ssh/config",
                forwardAgent: false,
                identitiesOnly: false
            ),
            SSHConfigHost(
                alias: "new-edge-node",
                hostName: "203.0.113.42",
                user: "admin",
                port: 22,
                identityFiles: ["\(NSHomeDirectory())/.ssh/id_ed25519"],
                proxyJump: "",
                sourceFile: "\(NSHomeDirectory())/.ssh/config",
                forwardAgent: false,
                identitiesOnly: false
            )
        ]

        self.remoteTrees = Self.buildInitialTrees()
    }

    /// Starts the mock client and returns a synthetic ping response.
    public func start() async throws -> SystemPingResult {
        try await ping()
    }

    /// Cancels all simulated transfers and closes the event stream.
    public func shutdown() async {
        for task in transferTasks.values {
            task.cancel()
        }
        transferTasks.removeAll()
        eventContinuation.finish()
    }

    /// Returns mock protocol metadata.
    public func ping() async throws -> SystemPingResult {
        SystemPingResult(version: "0.1.0-mock", protocolVersion: "1.0", pid: Int(ProcessInfo.processInfo.processIdentifier))
    }

    /// Records a cancellation request.
    public func cancel(requestId: String) async throws -> SystemCancelResult {
        cancelledRequests.insert(requestId)
        return SystemCancelResult(cancelled: true)
    }

    /// Returns mock `~/.ssh/config` host entries.
    public func listConfigHosts() async throws -> [SSHConfigHost] {
        configHosts
    }

    /// Resolves a mock alias from `~/.ssh/config` or synthesizes one.
    public func resolveAlias(_ alias: String) async throws -> SSHConfigHost {
        if let existing = configHosts.first(where: { $0.alias == alias }) {
            return existing
        }
        return SSHConfigHost(
            alias: alias,
            hostName: alias,
            user: NSUserName(),
            port: 22,
            identityFiles: ["\(NSHomeDirectory())/.ssh/id_ed25519"],
            proxyJump: "",
            sourceFile: "\(NSHomeDirectory())/.ssh/config",
            forwardAgent: false,
            identitiesOnly: false
        )
    }

    /// Connects or reuses a mock SSH connection, triggering `ssh.hostKeyPrompt` for untrusted hosts.
    public func connect(_ params: SSHConnectParams) async throws -> SSHConnectResult {
        let resolved = configHosts.first(where: { $0.alias == params.alias })
        let effectiveHost = params.hostName.isEmpty ? (resolved?.hostName ?? params.alias) : params.hostName
        let effectiveUser = params.user.isEmpty ? (resolved?.user ?? "deploy") : params.user
        let effectivePort = params.port > 0 ? params.port : (resolved?.port ?? 22)
        let effectiveAlias = params.alias.isEmpty ? effectiveHost : params.alias
        let hostKey = params.hostKey.isEmpty ? "config:\(effectiveAlias)" : params.hostKey

        if !params.forceNew, let existingId = hostKeyToConnectionId[hostKey], let existing = connections[existingId] {
            connectionRefs[existingId, default: 0] += 1
            return SSHConnectResult(
                connectionId: existing.id,
                homeDir: existing.homeDir,
                reused: true,
                resolvedHost: existing.hostName,
                resolvedUser: existing.user,
                resolvedPort: existing.port
            )
        }

        if !params.trustUnknownHost && !trustedHosts.contains(effectiveAlias) && !trustedHosts.contains(effectiveHost) {
            promptCounter += 1
            let promptId = "hk-\(promptCounter)"
            let accepted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                pendingHostKeyPrompts[promptId] = continuation
                eventContinuation.yield(
                    .sshHostKeyPrompt(
                        HostKeyPromptEvent(
                            promptId: promptId,
                            hostName: "\(effectiveHost):\(effectivePort)",
                            keyType: "ssh-ed25519",
                            fingerprint: "SHA256:k9MockEdgeFingerprint42AbCdEfGhIjKlMnOpQrSt",
                            mismatch: false
                        )
                    )
                )
            }
            if !accepted {
                throw CoreError(
                    code: -32003,
                    message: "User rejected host key for \(effectiveHost)",
                    data: CoreErrorData(
                        errorKey: CoreErrorKey.hostKeyRejected.rawValue,
                        hostName: effectiveHost
                    )
                )
            }
            trustedHosts.insert(effectiveAlias)
            trustedHosts.insert(effectiveHost)
        }

        connectionCounter += 1
        let connId = "mock-conn-\(connectionCounter)"
        let homeDir = effectiveUser == "root" ? "/root" : "/home/\(effectiveUser)"
        let treeKey = effectiveAlias
        if remoteTrees[treeKey] == nil {
            remoteTrees[treeKey] = Self.buildDefaultTreeForHost(homeDir: homeDir)
        }

        let conn = MockConnection(
            id: connId,
            hostKey: hostKey,
            alias: treeKey,
            hostName: effectiveHost,
            user: effectiveUser,
            port: effectivePort,
            homeDir: homeDir,
            missingZip: effectiveAlias == "staging-api",
            execUnsupported: effectiveAlias == "legacy-sftp-only"
        )
        connections[connId] = conn
        connectionRefs[connId] = 1
        hostKeyToConnectionId[hostKey] = connId

        eventContinuation.yield(
            .connectionStateChanged(
                ConnectionStateChangedEvent(connectionId: connId, state: .connected, reason: nil)
            )
        )

        return SSHConnectResult(
            connectionId: connId,
            homeDir: homeDir,
            reused: false,
            resolvedHost: effectiveHost,
            resolvedUser: effectiveUser,
            resolvedPort: effectivePort
        )
    }

    /// Resolves a pending mock host key verification prompt.
    public func respondHostKey(_ params: SSHRespondHostKeyParams) async throws -> OKResult {
        if let continuation = pendingHostKeyPrompts.removeValue(forKey: params.promptId) {
            continuation.resume(returning: params.accept)
        }
        return OKResult(ok: true)
    }

    /// Decrements reference count for a mock connection and closes it at zero.
    public func disconnect(connectionId: String) async throws -> SSHDisconnectResult {
        guard let conn = connections[connectionId] else {
            return SSHDisconnectResult(disconnected: true, remainingRefs: 0)
        }
        let next = max(0, (connectionRefs[connectionId] ?? 1) - 1)
        if next == 0 {
            connections.removeValue(forKey: connectionId)
            connectionRefs.removeValue(forKey: connectionId)
            if hostKeyToConnectionId[conn.hostKey] == connectionId {
                hostKeyToConnectionId.removeValue(forKey: conn.hostKey)
            }
            eventContinuation.yield(
                .connectionStateChanged(
                    ConnectionStateChangedEvent(connectionId: connectionId, state: .disconnected, reason: "closed")
                )
            )
            return SSHDisconnectResult(disconnected: true, remainingRefs: 0)
        }
        connectionRefs[connectionId] = next
        return SSHDisconnectResult(disconnected: false, remainingRefs: next)
    }

    /// Returns mock connection health and latency.
    public func connectionStatus(connectionId: String) async throws -> SSHStatusResult {
        let connected = connections[connectionId] != nil
        return SSHStatusResult(connected: connected, latencyMs: connected ? 14 : 0)
    }

    /// Lists entries in the mock remote filesystem.
    public func listRemote(connectionId: String, path: String, showHidden: Bool) async throws -> SFTPListResult {
        let conn = try requireConnection(connectionId)
        let normalized = normalizePOSIXPath(path.isEmpty ? conn.homeDir : path)
        let tree = remoteTrees[conn.alias] ?? [:]
        guard let entries = tree[normalized] else {
            throw CoreError(
                code: -32007,
                message: "Remote path not found: \(normalized)",
                data: CoreErrorData(errorKey: CoreErrorKey.notFound.rawValue, path: normalized)
            )
        }
        let filtered = showHidden ? entries : entries.filter { !$0.name.hasPrefix(".") }
        return SFTPListResult(path: normalized, entries: filtered)
    }

    /// Returns metadata for a single path in the mock remote tree.
    public func statRemote(connectionId: String, path: String) async throws -> SFTPStatResult {
        let conn = try requireConnection(connectionId)
        let normalized = normalizePOSIXPath(path)
        if normalized == "/" {
            return SFTPStatResult(
                entry: FileEntry(
                    name: "/",
                    path: "/",
                    isDir: true,
                    size: 4096,
                    modTime: Int64(Date().timeIntervalSince1970),
                    mode: 0o755,
                    modeString: "drwxr-xr-x"
                )
            )
        }
        let parent = parentPOSIXPath(normalized)
        let entries = remoteTrees[conn.alias]?[parent] ?? []
        guard let entry = entries.first(where: { $0.path == normalized }) else {
            throw CoreError(
                code: -32007,
                message: "Path not found: \(normalized)",
                data: CoreErrorData(errorKey: CoreErrorKey.notFound.rawValue, path: normalized)
            )
        }
        return SFTPStatResult(entry: entry)
    }

    /// Creates a new directory in the mock remote filesystem.
    public func mkdirRemote(connectionId: String, path: String) async throws -> OKResult {
        let conn = try requireConnection(connectionId)
        let normalized = normalizePOSIXPath(path)
        let parent = parentPOSIXPath(normalized)
        let name = URL(fileURLWithPath: normalized).lastPathComponent
        var tree = remoteTrees[conn.alias] ?? [:]
        var siblings = tree[parent] ?? []
        if siblings.contains(where: { $0.path == normalized }) {
            throw CoreError(
                code: -32008,
                message: "Directory already exists: \(normalized)",
                data: CoreErrorData(errorKey: CoreErrorKey.alreadyExists.rawValue, path: normalized)
            )
        }
        let entry = FileEntry(
            name: name,
            path: normalized,
            isDir: true,
            size: 4096,
            modTime: Int64(Date().timeIntervalSince1970),
            mode: 0o755,
            modeString: "drwxr-xr-x"
        )
        siblings.append(entry)
        tree[parent] = siblings
        tree[normalized] = []
        remoteTrees[conn.alias] = tree
        return OKResult(ok: true)
    }

    /// Creates an empty file in the mock remote filesystem.
    public func createFileRemote(connectionId: String, path: String) async throws -> OKResult {
        let conn = try requireConnection(connectionId)
        let normalized = normalizePOSIXPath(path)
        let parent = parentPOSIXPath(normalized)
        let name = URL(fileURLWithPath: normalized).lastPathComponent
        var tree = remoteTrees[conn.alias] ?? [:]
        var siblings = tree[parent] ?? []
        if siblings.contains(where: { $0.path == normalized }) {
            throw CoreError(
                code: -32008,
                message: "File already exists: \(normalized)",
                data: CoreErrorData(errorKey: CoreErrorKey.alreadyExists.rawValue, path: normalized)
            )
        }
        siblings.append(
            FileEntry(
                name: name,
                path: normalized,
                isDir: false,
                size: 0,
                modTime: Int64(Date().timeIntervalSince1970),
                mode: 0o644,
                modeString: "-rw-r--r--"
            )
        )
        tree[parent] = siblings
        remoteTrees[conn.alias] = tree
        return OKResult(ok: true)
    }

    /// Renames a file or directory in the mock remote filesystem.
    public func renameRemote(connectionId: String, oldPath: String, newPath: String) async throws -> OKResult {
        let conn = try requireConnection(connectionId)
        let oldNorm = normalizePOSIXPath(oldPath)
        let newNorm = normalizePOSIXPath(newPath)
        let oldParent = parentPOSIXPath(oldNorm)
        let newParent = parentPOSIXPath(newNorm)
        var tree = remoteTrees[conn.alias] ?? [:]
        var siblings = tree[oldParent] ?? []
        guard let idx = siblings.firstIndex(where: { $0.path == oldNorm }) else {
            throw CoreError(
                code: -32007,
                message: "Path not found: \(oldNorm)",
                data: CoreErrorData(errorKey: CoreErrorKey.notFound.rawValue, path: oldNorm)
            )
        }
        var entry = siblings.remove(at: idx)
        entry.path = newNorm
        entry.name = URL(fileURLWithPath: newNorm).lastPathComponent
        tree[oldParent] = siblings
        var targetSiblings = tree[newParent] ?? []
        targetSiblings.append(entry)
        tree[newParent] = targetSiblings

        if entry.isDir {
            let children = tree.removeValue(forKey: oldNorm) ?? []
            tree[newNorm] = children.map { child in
                var updated = child
                updated.path = "\(newNorm)/\(child.name)"
                return updated
            }
        }
        remoteTrees[conn.alias] = tree
        return OKResult(ok: true)
    }

    /// Deletes one or more paths from the mock remote filesystem.
    public func deleteRemote(connectionId: String, paths: [String], recursive: Bool) async throws -> SFTPDeleteResult {
        let conn = try requireConnection(connectionId)
        var tree = remoteTrees[conn.alias] ?? [:]
        var deleted = 0
        for rawPath in paths {
            let norm = normalizePOSIXPath(rawPath)
            let parent = parentPOSIXPath(norm)
            if var siblings = tree[parent], let idx = siblings.firstIndex(where: { $0.path == norm }) {
                siblings.remove(at: idx)
                tree[parent] = siblings
                deleted += 1
            }
            if recursive {
                for key in tree.keys where key == norm || key.hasPrefix("\(norm)/") {
                    tree.removeValue(forKey: key)
                }
            }
        }
        remoteTrees[conn.alias] = tree
        return SFTPDeleteResult(deletedCount: deleted)
    }

    /// Updates POSIX permission bits and mode string in the mock remote filesystem.
    public func chmodRemote(connectionId: String, path: String, mode: UInt32) async throws -> OKResult {
        let conn = try requireConnection(connectionId)
        let norm = normalizePOSIXPath(path)
        let parent = parentPOSIXPath(norm)
        var tree = remoteTrees[conn.alias] ?? [:]
        guard var siblings = tree[parent], let idx = siblings.firstIndex(where: { $0.path == norm }) else {
            throw CoreError(
                code: -32007,
                message: "Path not found: \(norm)",
                data: CoreErrorData(errorKey: CoreErrorKey.notFound.rawValue, path: norm)
            )
        }
        siblings[idx].mode = mode & 0o7777
        siblings[idx].modeString = Self.formatPOSIXModeString(mode: mode, isDir: siblings[idx].isDir)
        tree[parent] = siblings
        remoteTrees[conn.alias] = tree
        return OKResult(ok: true)
    }

    /// Enqueues simulated transfers with live progress, rate limiting, and conflict prompts.
    public func enqueueTransfer(_ params: TransferEnqueueParams) async throws -> TransferEnqueueResult {
        let conn = try requireConnection(params.connectionId)
        batchCounter += 1
        let batchId = "batch-\(batchCounter)"
        var enqueued: [TransferEnqueuedItem] = []

        for item in params.items {
            itemCounter += 1
            let itemId = "item-\(itemCounter)"
            let entry = TransferEnqueuedItem(
                itemId: itemId,
                localPath: item.localPath,
                remotePath: item.remotePath,
                isDir: item.isDir,
                state: .queued
            )
            enqueued.append(entry)
            transferStates["\(batchId)::\(itemId)"] = MockTransferControlState()
        }

        let policy = params.defaultConflictPolicy ?? .ask
        let batchTask = Task { [weak self] in
            guard let self else { return }
            await self.runMockBatch(
                batchId: batchId,
                connection: conn,
                direction: params.direction,
                items: enqueued,
                defaultPolicy: policy
            )
        }
        transferTasks[batchId] = batchTask

        return TransferEnqueueResult(batchId: batchId, items: enqueued)
    }

    /// Writes a realistic local preview file inside `cacheDir` so macOS default apps can open it.
    public func downloadPreview(_ params: TransferDownloadPreviewParams) async throws -> TransferDownloadPreviewResult {
        let conn = try requireConnection(params.connectionId)
        let fm = FileManager.default
        let cacheURL = URL(fileURLWithPath: params.cacheDir, isDirectory: true)
        try fm.createDirectory(at: cacheURL, withIntermediateDirectories: true)
        let fileName = URL(fileURLWithPath: params.remotePath).lastPathComponent
        let destURL = cacheURL.appendingPathComponent(fileName)

        let sampleContent = """
        # SFTP UI Preview (Mock Mode)
        Host: \(conn.alias) (\(conn.user)@\(conn.hostName):\(conn.port))
        Remote Path: \(params.remotePath)
        Downloaded At: \(Date().ISO8601Format())

        This file was downloaded in read-only preview mode (no local-save sync-back watcher).
        """
        let data = Data(sampleContent.utf8)
        try data.write(to: destURL, options: .atomic)
        return TransferDownloadPreviewResult(localPath: destURL.path, size: Int64(data.count))
    }

    /// Resumes a paused mock conflict prompt with the user's decision.
    public func resolveConflict(_ params: TransferResolveConflictParams) async throws -> OKResult {
        if let continuation = pendingConflicts.removeValue(forKey: params.conflictId) {
            continuation.resume(returning: (params.action, params.applyToAll))
        }
        return OKResult(ok: true)
    }

    /// Applies pause, resume, cancel, or retry control actions to mock transfers.
    public func controlTransfer(_ params: TransferControlParams) async throws -> OKResult {
        let keys = transferStates.keys.filter { key in
            if let itemId = params.itemId, !itemId.isEmpty {
                return key == "\(params.batchId)::\(itemId)"
            }
            return key.hasPrefix("\(params.batchId)::")
        }
        for key in keys {
            switch params.action {
            case .pause:
                transferStates[key]?.paused = true
            case .resume, .retry:
                transferStates[key]?.paused = false
                transferStates[key]?.cancelled = false
            case .cancel:
                transferStates[key]?.cancelled = true
            }
        }
        return OKResult(ok: true)
    }

    /// Updates simulated global upload and download bandwidth limits in real time.
    public func setRateLimit(_ params: TransferRateLimitPayload) async throws -> TransferRateLimitPayload {
        rateLimit = TransferRateLimitPayload(
            uploadBytesPerSec: max(0, params.uploadBytesPerSec),
            downloadBytesPerSec: max(0, params.downloadBytesPerSec)
        )
        return rateLimit
    }

    /// Stores mock transfer concurrency, skip-unchanged, and tar archive options.
    public func setTransferOptions(_ params: TransferOptionsPayload) async throws -> TransferOptionsPayload {
        transferOptions = TransferOptionsPayload(
            maxConcurrentFiles: params.maxConcurrentFiles,
            skipUnchanged: params.skipUnchanged,
            mtimeToleranceSec: params.mtimeToleranceSec,
            compressFolderUpload: params.compressFolderUpload,
            archiveFolderDownload: params.archiveFolderDownload
        )
        return transferOptions
    }

    /// Stores mock SSH connection pool idle keep-alive options.
    public func setSSHPoolOptions(_ params: SSHPoolOptionsPayload) async throws -> SSHPoolOptionsPayload {
        poolOptions = SSHPoolOptionsPayload(keepAliveIdleSec: params.keepAliveIdleSec)
        return poolOptions
    }

    /// Configures mock diagnostics logging and seeds sample logs when enabled.
    public func setDiagnostics(_ params: SystemDiagnosticsPayload) async throws -> SystemDiagnosticsPayload {
        let dir = params.logDir.isEmpty ? "\(NSHomeDirectory())/Library/Logs/SFTPUI" : params.logDir
        diagnosticsConfig = SystemDiagnosticsPayload(enabled: params.enabled, logDir: dir)
        if params.enabled && mockLogFiles.isEmpty {
            seedMockDiagnosticLogs(in: dir)
        }
        return diagnosticsConfig
    }

    /// Returns mock diagnostic log summaries sorted descending by date.
    public func listDiagnosticLogs(_ params: SystemListLogsParams) async throws -> SystemListLogsResult {
        let dir = params.logDir.isEmpty ? diagnosticsConfig.logDir : params.logDir
        if diagnosticsConfig.enabled && mockLogFiles.isEmpty {
            seedMockDiagnosticLogs(in: dir)
        }
        return SystemListLogsResult(logDir: dir, files: mockLogFiles)
    }

    /// Returns tail text for a mock diagnostic log file.
    public func readDiagnosticLog(_ params: SystemReadLogParams) async throws -> SystemReadLogResult {
        let full = mockLogContents[params.path] ?? ""
        let maxBytes = max(256, params.maxBytes)
        let data = Data(full.utf8)
        if data.count > maxBytes {
            let tail = String(decoding: data.suffix(maxBytes), as: UTF8.self)
            return SystemReadLogResult(path: params.path, content: tail, truncated: true)
        }
        return SystemReadLogResult(path: params.path, content: full, truncated: false)
    }

    /// Clears all in-memory mock diagnostic logs.
    public func clearDiagnosticLogs(_ params: SystemClearLogsParams) async throws -> SystemClearLogsResult {
        let removed = mockLogFiles.count
        mockLogFiles.removeAll()
        mockLogContents.removeAll()
        return SystemClearLogsResult(removedCount: removed)
    }

    /// Populates realistic dated diagnostic logs for mock-mode inspection.
    private func seedMockDiagnosticLogs(in dir: String) {
        let today = "2026-12-11"
        let yesterday = "2026-12-10"
        let todayPath = "\(dir)/\(today).log"
        let yesterdayPath = "\(dir)/\(yesterday).log"
        let todayContent = """
        [2026-12-11T10:15:02Z] INFO  sshpool: connected alias=prod-web endpoint=deploy@10.0.1.24:22 auth=agent reused=false
        [2026-12-11T10:15:03Z] INFO  sftpfs: list path=/home/deploy entries=6 elapsed=18ms
        [2026-12-11T10:16:40Z] WARN  transfer: conflict detected remote=/home/deploy/README.md waiting_resolution
        [2026-12-11T10:16:44Z] INFO  transfer: resolved action=keep_both completed bytes=131072
        """
        let yesterdayContent = """
        [2026-12-10T18:42:10Z] INFO  sshpool: connected alias=staging-api endpoint=ubuntu@10.0.2.88:2222 auth=key reused=false
        [2026-12-10T18:43:05Z] ERROR archive: ERR_REMOTE_COMMAND_MISSING command=zip suggestion=tar.gz
        """
        mockLogContents[todayPath] = todayContent
        mockLogContents[yesterdayPath] = yesterdayContent
        mockLogFiles = [
            DiagnosticLogFile(date: today, path: todayPath, size: Int64(todayContent.utf8.count), entryCount: 4),
            DiagnosticLogFile(date: yesterday, path: yesterdayPath, size: Int64(yesterdayContent.utf8.count), entryCount: 2)
        ]
    }

    /// Simulates local or remote compression, reproducing `ERR_REMOTE_COMMAND_MISSING` on `staging-api` for `.zip`.
    public func compressArchive(_ params: ArchiveCompressParams) async throws -> ArchiveCompressResult {
        let outputName = params.outputName.hasSuffix(params.format.fileExtension)
            ? params.outputName
            : "\(params.outputName)\(params.format.fileExtension)"
        let workingDir = normalizePOSIXPath(params.workingDir)
        let outputPath = workingDir == "/" ? "/\(outputName)" : "\(workingDir)/\(outputName)"

        if params.scope == .remote {
            let conn = try requireConnection(params.connectionId ?? "")
            if conn.execUnsupported {
                throw CoreError(
                    code: -32011,
                    message: "Remote account does not permit shell execution",
                    data: CoreErrorData(
                        errorKey: CoreErrorKey.remoteExecUnsupported.rawValue,
                        detail: "subsystem request failed: sftp-only restricted account"
                    )
                )
            }
            if params.format == .zip && (conn.missingZip || params.targets.contains(where: { $0.lowercased().contains("nozip") })) {
                throw CoreError(
                    code: -32010,
                    message: "Remote command zip is not installed",
                    data: CoreErrorData(
                        errorKey: CoreErrorKey.remoteCommandMissing.rawValue,
                        detail: "sh: zip: command not found",
                        command: "zip",
                        suggestion: "tar.gz"
                    )
                )
            }
            var tree = remoteTrees[conn.alias] ?? [:]
            var siblings = tree[workingDir] ?? []
            siblings.removeAll { $0.path == outputPath }
            siblings.append(
                FileEntry(
                    name: outputName,
                    path: outputPath,
                    isDir: false,
                    size: 163_840,
                    modTime: Int64(Date().timeIntervalSince1970),
                    mode: 0o644,
                    modeString: "-rw-r--r--"
                )
            )
            tree[workingDir] = siblings
            remoteTrees[conn.alias] = tree
            return ArchiveCompressResult(outputPath: outputPath)
        } else {
            let outputURL = URL(fileURLWithPath: outputPath)
            try Data("Mock local archive for \(params.targets.joined(separator: ", "))\n".utf8)
                .write(to: outputURL, options: .atomic)
            return ArchiveCompressResult(outputPath: outputPath)
        }
    }

    /// Simulates archive extraction on local or remote targets.
    public func extractArchive(_ params: ArchiveExtractParams) async throws -> ArchiveExtractResult {
        let lower = params.archivePath.lowercased()
        guard lower.hasSuffix(".zip") || lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") || lower.hasSuffix(".tar") else {
            throw CoreError(
                code: -32012,
                message: "Unsupported archive format",
                data: CoreErrorData(
                    errorKey: CoreErrorKey.archiveUnsupportedFormat.rawValue,
                    path: params.archivePath
                )
            )
        }
        let dest = normalizePOSIXPath(params.destDir)
        if params.scope == .remote {
            let conn = try requireConnection(params.connectionId ?? "")
            if conn.execUnsupported {
                throw CoreError(
                    code: -32011,
                    message: "Remote account does not permit shell execution",
                    data: CoreErrorData(
                        errorKey: CoreErrorKey.remoteExecUnsupported.rawValue,
                        detail: "sftp-only chroot account"
                    )
                )
            }
            if lower.hasSuffix(".zip") && conn.missingZip {
                throw CoreError(
                    code: -32010,
                    message: "Remote command unzip is not installed",
                    data: CoreErrorData(
                        errorKey: CoreErrorKey.remoteCommandMissing.rawValue,
                        detail: "sh: unzip: command not found",
                        command: "unzip",
                        suggestion: "tar.gz"
                    )
                )
            }
            let baseName = URL(fileURLWithPath: params.archivePath).deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: ".tar", with: "")
            let extractedPath = dest == "/" ? "/\(baseName)-extracted" : "\(dest)/\(baseName)-extracted"
            var tree = remoteTrees[conn.alias] ?? [:]
            var siblings = tree[dest] ?? []
            if !siblings.contains(where: { $0.path == extractedPath }) {
                siblings.append(
                    FileEntry(
                        name: "\(baseName)-extracted",
                        path: extractedPath,
                        isDir: true,
                        size: 4096,
                        modTime: Int64(Date().timeIntervalSince1970),
                        mode: 0o755,
                        modeString: "drwxr-xr-x"
                    )
                )
                tree[dest] = siblings
                tree[extractedPath] = []
                remoteTrees[conn.alias] = tree
            }
        }
        return ArchiveExtractResult(destDir: dest)
    }

    /// Produces realistic directory diff results while emitting `diff.progress` events.
    public func compareDiff(_ params: DiffCompareParams) async throws -> DiffCompareResult {
        _ = try requireConnection(params.connectionId)
        scanCounter += 1
        let scanId = "scan-\(scanCounter)"
        let now = Int64(Date().timeIntervalSince1970)

        let steps = ["config", "src/api", "src/components", "assets"]
        for (idx, step) in steps.enumerated() {
            eventContinuation.yield(
                .diffProgress(
                    DiffProgressEvent(
                        scanId: scanId,
                        scannedLocal: (idx + 1) * 18,
                        scannedRemote: (idx + 1) * 16,
                        currentPath: step
                    )
                )
            )
            try? await Task.sleep(for: .milliseconds(35))
        }

        let localDir = params.localDir
        let remoteDir = normalizePOSIXPath(params.remoteDir)
        var items: [DiffItem] = [
            DiffItem(
                relativePath: "src/server.go",
                isDir: false,
                status: .localNewer,
                localMeta: TransferFileMeta(path: "\(localDir)/src/server.go", size: 8_420, modTime: now - 120, isDir: false),
                remoteMeta: TransferFileMeta(path: "\(remoteDir)/src/server.go", size: 7_980, modTime: now - 3_600, isDir: false)
            ),
            DiffItem(
                relativePath: "config/production.yaml",
                isDir: false,
                status: .remoteNewer,
                localMeta: TransferFileMeta(path: "\(localDir)/config/production.yaml", size: 1_920, modTime: now - 86_400, isDir: false),
                remoteMeta: TransferFileMeta(path: "\(remoteDir)/config/production.yaml", size: 2_048, modTime: now - 300, isDir: false)
            ),
            DiffItem(
                relativePath: "scripts/deploy.sh",
                isDir: false,
                status: .localOnly,
                localMeta: TransferFileMeta(path: "\(localDir)/scripts/deploy.sh", size: 3_120, modTime: now - 600, isDir: false),
                remoteMeta: nil
            ),
            DiffItem(
                relativePath: "logs/nginx-error.log",
                isDir: false,
                status: .remoteOnly,
                localMeta: nil,
                remoteMeta: TransferFileMeta(path: "\(remoteDir)/logs/nginx-error.log", size: 245_760, modTime: now - 45, isDir: false)
            ),
            DiffItem(
                relativePath: "assets/logo.png",
                isDir: false,
                status: .sizeMismatch,
                localMeta: TransferFileMeta(path: "\(localDir)/assets/logo.png", size: 42_100, modTime: now - 7_200, isDir: false),
                remoteMeta: TransferFileMeta(path: "\(remoteDir)/assets/logo.png", size: 41_890, modTime: now - 7_200, isDir: false)
            )
        ]

        if params.includeSame {
            items.append(
                DiffItem(
                    relativePath: "README.md",
                    isDir: false,
                    status: .same,
                    localMeta: TransferFileMeta(path: "\(localDir)/README.md", size: 4_096, modTime: now - 10_000, isDir: false),
                    remoteMeta: TransferFileMeta(path: "\(remoteDir)/README.md", size: 4_096, modTime: now - 10_000, isDir: false)
                )
            )
        }

        let filtered = items.filter { item in
            !params.ignorePatterns.contains(where: { pattern in
                !pattern.isEmpty && item.relativePath.localizedCaseInsensitiveContains(pattern)
            })
        }

        let summary = DiffSummary(
            totalCount: filtered.count + (params.includeSame ? 0 : 12),
            localOnlyCount: filtered.filter { $0.status == .localOnly }.count,
            remoteOnlyCount: filtered.filter { $0.status == .remoteOnly }.count,
            localNewerCount: filtered.filter { $0.status == .localNewer }.count,
            remoteNewerCount: filtered.filter { $0.status == .remoteNewer }.count,
            sizeMismatchCount: filtered.filter { $0.status == .sizeMismatch }.count,
            sameCount: params.includeSame ? filtered.filter { $0.status == .same }.count : 12
        )

        return DiffCompareResult(
            scanId: scanId,
            localDir: localDir,
            remoteDir: remoteDir,
            summary: summary,
            items: filtered
        )
    }

    // MARK: - Transfer Simulation Internals

    /// Runs a simulated batch of transfers, checking for conflicts and streaming progress updates.
    private func runMockBatch(
        batchId: String,
        connection: MockConnection,
        direction: TransferDirection,
        items: [TransferEnqueuedItem],
        defaultPolicy: ConflictPolicy
    ) async {
        for item in items {
            let stateKey = "\(batchId)::\(item.itemId)"
            let totalBytes: Int64 = max(128 * 1024, determineItemSize(item: item, direction: direction, connection: connection))

            var effectiveRemotePath = item.remotePath
            var effectiveLocalPath = item.localPath

            let targetExists = checkTargetExists(item: item, direction: direction, connection: connection)
            if targetExists {
                let decision = await resolveItemConflict(
                    batchId: batchId,
                    item: item,
                    direction: direction,
                    defaultPolicy: defaultPolicy,
                    totalBytes: totalBytes
                )
                switch decision {
                case .overwrite:
                    break
                case .skip:
                    emitState(
                        batchId: batchId,
                        itemId: item.itemId,
                        direction: direction,
                        localPath: effectiveLocalPath,
                        remotePath: effectiveRemotePath,
                        state: .skipped,
                        totalBytes: totalBytes,
                        transferredBytes: 0
                    )
                    continue
                case .keepBoth:
                    if direction == .upload {
                        effectiveRemotePath = appendCopySuffix(to: effectiveRemotePath)
                    } else {
                        effectiveLocalPath = appendCopySuffix(to: effectiveLocalPath)
                    }
                case .cancel:
                    emitState(
                        batchId: batchId,
                        itemId: item.itemId,
                        direction: direction,
                        localPath: effectiveLocalPath,
                        remotePath: effectiveRemotePath,
                        state: .cancelled,
                        totalBytes: totalBytes,
                        transferredBytes: 0
                    )
                    return
                }
            }

            emitState(
                batchId: batchId,
                itemId: item.itemId,
                direction: direction,
                localPath: effectiveLocalPath,
                remotePath: effectiveRemotePath,
                state: .running,
                totalBytes: totalBytes,
                transferredBytes: 0
            )

            var transferred: Int64 = 0
            var wasPaused = false

            while transferred < totalBytes {
                if Task.isCancelled || transferStates[stateKey]?.cancelled == true {
                    emitState(
                        batchId: batchId,
                        itemId: item.itemId,
                        direction: direction,
                        localPath: effectiveLocalPath,
                        remotePath: effectiveRemotePath,
                        state: .cancelled,
                        totalBytes: totalBytes,
                        transferredBytes: transferred
                    )
                    return
                }

                if transferStates[stateKey]?.paused == true {
                    if !wasPaused {
                        wasPaused = true
                        emitState(
                            batchId: batchId,
                            itemId: item.itemId,
                            direction: direction,
                            localPath: effectiveLocalPath,
                            remotePath: effectiveRemotePath,
                            state: .paused,
                            totalBytes: totalBytes,
                            transferredBytes: transferred
                        )
                    }
                    try? await Task.sleep(for: .milliseconds(120))
                    continue
                } else if wasPaused {
                    wasPaused = false
                    emitState(
                        batchId: batchId,
                        itemId: item.itemId,
                        direction: direction,
                        localPath: effectiveLocalPath,
                        remotePath: effectiveRemotePath,
                        state: .running,
                        totalBytes: totalBytes,
                        transferredBytes: transferred
                    )
                }

                let limit = direction == .upload ? rateLimit.uploadBytesPerSec : rateLimit.downloadBytesPerSec
                let simulatedSpeed: Int64 = limit > 0 ? limit : 4 * 1024 * 1024
                let stepBytes = max(16 * 1024, simulatedSpeed / 8)
                transferred = min(totalBytes, transferred + stepBytes)

                eventContinuation.yield(
                    .transferProgress(
                        TransferProgressEvent(
                            batchId: batchId,
                            itemId: item.itemId,
                            transferredBytes: transferred,
                            totalBytes: totalBytes,
                            speedBytesPerSec: simulatedSpeed
                        )
                    )
                )
                try? await Task.sleep(for: .milliseconds(110))
            }

            commitCompletedMockTransfer(
                connection: connection,
                direction: direction,
                localPath: effectiveLocalPath,
                remotePath: effectiveRemotePath,
                isDir: item.isDir,
                size: totalBytes
            )

            emitState(
                batchId: batchId,
                itemId: item.itemId,
                direction: direction,
                localPath: effectiveLocalPath,
                remotePath: effectiveRemotePath,
                state: .completed,
                totalBytes: totalBytes,
                transferredBytes: totalBytes
            )
        }
        batchPolicies.removeValue(forKey: batchId)
    }

    /// Emits a `transfer.conflict` event and suspends until `transfer.resolveConflict` is invoked.
    private func resolveItemConflict(
        batchId: String,
        item: TransferEnqueuedItem,
        direction: TransferDirection,
        defaultPolicy: ConflictPolicy,
        totalBytes: Int64
    ) async -> ConflictAction {
        if let batchPolicy = batchPolicies[batchId] {
            return batchPolicy
        }
        switch defaultPolicy {
        case .overwrite: return .overwrite
        case .skip: return .skip
        case .keepBoth: return .keepBoth
        case .ask: break
        }

        emitState(
            batchId: batchId,
            itemId: item.itemId,
            direction: direction,
            localPath: item.localPath,
            remotePath: item.remotePath,
            state: .waitingConflict,
            totalBytes: totalBytes,
            transferredBytes: 0
        )

        conflictCounter += 1
        let conflictId = "conf-\(conflictCounter)"
        let now = Int64(Date().timeIntervalSince1970)
        let sourceMeta = TransferFileMeta(
            path: direction == .upload ? item.localPath : item.remotePath,
            size: totalBytes,
            modTime: now,
            isDir: item.isDir
        )
        let targetMeta = TransferFileMeta(
            path: direction == .upload ? item.remotePath : item.localPath,
            size: max(1024, totalBytes - 12_288),
            modTime: now - 3_600,
            isDir: item.isDir
        )

        let (action, applyToAll) = await withCheckedContinuation { (continuation: CheckedContinuation<(ConflictAction, Bool), Never>) in
            pendingConflicts[conflictId] = continuation
            eventContinuation.yield(
                .transferConflict(
                    TransferConflictEvent(
                        conflictId: conflictId,
                        batchId: batchId,
                        itemId: item.itemId,
                        direction: direction,
                        source: sourceMeta,
                        target: targetMeta
                    )
                )
            )
        }

        if applyToAll {
            batchPolicies[batchId] = action
        }
        return action
    }

    /// Checks whether the transfer destination already exists to trigger realistic conflict flows.
    private func checkTargetExists(
        item: TransferEnqueuedItem,
        direction: TransferDirection,
        connection: MockConnection
    ) -> Bool {
        if direction == .upload {
            let norm = normalizePOSIXPath(item.remotePath)
            let parent = parentPOSIXPath(norm)
            return remoteTrees[connection.alias]?[parent]?.contains(where: { $0.path == norm }) == true
        } else {
            return FileManager.default.fileExists(atPath: item.localPath)
        }
    }

    /// Writes a completed mock transfer into the virtual remote tree or local filesystem.
    private func commitCompletedMockTransfer(
        connection: MockConnection,
        direction: TransferDirection,
        localPath: String,
        remotePath: String,
        isDir: Bool,
        size: Int64
    ) {
        if direction == .upload {
            let norm = normalizePOSIXPath(remotePath)
            let parent = parentPOSIXPath(norm)
            let name = URL(fileURLWithPath: norm).lastPathComponent
            var tree = remoteTrees[connection.alias] ?? [:]
            var siblings = tree[parent] ?? []
            siblings.removeAll { $0.path == norm }
            siblings.append(
                FileEntry(
                    name: name,
                    path: norm,
                    isDir: isDir,
                    size: size,
                    modTime: Int64(Date().timeIntervalSince1970),
                    mode: isDir ? 0o755 : 0o644,
                    modeString: isDir ? "drwxr-xr-x" : "-rw-r--r--"
                )
            )
            tree[parent] = siblings
            if isDir && tree[norm] == nil {
                tree[norm] = []
            }
            remoteTrees[connection.alias] = tree
        } else {
            let destURL = URL(fileURLWithPath: localPath)
            let fm = FileManager.default
            if isDir {
                try? fm.createDirectory(at: destURL, withIntermediateDirectories: true)
            } else {
                try? fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let content = "Downloaded from mock remote \(remotePath) at \(Date().ISO8601Format())\n"
                try? Data(content.utf8).write(to: destURL, options: .atomic)
            }
        }
    }

    /// Emits a `transfer.stateChanged` event onto the event stream.
    private func emitState(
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
        eventContinuation.yield(
            .transferStateChanged(
                TransferStateChangedEvent(
                    batchId: batchId,
                    itemId: itemId,
                    direction: direction,
                    localPath: localPath,
                    remotePath: remotePath,
                    state: state,
                    totalBytes: totalBytes,
                    transferredBytes: transferredBytes,
                    error: error,
                    errorKey: errorKey
                )
            )
        )
    }

    // MARK: - Helpers & Seed Data

    /// Resolves a connection or throws `ERR_CONNECTION_NOT_FOUND`.
    private func requireConnection(_ connectionId: String) throws -> MockConnection {
        guard let conn = connections[connectionId] else {
            throw CoreError(
                code: -32004,
                message: "Connection not found: \(connectionId)",
                data: CoreErrorData(
                    errorKey: CoreErrorKey.connectionNotFound.rawValue,
                    connectionId: connectionId
                )
            )
        }
        return conn
    }

    /// Determines a realistic simulated byte size for an enqueued item.
    private func determineItemSize(item: TransferEnqueuedItem, direction: TransferDirection, connection: MockConnection) -> Int64 {
        if direction == .upload {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: item.localPath),
               let fileSize = attrs[.size] as? NSNumber {
                return max(64 * 1024, fileSize.int64Value)
            }
            return 1_572_864
        } else {
            let norm = normalizePOSIXPath(item.remotePath)
            let parent = parentPOSIXPath(norm)
            if let entry = remoteTrees[connection.alias]?[parent]?.first(where: { $0.path == norm }) {
                return max(64 * 1024, entry.size)
            }
            return 1_048_576
        }
    }

    /// Appends a `(copy)` suffix before the file extension for `keep_both` resolutions.
    private func appendCopySuffix(to path: String) -> String {
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent().path
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        let renamed = ext.isEmpty ? "\(stem) (copy)" : "\(stem) (copy).\(ext)"
        return dir == "/" ? "/\(renamed)" : "\(dir)/\(renamed)"
    }

    /// Normalizes a POSIX path string by collapsing duplicate slashes and removing trailing slashes.
    private func normalizePOSIXPath(_ path: String) -> String {
        var cleaned = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { return "/" }
        if !cleaned.hasPrefix("/") { cleaned = "/\(cleaned)" }
        while cleaned.contains("//") {
            cleaned = cleaned.replacingOccurrences(of: "//", with: "/")
        }
        if cleaned.count > 1 && cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }
        return cleaned
    }

    /// Computes the parent POSIX directory of a normalized path.
    private func parentPOSIXPath(_ path: String) -> String {
        let norm = normalizePOSIXPath(path)
        if norm == "/" { return "/" }
        let parent = (norm as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    /// Formats a POSIX permission integer into a 10-character mode string like `-rw-r--r--`.
    private static func formatPOSIXModeString(mode: UInt32, isDir: Bool) -> String {
        let prefix = isDir ? "d" : "-"
        let bits: [(UInt32, String)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x")
        ]
        return prefix + bits.map { (mode & $0.0) != 0 ? $0.1 : "-" }.joined()
    }

    /// Builds initial mock directory trees for seeded SSH config hosts.
    private static func buildInitialTrees() -> [String: [String: [FileEntry]]] {
        [
            "prod-web": buildDefaultTreeForHost(homeDir: "/home/deploy"),
            "staging-api": buildDefaultTreeForHost(homeDir: "/home/ubuntu"),
            "db-bastion": buildDefaultTreeForHost(homeDir: "/home/ops"),
            "legacy-sftp-only": buildDefaultTreeForHost(homeDir: "/home/partner"),
            "new-edge-node": buildDefaultTreeForHost(homeDir: "/home/admin")
        ]
    }

    /// Constructs a realistic POSIX remote directory hierarchy rooted at `/` and `homeDir`.
    private static func buildDefaultTreeForHost(homeDir: String) -> [String: [FileEntry]] {
        let now = Int64(Date().timeIntervalSince1970)
        let userDirName = URL(fileURLWithPath: homeDir).lastPathComponent
        return [
            "/": [
                FileEntry(name: "etc", path: "/etc", isDir: true, size: 4096, modTime: now - 86_400, mode: 0o755, modeString: "drwxr-xr-x"),
                FileEntry(name: "home", path: "/home", isDir: true, size: 4096, modTime: now - 86_400, mode: 0o755, modeString: "drwxr-xr-x"),
                FileEntry(name: "srv", path: "/srv", isDir: true, size: 4096, modTime: now - 43_200, mode: 0o755, modeString: "drwxr-xr-x"),
                FileEntry(name: "var", path: "/var", isDir: true, size: 4096, modTime: now - 10_000, mode: 0o755, modeString: "drwxr-xr-x")
            ],
            "/home": [
                FileEntry(name: userDirName, path: homeDir, isDir: true, size: 4096, modTime: now - 3_600, mode: 0o755, modeString: "drwxr-xr-x")
            ],
            homeDir: [
                FileEntry(name: ".bashrc", path: "\(homeDir)/.bashrc", isDir: false, size: 3_771, modTime: now - 600_000, mode: 0o644, modeString: "-rw-r--r--"),
                FileEntry(name: ".env", path: "\(homeDir)/.env", isDir: false, size: 512, modTime: now - 7_200, mode: 0o600, modeString: "-rw-------"),
                FileEntry(name: "releases", path: "\(homeDir)/releases", isDir: true, size: 4096, modTime: now - 1_800, mode: 0o755, modeString: "drwxr-xr-x"),
                FileEntry(name: "app-bundle.tar.gz", path: "\(homeDir)/app-bundle.tar.gz", isDir: false, size: 4_812_900, modTime: now - 900, mode: 0o644, modeString: "-rw-r--r--"),
                FileEntry(name: "deploy.sh", path: "\(homeDir)/deploy.sh", isDir: false, size: 2_480, modTime: now - 2_400, mode: 0o755, modeString: "-rwxr-xr-x"),
                FileEntry(name: "README.md", path: "\(homeDir)/README.md", isDir: false, size: 4_096, modTime: now - 12_000, mode: 0o644, modeString: "-rw-r--r--")
            ],
            "\(homeDir)/releases": [
                FileEntry(name: "v1.4.2.zip", path: "\(homeDir)/releases/v1.4.2.zip", isDir: false, size: 12_582_912, modTime: now - 86_400, mode: 0o644, modeString: "-rw-r--r--"),
                FileEntry(name: "notes.txt", path: "\(homeDir)/releases/notes.txt", isDir: false, size: 1_240, modTime: now - 1_200, mode: 0o644, modeString: "-rw-r--r--")
            ],
            "/etc": [
                FileEntry(name: "nginx", path: "/etc/nginx", isDir: true, size: 4096, modTime: now - 50_000, mode: 0o755, modeString: "drwxr-xr-x")
            ],
            "/etc/nginx": [
                FileEntry(name: "nginx.conf", path: "/etc/nginx/nginx.conf", isDir: false, size: 2_480, modTime: now - 14_400, mode: 0o644, modeString: "-rw-r--r--"),
                FileEntry(name: "sites-enabled", path: "/etc/nginx/sites-enabled", isDir: true, isSymlink: true, linkTarget: "/etc/nginx/sites-available", size: 4096, modTime: now - 14_400, mode: 0o777, modeString: "lrwxrwxrwx")
            ],
            "/etc/nginx/sites-enabled": [
                FileEntry(name: "default.conf", path: "/etc/nginx/sites-enabled/default.conf", isDir: false, size: 1_640, modTime: now - 14_400, mode: 0o644, modeString: "-rw-r--r--")
            ],
            "/srv": [
                FileEntry(name: "proj", path: "/srv/proj", isDir: true, size: 4096, modTime: now - 1_000, mode: 0o755, modeString: "drwxr-xr-x")
            ],
            "/srv/proj": [
                FileEntry(name: "src", path: "/srv/proj/src", isDir: true, size: 4096, modTime: now - 1_000, mode: 0o755, modeString: "drwxr-xr-x"),
                FileEntry(name: "docker-compose.yml", path: "/srv/proj/docker-compose.yml", isDir: false, size: 1_840, modTime: now - 2_000, mode: 0o644, modeString: "-rw-r--r--")
            ],
            "/srv/proj/src": [
                FileEntry(name: "main.go", path: "/srv/proj/src/main.go", isDir: false, size: 4_096, modTime: now - 1_000, mode: 0o644, modeString: "-rw-r--r--")
            ],
            "/var": [
                FileEntry(name: "www", path: "/var/www", isDir: true, size: 4096, modTime: now - 4_000, mode: 0o755, modeString: "drwxr-xr-x")
            ],
            "/var/www": [
                FileEntry(name: "index.html", path: "/var/www/index.html", isDir: false, size: 6_144, modTime: now - 3_200, mode: 0o644, modeString: "-rw-r--r--"),
                FileEntry(name: "static", path: "/var/www/static", isDir: true, size: 4096, modTime: now - 3_200, mode: 0o755, modeString: "drwxr-xr-x")
            ],
            "/var/www/static": [
                FileEntry(name: "app.css", path: "/var/www/static/app.css", isDir: false, size: 18_432, modTime: now - 3_200, mode: 0o644, modeString: "-rw-r--r--")
            ]
        ]
    }
}
