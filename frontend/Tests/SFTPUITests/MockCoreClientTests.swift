import Foundation
import Testing
@testable import SFTPUI

/// Integration unit tests exercising `MockCoreClient` end-to-end workflows.
struct MockCoreClientTests {
    /// Verifies ping, SSH config enumeration, connection pooling reuse, and reference-counted disconnect.
    @Test
    func connectPoolingAndDisconnectWorkflow() async throws {
        let client = MockCoreClient()
        let ping = try await client.start()
        #expect(ping.protocolVersion == "1.0")

        let hosts = try await client.listConfigHosts()
        #expect(hosts.contains(where: { $0.alias == "prod-web" }))
        #expect(hosts.contains(where: { $0.alias == "staging-api" }))

        let first = try await client.connect(SSHConnectParams(hostKey: "config:prod-web", alias: "prod-web"))
        #expect(first.reused == false)
        #expect(first.homeDir == "/home/deploy")

        let second = try await client.connect(SSHConnectParams(hostKey: "config:prod-web", alias: "prod-web"))
        #expect(second.reused == true)
        #expect(second.connectionId == first.connectionId)

        let release1 = try await client.disconnect(connectionId: first.connectionId)
        #expect(release1.disconnected == false)
        #expect(release1.remainingRefs == 1)

        let release2 = try await client.disconnect(connectionId: first.connectionId)
        #expect(release2.disconnected == true)
        #expect(release2.remainingRefs == 0)

        await client.shutdown()
    }

    /// Verifies remote CRUD (`list`, `mkdir`, `createFile`, `rename`, `chmod`, `delete`) in `MockCoreClient`.
    @Test
    func remoteFilesystemCRUDWorkflow() async throws {
        let client = MockCoreClient()
        _ = try await client.start()
        let conn = try await client.connect(SSHConnectParams(hostKey: "config:prod-web", alias: "prod-web"))

        let hiddenOff = try await client.listRemote(connectionId: conn.connectionId, path: conn.homeDir, showHidden: false)
        #expect(!hiddenOff.entries.contains(where: { $0.name == ".env" }))

        let hiddenOn = try await client.listRemote(connectionId: conn.connectionId, path: conn.homeDir, showHidden: true)
        #expect(hiddenOn.entries.contains(where: { $0.name == ".env" }))

        _ = try await client.mkdirRemote(connectionId: conn.connectionId, path: "\(conn.homeDir)/testdir")
        _ = try await client.createFileRemote(connectionId: conn.connectionId, path: "\(conn.homeDir)/testdir/hello.txt")
        _ = try await client.renameRemote(
            connectionId: conn.connectionId,
            oldPath: "\(conn.homeDir)/testdir/hello.txt",
            newPath: "\(conn.homeDir)/testdir/renamed.txt"
        )
        _ = try await client.chmodRemote(connectionId: conn.connectionId, path: "\(conn.homeDir)/testdir/renamed.txt", mode: 0o755)

        let stat = try await client.statRemote(connectionId: conn.connectionId, path: "\(conn.homeDir)/testdir/renamed.txt")
        #expect(stat.entry.mode == 0o755)
        #expect(stat.entry.modeString == "-rwxr-xr-x")

        let del = try await client.deleteRemote(connectionId: conn.connectionId, paths: ["\(conn.homeDir)/testdir"], recursive: true)
        #expect(del.deletedCount == 1)

        await client.shutdown()
    }

    /// Verifies `ERR_REMOTE_COMMAND_MISSING` on `staging-api` for `.zip` and fallback success with `.tar.gz`.
    @Test
    func missingZipCommandErrorAndTarGzFallback() async throws {
        let client = MockCoreClient()
        _ = try await client.start()
        let conn = try await client.connect(SSHConnectParams(hostKey: "config:staging-api", alias: "staging-api"))

        do {
            _ = try await client.compressArchive(
                ArchiveCompressParams(
                    scope: .remote,
                    connectionId: conn.connectionId,
                    workingDir: conn.homeDir,
                    targets: ["deploy.sh"],
                    outputName: "deploy.zip",
                    format: .zip
                )
            )
            Issue.record("Expected ERR_REMOTE_COMMAND_MISSING when zipping on staging-api")
        } catch let error as CoreError {
            #expect(error.code == -32010)
            #expect(error.errorKey == .remoteCommandMissing)
            #expect(error.data?.command == "zip")
            #expect(error.data?.suggestion == "tar.gz")
        }

        let tarResult = try await client.compressArchive(
            ArchiveCompressParams(
                scope: .remote,
                connectionId: conn.connectionId,
                workingDir: conn.homeDir,
                targets: ["deploy.sh"],
                outputName: "deploy.tar.gz",
                format: .tarGz
            )
        )
        #expect(tarResult.outputPath == "\(conn.homeDir)/deploy.tar.gz")

        await client.shutdown()
    }

