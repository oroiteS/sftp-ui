import AppKit
import Testing
@testable import SFTPUI

/// Exercises the native drag pasteboard without modifying the user's general clipboard.
@MainActor
struct PaneDropTests {
    /// Verify Finder multi-file drops preserve escaped paths and never target the local pane.
    @Test
    func finderFiles() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let urls = [URL(fileURLWithPath: "/tmp/a #1.txt"), URL(fileURLWithPath: "/tmp/a folder", isDirectory: true)]
        #expect(board.writeObjects(urls as [NSURL]))
        #expect(PaneDrop.read(board, tabId: UUID(), side: .remote) == .upload(urls))
        #expect(PaneDrop.read(board, tabId: UUID(), side: .local) == nil)
    }

    /// Reject unrelated text, expired selections, and drops outside the source tab's opposite pane.
    @Test
    func rejectInvalidDrops() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let tabId = UUID()
        let entry = FileEntry(name: "a", path: "/tmp/a", isDir: false, size: 1, modTime: 1, mode: 420, modeString: "-rw-r--r--")
        let token = InAppDragRegistry.shared.register(PaneDragPayload(sourceTabId: tabId, sourceSide: .local, entries: [entry]))
        board.setString(token, forType: .string)
        #expect(PaneDrop.read(board, tabId: tabId, side: .remote) == nil)
        board.clearContents()
        board.setString(token, forType: PaneDragPayload.pasteboardType)
        #expect(PaneDrop.read(board, tabId: tabId, side: .local) == nil)
        #expect(PaneDrop.read(board, tabId: UUID(), side: .remote) == nil)
        InAppDragRegistry.shared.unregister(token)
        #expect(PaneDrop.read(board, tabId: tabId, side: .remote) == nil)
    }

    /// Both directions must survive the source ending the session before the enqueue task runs.
    @Test
    func transferAfterDragEnds() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(
            coreClient: MockCoreClient(),
            storageStore: AppStorageStore(fileURL: directory.appendingPathComponent("state.json")),
            keychainStore: KeychainStore(service: "com.sftpui.tests.\(UUID())")
        )
        await store.bootstrap()
        let tab = store.activeTab
        let host = try #require(store.sshConfigHosts.first { $0.alias == "prod-web" })
        await store.connectConfigHost(host, inTab: tab)
        let remoteFile = try #require(tab.remoteEntries.first { $0.name == "deploy.sh" })
        for name in ["one.txt", "two.txt"] {
            try Data([42]).write(to: directory.appendingPathComponent(name))
        }
        tab.navigateLocal(to: directory.path, showHidden: false)
        let localFiles = tab.localEntries.filter { $0.name.hasSuffix(".txt") }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for side in [PaneSide.remote, .local] {
            let payload = PaneDragPayload(sourceTabId: tab.id, sourceSide: side == .local ? .remote : .local,
                                          entries: side == .local ? [remoteFile] : localFiles)
            let token = InAppDragRegistry.shared.register(payload)
            board.setString(token, forType: PaneDragPayload.pasteboardType)
            let drop = try #require(PaneDrop.read(board, tabId: tab.id, side: side))
            FilePaneView(store: store, tab: tab, side: side).handleDrop(drop, folder: side == .remote ? "/home/deploy/releases" : nil)
            board.clearContents()
            InAppDragRegistry.shared.unregister(token)
        }
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline && store.transferStore.items.filter({ $0.state == .completed }).count < 3 {
            try await Task.sleep(for: .milliseconds(50))
        }
        let items = store.transferStore.items
        #expect(items.count == 3)
        #expect(items.allSatisfy { $0.state == .completed })
        #expect(Set(items.filter { $0.direction == .upload }.map(\.remotePath)) == ["/home/deploy/releases/one.txt", "/home/deploy/releases/two.txt"])
        #expect(items.first { $0.direction == .download }?.localPath == directory.appendingPathComponent(remoteFile.name).path)
        await store.shutdown()
    }
}
