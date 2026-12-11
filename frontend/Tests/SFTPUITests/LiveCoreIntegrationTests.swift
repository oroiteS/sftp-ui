import Foundation
import Testing
@testable import SFTPUI

/// Live end-to-end integration tests between Swift `ProcessCoreClient` and the real compiled Go `sftp-core` binary.
@Suite("LiveCoreIntegrationTests")
struct LiveCoreIntegrationTests {
    /// Locates the compiled Go backend binary relative to the frontend package directory.
    private static func resolveLiveBinaryPath() -> String? {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidate = packageRoot
            .deletingLastPathComponent()
            .appendingPathComponent("backend/bin/sftp-core")
            .path
        return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
    }

    /// Verifies live NDJSON RPC interoperability for ping, SSH config discovery, rate limits, local archive, and error mapping.
    @Test("ProcessCoreClient communicates cleanly with live Go sftp-core binary")
    func liveGoBackendRoundTrip() async throws {
        guard let binaryPath = Self.resolveLiveBinaryPath() else {
            return
        }

        let client = ProcessCoreClient(binaryPath: binaryPath)
        let ping = try await client.start()
        #expect(ping.protocolVersion == "1.0")
        #expect(ping.pid > 0)

        let hosts = try await client.listConfigHosts()
        #expect(hosts.allSatisfy { !$0.alias.isEmpty && $0.port > 0 })

        let limit = try await client.setRateLimit(
            TransferRateLimitPayload(uploadBytesPerSec: 512_000, downloadBytesPerSec: 1_024_000)
        )
        #expect(limit.uploadBytesPerSec == 512_000)
        #expect(limit.downloadBytesPerSec == 1_024_000)

        let resetLimit = try await client.setRateLimit(
            TransferRateLimitPayload(uploadBytesPerSec: 0, downloadBytesPerSec: 0)
        )
        #expect(resetLimit.uploadBytesPerSec == 0)
        #expect(resetLimit.downloadBytesPerSec == 0)

        do {
            _ = try await client.listRemote(connectionId: "conn-does-not-exist", path: "/", showHidden: false)
            Issue.record("Expected ERR_CONNECTION_NOT_FOUND for unknown connectionId")
        } catch let error as CoreError {
            #expect(error.code == -32004)
            #expect(error.errorKey == .connectionNotFound)
        }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sftpui-live-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sampleFile = tempRoot.appendingPathComponent("sample.txt")
        try "SFTP UI live integration payload".write(to: sampleFile, atomically: true, encoding: .utf8)

        let compressed = try await client.compressArchive(
            ArchiveCompressParams(
                scope: .local,
                workingDir: tempRoot.path,
                targets: ["sample.txt"],
                outputName: "bundle.zip",
                format: .zip
            )
        )
        #expect(FileManager.default.fileExists(atPath: compressed.outputPath))

        let extractDir = tempRoot.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let extracted = try await client.extractArchive(
            ArchiveExtractParams(
                scope: .local,
                archivePath: compressed.outputPath,
                destDir: extractDir.path
            )
        )
        #expect(extracted.destDir == extractDir.path)

        let extractedText = try String(contentsOf: extractDir.appendingPathComponent("sample.txt"), encoding: .utf8)
        #expect(extractedText == "SFTP UI live integration payload")

        await client.shutdown()
    }
}