    /// Verifies transfer conflict event emission, `resolveConflict`, rate-limit update, and completion.
    @Test
    func transferConflictResolutionAndRateLimit() async throws {
        let client = MockCoreClient()
        _ = try await client.start()
        let conn = try await client.connect(SSHConnectParams(hostKey: "config:prod-web", alias: "prod-web"))

        let limit = try await client.setRateLimit(
            TransferRateLimitPayload(uploadBytesPerSec: 1_048_576, downloadBytesPerSec: 2_097_152)
        )
        #expect(limit.uploadBytesPerSec == 1_048_576)
        #expect(limit.downloadBytesPerSec == 2_097_152)

        // Upload onto an existing remote path (`README.md`) to trigger `transfer.conflict`
        let batch = try await client.enqueueTransfer(
            TransferEnqueueParams(
                connectionId: conn.connectionId,
                direction: .upload,
                items: [
                    TransferEnqueueItem(
                        localPath: "/tmp/README.md",
                        remotePath: "\(conn.homeDir)/README.md",
                        isDir: false
                    )
                ],
                defaultConflictPolicy: .ask
            )
        )
        #expect(batch.items.count == 1)

        var sawConflict = false
        var sawCompleted = false

        for await event in client.events {
            switch event {
            case .transferConflict(let conflict):
                sawConflict = true
                _ = try await client.resolveConflict(
                    TransferResolveConflictParams(
                        conflictId: conflict.conflictId,
                        action: .keepBoth,
                        applyToAll: false
                    )
                )
            case .transferStateChanged(let stateEvent) where stateEvent.batchId == batch.batchId:
                if stateEvent.state == .completed {
                    sawCompleted = true
                    #expect(stateEvent.remotePath.contains("(copy)"))
                    break
                }
            default:
                continue
            }
            if sawCompleted {
                break
            }
        }

        #expect(sawConflict == true)
        #expect(sawCompleted == true)

        await client.shutdown()
    }

    /// Verifies `transfer.downloadPreview` writes a real temporary file and `diff.compare` returns structured diffs.
    @Test
    func previewDownloadAndDiffCompare() async throws {
        let client = MockCoreClient()
        _ = try await client.start()
        let conn = try await client.connect(SSHConnectParams(hostKey: "config:prod-web", alias: "prod-web"))

        let tempCache = FileManager.default.temporaryDirectory
            .appendingPathComponent("sftpui-preview-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempCache) }

        let preview = try await client.downloadPreview(
            TransferDownloadPreviewParams(
                connectionId: conn.connectionId,
                remotePath: "\(conn.homeDir)/README.md",
                cacheDir: tempCache.path
            )
        )
        #expect(FileManager.default.fileExists(atPath: preview.localPath))
        #expect(preview.size > 0)

        let diff = try await client.compareDiff(
            DiffCompareParams(
                connectionId: conn.connectionId,
                localDir: "/tmp/local-proj",
                remoteDir: "/srv/proj",
                ignorePatterns: PersistedAppState.defaultIgnorePatterns,
                mtimeToleranceSec: 2,
                includeSame: true
            )
        )
        #expect(!diff.items.isEmpty)
        #expect(diff.summary.localNewerCount >= 1)
        #expect(diff.summary.remoteNewerCount >= 1)

        await client.shutdown()
    }

    /// Verifies `ssh.hostKeyPrompt` event emission and `ssh.respondHostKey` acceptance workflow.
    @Test
    func hostKeyPromptAcceptanceWorkflow() async throws {
        let client = MockCoreClient()
        _ = try await client.start()

        let responderTask: Task<HostKeyPromptEvent?, Never> = Task {
            for await event in client.events {
                if case .sshHostKeyPrompt(let prompt) = event {
                    _ = try? await client.respondHostKey(
                        SSHRespondHostKeyParams(promptId: prompt.promptId, accept: true, saveToKnownHosts: true)
                    )
                    return prompt
                }
            }
            return nil
        }

        let conn = try await client.connect(
            SSHConnectParams(hostKey: "config:new-edge-node", alias: "new-edge-node", trustUnknownHost: false)
        )
        let receivedPrompt = await responderTask.value
        #expect(receivedPrompt != nil)
        #expect(receivedPrompt?.mismatch == false)
        #expect(conn.resolvedHost == "203.0.113.42")

        await client.shutdown()
    }

    /// Verifies `ProcessCoreClient` NDJSON JSON-RPC 2.0 framing, `system.ping` handshake, event parsing, and shutdown over real Pipes.
    @Test
    func processCoreClientNDJSONPipeHandshake() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sftpui-rpc-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let scriptURL = tempDir.appendingPathComponent("fake-sftp-core.sh")
        let script = """
        #!/bin/sh
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id":"\\([^"]*\\)".*/\\1/p')
          case "$line" in
            *'"method":"system.ping"'*)
              printf '{"jsonrpc":"2.0","id":"%s","result":{"version":"0.1.0-test","protocolVersion":"1.0","pid":999}}\\n' "$id"
              printf '{"jsonrpc":"2.0","method":"connection.stateChanged","params":{"connectionId":"conn-pipe","state":"connected","reason":""}}\\n'
              ;;
            *'"method":"ssh.listConfigHosts"'*)
              printf '{"jsonrpc":"2.0","id":"%s","result":{"hosts":[{"alias":"pipe-host","hostName":"127.0.0.1","user":"tester","port":2222}]}}\\n' "$id"
              ;;
          esac
        done
        """
        try Data(script.utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let client = ProcessCoreClient(binaryPath: scriptURL.path)
        let ping = try await client.start()
        #expect(ping.version == "0.1.0-test")
        #expect(ping.protocolVersion == "1.0")
        #expect(ping.pid == 999)

        let hosts = try await client.listConfigHosts()
        #expect(hosts.count == 1)
        #expect(hosts[0].alias == "pipe-host")
        #expect(hosts[0].port == 2222)

        var receivedEvent: ConnectionStateChangedEvent?
        for await event in client.events {
            if case .connectionStateChanged(let stateEvent) = event {
                receivedEvent = stateEvent
                break
            }
        }
        #expect(receivedEvent?.connectionId == "conn-pipe")
        #expect(receivedEvent?.state == .connected)

        await client.shutdown()
    }
}
