import Foundation
import Testing
@testable import SFTPUI

/// Unit tests verifying exact JSON-RPC Codable conformance against payloads from `docs/protocol.md`.
struct ProtocolCodableTests {
    /// Verifies `FileEntry` decoding and encoding against the exact specification example.
    @Test
    func fileEntryExactPayloadRoundTrip() throws {
        let json = """
        {
          "name": "nginx.conf",
          "path": "/etc/nginx/nginx.conf",
          "isDir": false,
          "isSymlink": false,
          "linkTarget": "",
          "size": 2480,
          "modTime": 1733900120,
          "mode": 420,
          "modeString": "-rw-r--r--"
        }
        """
        let decoded = try JSONDecoder().decode(FileEntry.self, from: Data(json.utf8))
        #expect(decoded.name == "nginx.conf")
        #expect(decoded.path == "/etc/nginx/nginx.conf")
        #expect(decoded.isDir == false)
        #expect(decoded.isSymlink == false)
        #expect(decoded.linkTarget == "")
        #expect(decoded.size == 2480)
        #expect(decoded.modTime == 1733900120)
        #expect(decoded.mode == 420)
        #expect(decoded.modeString == "-rw-r--r--")

        let reencoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(FileEntry.self, from: reencoded)
        #expect(roundTripped == decoded)
    }

    /// Verifies `SSHConfigHost` decoding and encoding against the exact specification example.
    @Test
    func sshConfigHostExactPayloadRoundTrip() throws {
        let json = """
        {
          "alias": "prod-web",
          "hostName": "10.0.1.24",
          "user": "deploy",
          "port": 22,
          "identityFiles": ["/Users/syn/.ssh/id_ed25519"],
          "proxyJump": "bastion",
          "sourceFile": "/Users/syn/.ssh/config"
        }
        """
        let decoded = try JSONDecoder().decode(SSHConfigHost.self, from: Data(json.utf8))
        #expect(decoded.alias == "prod-web")
        #expect(decoded.hostName == "10.0.1.24")
        #expect(decoded.user == "deploy")
        #expect(decoded.port == 22)
        #expect(decoded.identityFiles == ["/Users/syn/.ssh/id_ed25519"])
        #expect(decoded.proxyJump == "bastion")
        #expect(decoded.sourceFile == "/Users/syn/.ssh/config")

        let reencoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(SSHConfigHost.self, from: reencoded)
        #expect(roundTripped == decoded)
    }

    /// Verifies `DiffItem` and `DiffSummary` decoding against the exact `docs/protocol.md` payload.
    @Test
    func diffItemAndSummaryExactPayloadRoundTrip() throws {
        let itemJSON = """
        {
          "relativePath": "src/main.go",
          "isDir": false,
          "status": "local_newer",
          "localMeta": {
            "path": "/Users/syn/proj/src/main.go",
            "size": 4210,
            "modTime": 1733900120,
            "isDir": false
          },
          "remoteMeta": {
            "path": "/srv/proj/src/main.go",
            "size": 4096,
            "modTime": 1733899000,
            "isDir": false
          }
        }
        """
        let item = try JSONDecoder().decode(DiffItem.self, from: Data(itemJSON.utf8))
        #expect(item.relativePath == "src/main.go")
        #expect(item.isDir == false)
        #expect(item.status == .localNewer)
        #expect(item.localMeta?.size == 4210)
        #expect(item.remoteMeta?.size == 4096)

        let summaryJSON = """
        {
          "totalCount": 12,
          "localOnlyCount": 2,
          "remoteOnlyCount": 1,
          "localNewerCount": 3,
          "remoteNewerCount": 0,
          "sizeMismatchCount": 0,
          "sameCount": 6
        }
        """
        let summary = try JSONDecoder().decode(DiffSummary.self, from: Data(summaryJSON.utf8))
        #expect(summary.totalCount == 12)
        #expect(summary.localOnlyCount == 2)
        #expect(summary.remoteOnlyCount == 1)
        #expect(summary.localNewerCount == 3)
        #expect(summary.sameCount == 6)

        let reencoded = try JSONEncoder().encode(item)
        #expect(try JSONDecoder().decode(DiffItem.self, from: reencoded) == item)
    }

    /// Verifies `transfer.conflict` notification decoding via `CoreEvent.decode`.
    @Test
    func transferConflictEventDecoding() throws {
        let paramsJSON = """
        {
          "conflictId": "conf-1",
          "batchId": "batch-1",
          "itemId": "item-1",
          "direction": "upload",
          "source": {
            "path": "/Users/syn/Desktop/app.zip",
            "size": 1048576,
            "modTime": 1733900200,
            "isDir": false
          },
          "target": {
            "path": "/var/www/app.zip",
            "size": 900000,
            "modTime": 1733800000,
            "isDir": false
          }
        }
        """
        let event = try CoreEvent.decode(method: "transfer.conflict", paramsData: Data(paramsJSON.utf8))
        guard case .transferConflict(let conflict) = event else {
            Issue.record("Expected transferConflict event")
            return
        }
        #expect(conflict.conflictId == "conf-1")
        #expect(conflict.batchId == "batch-1")
        #expect(conflict.itemId == "item-1")
        #expect(conflict.direction == .upload)
        #expect(conflict.source.size == 1048576)
        #expect(conflict.target.path == "/var/www/app.zip")
        #expect(conflict.target.size == 900000)
    }

