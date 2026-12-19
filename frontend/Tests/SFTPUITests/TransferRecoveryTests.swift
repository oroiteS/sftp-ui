import Foundation
import Testing
@testable import SFTPUI

/// Covers persistence, reconnection and idle-sleep assertion ownership without accessing user state.
@MainActor
struct TransferRecoveryTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var storage: AppStorageStore { AppStorageStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// Create a row with enough context for automatic reconnection.
    private func row(_ state: TransferItemState) -> TransferItemViewModel {
        TransferItemViewModel(
            batchId: "batch-1", itemId: state.rawValue, connectionId: "old",
            direction: .upload, localPath: directory.appendingPathComponent("input").path,
            remotePath: "/home/deploy/input", state: state, transferredBytes: 123, totalBytes: 456,
            hostKey: "config:prod-web", hostDisplayName: "prod-web", defaultConflictPolicy: .overwrite
        )
    }

    /// Settings written before this feature must not opt the user in.
    @Test
    func sleepSettingCompatibility() throws {
        #expect(!PersistedAppState().preventSleepDuringTransfer)
        let old = try JSONDecoder().decode(PersistedAppState.self, from: Data("{}".utf8))
        #expect(!old.preventSleepDuringTransfer)
        let state = PersistedAppState(preventSleepDuringTransfer: true)
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: JSONEncoder().encode(state))
        #expect(decoded.preventSleepDuringTransfer)
    }

    /// Check exact token ownership, including redundant events and teardown.
    @Test
    func sleepLifecycle() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        var starts = 0
        var ends = 0
        let token = NSObject()
        let controller = SleepAssertionController(
            begin: { starts += 1; return token },
            end: { received in
                #expect(received === token)
                ends += 1
            }
        )
        let store = AppStore(coreClient: MockCoreClient(), storageStore: storage, sleepAssertionController: controller)
        let queue = store.transferStore
        queue.items = [row(.running)]
        #expect(!store.isPreventingSleep && starts == 0)
        store.preventSleepDuringTransfer = true
        store.updateSleepAssertion()
        queue.items.append(row(.queued))
        #expect(store.isPreventingSleep && starts == 1)
        queue.items[0].state = .paused
        #expect(store.isPreventingSleep)
        queue.items[1].state = .waitingConflict
        #expect(!store.isPreventingSleep && ends == 1)
        for state in [TransferItemState.paused, .waitingConflict, .failed, .completed, .cancelled, .skipped] {
            queue.items = [row(.queued)]
            #expect(store.isPreventingSleep)
            queue.items[0].state = state
            #expect(!store.isPreventingSleep)
        }
        queue.items = [row(.running)]
        store.teardownSystemIntegrations()
        controller.release()
        #expect(!store.isPreventingSleep && starts == ends)
        queue.items = []
        store.inFlightPreviewCount += 1
        #expect(store.isPreventingSleep)
        await store.shutdown()
        #expect(!store.isPreventingSleep && starts == ends)
        #expect(storage.load().preventSleepDuringTransfer)
    }

    /// Restoring the queue must not initiate authentication or start transfers automatically.
    @Test
    func restoresUnfinishedAndRebinds() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = AppStore(coreClient: MockCoreClient(), storageStore: storage)
        first.activeTab.hostKey = "config:prod-web"
        first.transferStore.items = [.paused, .waitingConflict, .failed, .completed, .skipped, .cancelled].map(row)
        await first.shutdown()

        let client = MockCoreClient()
        let second = AppStore(coreClient: client, storageStore: storage)
        await second.bootstrap()
        #expect(!second.activeTab.isConnected)
        #expect(await client.lastTransferEnqueue == nil)
        let rows = second.transferStore.items
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { $0.state == .paused && $0.isRestoredFromDisk && $0.hostKey == "config:prod-web" })
        #expect(rows.allSatisfy { $0.transferredBytes == 123 && $0.totalBytes == 456 && $0.connectionId.isEmpty })
        await second.cancelTransferItem(rows[1])
        #expect(second.transferStore.items[1].state == .cancelled)
        await second.resumeAllTransfers()
        let request = try #require(await client.lastTransferEnqueue)
        #expect(request.resume == true && request.defaultConflictPolicy == .overwrite)
        #expect(request.connectionId == second.activeTab.connectionId)
        #expect(second.transferStore.items.count == 3)
        #expect(second.transferStore.items[0].connectionId == request.connectionId)
        #expect(!second.transferStore.items[0].isRestoredFromDisk)
        #expect(second.transferStore.items[0].itemId != rows[0].itemId)
        #expect(second.transferStore.items[1].state == .cancelled)
        await second.shutdown()
    }

    /// Quit with active work and verify progress survives both shutdown and new process-local IDs.
    @Test
    func shutdownDuringUploadAndReconnect() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = MockCoreClient()
        let store = AppStore(coreClient: client, storageStore: storage)
        await store.bootstrap()
        let tab = store.activeTab
        await store.connectQuickAlias("prod-web")
        let old = try #require(tab.connectionId)
        let source = directory.appendingPathComponent("input")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 23, count: 4 * 1024 * 1024).write(to: source)
        _ = try await client.setRateLimit(.init(uploadBytesPerSec: 1024, downloadBytesPerSec: 0))
        await store.enqueueUpload(localURLs: [source], toRemoteDirectory: tab.remotePath, in: tab, policy: .overwrite)
        for _ in 0..<100 where store.transferStore.items.first?.transferredBytes == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        await store.pauseAllTransfers()
        for _ in 0..<100 where store.transferStore.hasInFlightTransfers {
            try await Task.sleep(for: .milliseconds(10))
        }
        let paused = try #require(store.transferStore.items.first)
        #expect(paused.state == .paused && paused.transferredBytes > 0)
        await store.disconnectTab(tab)
        await store.resumeTransferItem(paused)
        let rebound = try #require(store.transferStore.items.first)
        #expect(rebound.connectionId != old && rebound.connectionId == tab.connectionId)
        #expect(rebound.id == paused.id)
        for _ in 0..<100 where !store.transferStore.hasInFlightTransfers {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.transferStore.hasInFlightTransfers)
        await store.shutdown()
        let restored = try #require(try store.queueStorage.load().first)
        #expect(restored.isRestoredFromDisk && restored.state == .paused)
        #expect(restored.transferredBytes >= paused.transferredBytes)
        #expect(restored.hostKey == "config:prod-web" && restored.defaultConflictPolicy == .overwrite)
    }

    /// Feed a real process pipe paired frames and exit immediately to exercise ordered EOF draining.
    @Test(.timeLimit(.minutes(1)))
    func orderedProcessEvents() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let executable = directory.appendingPathComponent("test-core")
        let count = 256
        let script = #"""
        #!/bin/sh
        read -r request
        echo '{"jsonrpc":"2.0","id":"req-1","result":{"version":"test","protocolVersion":"1","pid":1}}'
        for i in $(seq 1 \#(count)); do
            for state in running completed; do
                echo '{"jsonrpc":"2.0","method":"transfer.stateChanged","params":{"batchId":"batch","itemId":"'"$i"'","direction":"upload","localPath":"/src","remotePath":"/dst","state":"'"$state"'","totalBytes":1,"transferredBytes":1}}'
            done
        done
        exit 1
        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let client = ProcessCoreClient(binaryPath: executable.path)
        var released = 0
        let controller = SleepAssertionController(begin: { NSObject() }, end: { _ in released += 1 })
        let store = AppStore(coreClient: client, storageStore: storage, sleepAssertionController: controller)
        store.preventSleepDuringTransfer = true
        _ = try await client.start()
        var states: [TransferItemState] = []
        for await event in client.events {
            if case .transferStateChanged(let change) = event {
                states.append(change.state)
                store.transferStore.handleStateChanged(change)
            }
        }
        #expect(states == Array(repeating: [TransferItemState.running, .completed], count: count).flatMap { $0 })
        #expect(store.transferStore.items.count == count)
        #expect(store.transferStore.items.allSatisfy { $0.state == .completed })
        #expect(!store.isPreventingSleep && released == count)
        await store.shutdown()
    }

    /// Ending the engine stream outside AppStore.shutdown must immediately persist paused work.
    @Test
    func engineExitPausesTransfers() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = MockCoreClient()
        var released = 0
        let controller = SleepAssertionController(begin: { NSObject() }, end: { _ in released += 1 })
        let store = AppStore(coreClient: client, storageStore: storage, sleepAssertionController: controller)
        await store.bootstrap()
        store.preventSleepDuringTransfer = true
        store.activeTab.connectionId = "old"
        store.activeTab.connectionState = .connected
        let queue = store.transferStore
        queue.items = [.running, .queued, .waitingConflict, .completed].map(row)
        queue.items[0].speedBytesPerSec = 512
        let file = TransferFileMeta(path: "/input", size: 456, modTime: 1, isDir: false)
        queue.pendingConflicts = [.init(
            conflictId: "prompt", batchId: "batch-1", itemId: queue.items[2].itemId,
            direction: .upload, source: file, target: file
        )]
        #expect(store.isPreventingSleep)
        await client.shutdown()
        for _ in 0..<100 where store.isPreventingSleep {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!store.isPreventingSleep && released == 1)
        #expect(queue.items.prefix(3).allSatisfy { $0.state == .paused && $0.isRestoredFromDisk && $0.speedBytesPerSec == 0 })
        #expect(queue.items.last?.state == .completed)
        #expect(queue.pendingConflicts.isEmpty)
        #expect(store.activeTab.connectionState == .disconnected)
        let saved = try JSONDecoder().decode([TransferItemViewModel].self, from: Data(contentsOf: store.queueStorage.fileURL))
        #expect(saved.count == 3 && saved.allSatisfy { $0.state == .paused })
        await store.shutdown()
    }

    /// A single batch decision must reach sibling conflicts while an unrelated file makes progress.
    @Test(.timeLimit(.minutes(1)))
    func mockConflictAppliesToSiblings() async throws {
        let client = MockCoreClient()
        let connection = try await client.connect(.init(hostKey: "config:prod-web", alias: "prod-web"))
        let conflict = TransferEnqueueItem(localPath: "/tmp/input", remotePath: "\(connection.homeDir)/README.md", isDir: false)
        let free = TransferEnqueueItem(localPath: "/tmp/input", remotePath: "\(connection.homeDir)/new-file", isDir: false)
        let batch = try await client.enqueueTransfer(.init(
            connectionId: connection.connectionId, direction: .upload, items: [conflict, conflict, conflict, free],
            defaultConflictPolicy: .ask
        ))
        var prompts: [TransferConflictEvent] = []
        var skipped = Set<String>()
        var progressed = false
        var resolved = false
        for await event in client.events {
            switch event {
            case .transferConflict(let prompt):
                prompts.append(prompt)
            case .transferProgress(let progress) where progress.itemId == batch.items.last?.itemId:
                progressed = true
            case .transferStateChanged(let state) where state.state == .skipped:
                skipped.insert(state.itemId)
            default:
                continue
            }
            if prompts.count > 1 || skipped.count == 3 { break }
            if progressed, !resolved, let prompt = prompts.first {
                _ = try await client.resolveConflict(.init(conflictId: prompt.conflictId, action: .skip, applyToAll: true))
                resolved = true
            }
        }
        #expect(prompts.count == 1 && progressed && skipped.count == 3)
        await client.shutdown()
    }
}