    /// Verifies `ERR_REMOTE_COMMAND_MISSING` JSON-RPC error decoding with `command`, `suggestion`, and `detail`.
    @Test
    func remoteCommandMissingErrorDecoding() throws {
        let errorJSON = """
        {
          "code": -32010,
          "message": "Remote command zip is not installed",
          "data": {
            "errorKey": "ERR_REMOTE_COMMAND_MISSING",
            "command": "zip",
            "suggestion": "tar.gz",
            "detail": "sh: zip: command not found"
          }
        }
        """
        let coreError = try JSONDecoder().decode(CoreError.self, from: Data(errorJSON.utf8))
        #expect(coreError.code == -32010)
        #expect(coreError.message == "Remote command zip is not installed")
        #expect(coreError.errorKey == .remoteCommandMissing)
        #expect(coreError.data?.command == "zip")
        #expect(coreError.data?.suggestion == "tar.gz")
        #expect(coreError.data?.detail == "sh: zip: command not found")
        #expect(coreError.errorDescription?.contains("tar.gz") == true)
    }

    /// Verifies decoding of all remaining async notification event frames from `docs/protocol.md`.
    @Test
    func allAsyncEventFramesDecodeAccurately() throws {
        let hostKeyJSON = """
        {
          "promptId": "hk-1",
          "hostName": "10.0.1.24:22",
          "keyType": "ssh-ed25519",
          "fingerprint": "SHA256:abcdef123456...",
          "mismatch": false
        }
        """
        let stateJSON = """
        {
          "batchId": "batch-1",
          "itemId": "item-1",
          "direction": "upload",
          "localPath": "/Users/syn/Desktop/app.zip",
          "remotePath": "/var/www/app.zip",
          "state": "running",
          "totalBytes": 1048576,
          "transferredBytes": 0,
          "error": "",
          "errorKey": ""
        }
        """
        let progressJSON = """
        {
          "batchId": "batch-1",
          "itemId": "item-1",
          "transferredBytes": 524288,
          "totalBytes": 1048576,
          "speedBytesPerSec": 262144
        }
        """
        let diffProgressJSON = """
        {
          "scanId": "scan-1",
          "scannedLocal": 120,
          "scannedRemote": 95,
          "currentPath": "src/components"
        }
        """
        let connStateJSON = """
        {
          "connectionId": "conn-1",
          "state": "disconnected",
          "reason": "EOF"
        }
        """

        if case .sshHostKeyPrompt(let p) = try CoreEvent.decode(method: "ssh.hostKeyPrompt", paramsData: Data(hostKeyJSON.utf8)) {
            #expect(p.promptId == "hk-1")
            #expect(p.mismatch == false)
        } else {
            Issue.record("Failed decoding ssh.hostKeyPrompt")
        }

        if case .transferStateChanged(let s) = try CoreEvent.decode(method: "transfer.stateChanged", paramsData: Data(stateJSON.utf8)) {
            #expect(s.state == .running)
            #expect(s.totalBytes == 1048576)
        } else {
            Issue.record("Failed decoding transfer.stateChanged")
        }

        if case .transferProgress(let pr) = try CoreEvent.decode(method: "transfer.progress", paramsData: Data(progressJSON.utf8)) {
            #expect(pr.speedBytesPerSec == 262144)
        } else {
            Issue.record("Failed decoding transfer.progress")
        }

        if case .diffProgress(let dp) = try CoreEvent.decode(method: "diff.progress", paramsData: Data(diffProgressJSON.utf8)) {
            #expect(dp.scannedLocal == 120)
            #expect(dp.currentPath == "src/components")
        } else {
            Issue.record("Failed decoding diff.progress")
        }

        if case .connectionStateChanged(let cs) = try CoreEvent.decode(method: "connection.stateChanged", paramsData: Data(connStateJSON.utf8)) {
            #expect(cs.state == .disconnected)
            #expect(cs.reason == "EOF")
        } else {
            Issue.record("Failed decoding connection.stateChanged")
        }
    }

    /// Verifies exact JSON-RPC Codable round-trips for all 6 new settings/diagnostics protocol payloads.
    @Test
    func settingsAndDiagnosticsProtocolRoundTrips() throws {
        let transferOptsJSON = """
        {
          "maxConcurrentFiles": 8,
          "skipUnchanged": true,
          "mtimeToleranceSec": 3,
          "compressFolderUpload": true,
          "archiveFolderDownload": true
        }
        """
        let transferOpts = try JSONDecoder().decode(TransferOptionsPayload.self, from: Data(transferOptsJSON.utf8))
        #expect(transferOpts.maxConcurrentFiles == 8)
        #expect(transferOpts.skipUnchanged == true)
        #expect(transferOpts.mtimeToleranceSec == 3)
        #expect(transferOpts.compressFolderUpload == true)
        #expect(transferOpts.archiveFolderDownload == true)
        #expect(try JSONDecoder().decode(TransferOptionsPayload.self, from: JSONEncoder().encode(transferOpts)) == transferOpts)

        let poolJSON = """
        {"keepAliveIdleSec": 900}
        """
        let poolOpts = try JSONDecoder().decode(SSHPoolOptionsPayload.self, from: Data(poolJSON.utf8))
        #expect(poolOpts.keepAliveIdleSec == 900)
        #expect(try JSONDecoder().decode(SSHPoolOptionsPayload.self, from: JSONEncoder().encode(poolOpts)) == poolOpts)

        let diagJSON = """
        {"enabled": true, "logDir": "/Users/syn/Library/Logs/SFTPUI"}
        """
        let diag = try JSONDecoder().decode(SystemDiagnosticsPayload.self, from: Data(diagJSON.utf8))
        #expect(diag.enabled == true)
        #expect(diag.logDir == "/Users/syn/Library/Logs/SFTPUI")
        #expect(try JSONDecoder().decode(SystemDiagnosticsPayload.self, from: JSONEncoder().encode(diag)) == diag)

        let listLogsJSON = """
        {
          "logDir": "/Users/syn/Library/Logs/SFTPUI",
          "files": [
            {
              "date": "2026-12-11",
              "path": "/Users/syn/Library/Logs/SFTPUI/2026-12-11.log",
              "size": 1618,
              "entryCount": 5
            }
          ]
        }
        """
        let listRes = try JSONDecoder().decode(SystemListLogsResult.self, from: Data(listLogsJSON.utf8))
        #expect(listRes.files.count == 1)
        #expect(listRes.files[0].date == "2026-12-11")
        #expect(listRes.files[0].entryCount == 5)
        #expect(try JSONDecoder().decode(SystemListLogsResult.self, from: JSONEncoder().encode(listRes)) == listRes)

        let readLogParams = SystemReadLogParams(path: "/Users/syn/Library/Logs/SFTPUI/2026-12-11.log", maxBytes: 65536)
        #expect(try JSONDecoder().decode(SystemReadLogParams.self, from: JSONEncoder().encode(readLogParams)) == readLogParams)

        let readLogResJSON = """
        {"path": "/Users/syn/Library/Logs/SFTPUI/2026-12-11.log", "content": "INFO ok", "truncated": false}
        """
        let readLogRes = try JSONDecoder().decode(SystemReadLogResult.self, from: Data(readLogResJSON.utf8))
        #expect(readLogRes.content == "INFO ok")
        #expect(readLogRes.truncated == false)

        let clearParams = SystemClearLogsParams(logDir: "/Users/syn/Library/Logs/SFTPUI")
        #expect(try JSONDecoder().decode(SystemClearLogsParams.self, from: JSONEncoder().encode(clearParams)) == clearParams)

        let clearRes = try JSONDecoder().decode(SystemClearLogsResult.self, from: Data("{\"removedCount\":3}".utf8))
        #expect(clearRes.removedCount == 3)
    }
}

extension ProtocolCodableTests {
    /// Checks optional fields on new payloads and the absence of those fields on older requests.
    @Test
    func transferResumePayloads() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let old = try decoder.decode(TransferControlParams.self, from: Data(#"{"batchId":"b","action":"pause"}"#.utf8))
        #expect(old.connectionId == nil)
        let control = TransferControlParams(batchId: "b", itemId: "i", action: .resume, connectionId: "new")
        #expect(try decoder.decode(TransferControlParams.self, from: encoder.encode(control)) == control)
        var enqueue = try decoder.decode(TransferEnqueueParams.self, from: Data(
            #"{"connectionId":"c","direction":"upload","items":[{"localPath":"/a","remotePath":"/b","isDir":false}]}"#.utf8
        ))
        #expect(enqueue.resume == nil)
        enqueue.resume = true
        #expect(try decoder.decode(TransferEnqueueParams.self, from: encoder.encode(enqueue)) == enqueue)
        let options = TransferOptionsPayload(checkpointDir: "/tmp/checkpoints")
        #expect(try decoder.decode(TransferOptionsPayload.self, from: encoder.encode(options)) == options)
        let cleanup = TransferCleanupPartialParams(
            connectionId: nil, hostKey: "config:prod-web", direction: .download, localPath: "/a", remotePath: "/b", isDir: true
        )
        #expect(try decoder.decode(TransferCleanupPartialParams.self, from: encoder.encode(cleanup)) == cleanup)
    }
}
