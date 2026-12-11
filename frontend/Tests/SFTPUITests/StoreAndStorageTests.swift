import Foundation
import Testing
@testable import SFTPUI

/// Unit tests covering `AppStorageStore`, `TransferStore`, and `AppStore` multi-tab state workflows.
struct StoreAndStorageTests {
    /// Verifies `AppStorageStore` saves and reloads hosts, bookmarks, ignore patterns, and rate limits.
    @Test
    func appStorageStorePersistenceRoundTrip() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sftpui-state-test-\(UUID().uuidString)")
            .appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent()) }

        let store = AppStorageStore(fileURL: tempURL)
        let host = SavedHost(name: "Prod EU", hostName: "eu.example.com", port: 2222, user: "deploy", authType: .key)
        let bookmark = Bookmark(
            name: "Web Pair",
            kind: .workspacePair,
            localPath: "/tmp/local",
            hostKey: host.hostKey,
            hostDisplayName: host.name,
            remotePath: "/var/www"
        )
        let expected = PersistedAppState(
            savedHosts: [host],
            bookmarks: [bookmark],
            diffIgnorePatterns: [".git", "dist"],
            diffMtimeToleranceSec: 5,
            rateLimit: RateLimitConfig(uploadBytesPerSec: 512_000, downloadBytesPerSec: 1_024_000),
            showHiddenFiles: true
        )

        try store.save(expected)
        let loaded = store.load()
        #expect(loaded == expected)
    }

    /// Verifies `TransferStore` records batches, processes progress/state events, and clears completed items.
    @Test
    @MainActor
    func transferStoreLifecycle() {
        let transferStore = TransferStore()
        let result = TransferEnqueueResult(
            batchId: "b-1",
            items: [
                TransferEnqueuedItem(
                    itemId: "i-1",
                    localPath: "/tmp/a.txt",
                    remotePath: "/var/www/a.txt",
                    isDir: false,
                    state: .queued
                )
            ]
        )
        transferStore.recordEnqueuedBatch(result: result, connectionId: "conn-1", direction: .upload)
        #expect(transferStore.items.count == 1)
        #expect(transferStore.activeCount == 1)

        transferStore.handleProgress(
            TransferProgressEvent(
                batchId: "b-1",
                itemId: "i-1",
                transferredBytes: 500,
                totalBytes: 1000,
                speedBytesPerSec: 250
            )
        )
        #expect(transferStore.items[0].progress == 0.5)
        #expect(transferStore.totalUploadSpeed == 250)

        transferStore.handleStateChanged(
            TransferStateChangedEvent(
                batchId: "b-1",
                itemId: "i-1",
                direction: .upload,
                localPath: "/tmp/a.txt",
                remotePath: "/var/www/a.txt",
                state: .completed,
                totalBytes: 1000,
                transferredBytes: 1000
            )
        )
        #expect(transferStore.activeCount == 0)
        #expect(transferStore.items[0].progress == 1.0)

        transferStore.clearCompleted()
        #expect(transferStore.items.isEmpty)
    }

    /// Verifies `AppStore` supports multiple independent tabs connected to same and different hosts plus workspace-pair bookmarks.
    @Test
    @MainActor
    func multiTabIndependentWorkspacesAndBookmarks() async {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sftpui-appstore-test-\(UUID().uuidString)")
            .appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent()) }

        let mockClient = MockCoreClient()
        let appStore = AppStore(
            coreClient: mockClient,
            storageStore: AppStorageStore(fileURL: tempURL),
            keychainStore: KeychainStore(service: "com.sftpui.tests.\(UUID().uuidString)")
        )
        await appStore.bootstrap()
        #expect(appStore.engineReady == true)
        #expect(!appStore.sshConfigHosts.isEmpty)

        // Connect Tab 1 to prod-web
        let prodHost = appStore.sshConfigHosts.first(where: { $0.alias == "prod-web" })!
        let tab1 = appStore.activeTab
        await appStore.connectConfigHost(prodHost, inTab: tab1)
        #expect(tab1.isConnected == true)
        #expect(tab1.remotePath == "/home/deploy")

        // Open Tab 2 connected to the SAME host (`prod-web`) at a DIFFERENT remote path
        let tab2 = appStore.createNewTab(localPath: "/tmp")
        await appStore.connectConfigHost(prodHost, inTab: tab2, initialRemotePath: "/var/www")
        #expect(tab2.isConnected == true)
        #expect(tab2.connectionId == tab1.connectionId)
        #expect(tab2.remotePath == "/var/www")
        #expect(tab1.remotePath == "/home/deploy")

        // Open a Workspace Pair bookmark -> creates Tab 3 connected to staging-api
        let pairBookmark = Bookmark(
            name: "Staging Pair",
            kind: .workspacePair,
            localPath: "/tmp",
            hostKey: "config:staging-api",
            hostDisplayName: "staging-api",
            remotePath: "/srv/proj"
        )
        await appStore.openBookmark(pairBookmark)
        #expect(appStore.tabs.count == 3)
        #expect(appStore.activeTab.hostDisplayName == "staging-api")
        #expect(appStore.activeTab.remotePath == "/srv/proj")

        // Trigger missing zip alert on staging-api
        let compressReq = CompressRequest(
            tabId: appStore.activeTab.id,
            side: .remote,
            workingDir: "/srv/proj",
            targets: ["docker-compose.yml"],
            defaultOutputName: "bundle"
        )
        await appStore.compressArchive(request: compressReq, outputName: "bundle.zip", format: .zip)
        #expect(appStore.missingCommandAlert?.command == "zip")
        #expect(appStore.missingCommandAlert?.suggestion == "tar.gz")

        await appStore.shutdown()
    }

    /// Verifies Shift range selection, toggle multi-select, delete confirmation alert routing, host alias deletion, and drag registry round-trip.
    @Test
    @MainActor
    func multiSelectDeleteAndDragRegistry() async {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sftpui-interact-test-\(UUID().uuidString)")
            .appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent()) }

        let appStore = AppStore(
            coreClient: MockCoreClient(),
            storageStore: AppStorageStore(fileURL: tempURL),
            keychainStore: KeychainStore(service: "com.sftpui.tests.\(UUID().uuidString)")
        )
        let tab = appStore.activeTab
        tab.localEntries = [
            FileEntry(name: "a.txt", path: "/tmp/a.txt", isDir: false, size: 10, modTime: 1, mode: 420, modeString: "-rw-r--r--"),
            FileEntry(name: "b.txt", path: "/tmp/b.txt", isDir: false, size: 20, modTime: 2, mode: 420, modeString: "-rw-r--r--"),
            FileEntry(name: "c.txt", path: "/tmp/c.txt", isDir: false, size: 30, modTime: 3, mode: 420, modeString: "-rw-r--r--"),
            FileEntry(name: "d.txt", path: "/tmp/d.txt", isDir: false, size: 40, modTime: 4, mode: 420, modeString: "-rw-r--r--")
        ]

        // Click a.txt -> Shift+Click c.txt selects a, b, c
        tab.selectEntry(tab.localEntries[0], side: .local, toggle: false, extendRange: false)
        tab.selectEntry(tab.localEntries[2], side: .local, toggle: false, extendRange: true)
        #expect(tab.localSelection == Set(["/tmp/a.txt", "/tmp/b.txt", "/tmp/c.txt"]))

        // Control/Command toggle removes b.txt and adds d.txt
        tab.selectEntry(tab.localEntries[1], side: .local, toggle: true, extendRange: false)
        tab.selectEntry(tab.localEntries[3], side: .local, toggle: true, extendRange: false)
        #expect(tab.localSelection == Set(["/tmp/a.txt", "/tmp/c.txt", "/tmp/d.txt"]))

        // Delete keyboard action routes to unified activeAlert
        appStore.requestDeleteSelectedInActivePane()
        #expect(appStore.deleteConfirmation?.entries.count == 3)
        appStore.activeAlert = nil

        // Save alias-backed host and verify safe removal without touching ~/.ssh/config
        let aliasHost = SavedHost(name: "Lab 5880", sshConfigAlias: "lab-5880", hostName: "10.110.2.49", port: 11117, user: "yky")
        #expect(aliasHost.formattedEndpoint == "lab-5880 · yky@10.110.2.49:11117")
        appStore.saveHost(aliasHost, password: "", passphrase: "")
        #expect(appStore.savedHosts.count == 1)
        appStore.requestDeleteHost(aliasHost)
        if case .deleteHost(let pending) = appStore.activeAlert {
            #expect(pending.id == aliasHost.id)
        } else {
            Issue.record("Expected deleteHost alert")
        }
        appStore.deleteHost(aliasHost)
        #expect(appStore.savedHosts.isEmpty)

        // Drag payload token round-trip
        let payload = PaneDragPayload(sourceTabId: tab.id, sourceSide: .local, entries: [tab.localEntries[0]])
        let token = InAppDragRegistry.shared.register(payload)
        let restored = InAppDragRegistry.shared.resolve(token)
        #expect(restored?.sourceSide == .local)
        #expect(restored?.entries.first?.path == "/tmp/a.txt")
    }

    /// Verifies expanded default diff ignore patterns and `FileEntry.isHidden` classification for Finder-style translucency.
    @Test
    func defaultIgnorePatternsAndHiddenEntryClassification() {
        let patterns = PersistedAppState.defaultIgnorePatterns
        for expected in [".git", "node_modules", ".DS_Store", "__pycache__", ".build", ".venv", "venv", ".pytest_cache", ".mypy_cache"] {
            #expect(patterns.contains(expected))
        }

        let hiddenFile = FileEntry(name: ".env", path: "/tmp/.env", isDir: false, size: 12, modTime: 1, mode: 384, modeString: "-rw-------")
        let hiddenDir = FileEntry(name: ".venv", path: "/tmp/.venv", isDir: true, size: 0, modTime: 1, mode: 493, modeString: "drwxr-xr-x")
        let visibleFile = FileEntry(name: "README.md", path: "/tmp/README.md", isDir: false, size: 42, modTime: 1, mode: 420, modeString: "-rw-r--r--")

        #expect(hiddenFile.isHidden == true)
        #expect(hiddenDir.isHidden == true)
        #expect(visibleFile.isHidden == false)
    }

    /// Verifies deleting a `SavedHost` cascade-deletes associated remote & workspace-pair bookmarks (including unshared `config:<alias>`) while keeping local and other hosts' bookmarks intact.
    @Test
    @MainActor
    func deleteHostCascadeDeletesAssociatedBookmarks() async {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sftpui-cascade-test-\(UUID().uuidString)")
            .appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent()) }

        let appStore = AppStore(
            coreClient: MockCoreClient(),
            storageStore: AppStorageStore(fileURL: tempURL),
            keychainStore: KeychainStore(service: "com.sftpui.tests.\(UUID().uuidString)")
        )

        let hostA = SavedHost(name: "Lab 5880", sshConfigAlias: "lab-5880", hostName: "10.110.2.49", port: 11117, user: "yky")
        let hostB = SavedHost(name: "Prod Web", sshConfigAlias: "prod-web", hostName: "10.0.1.24", port: 22, user: "deploy")
        appStore.saveHost(hostA, password: "", passphrase: "")
        appStore.saveHost(hostB, password: "", passphrase: "")

        let localBm = Bookmark(name: "Local Docs", kind: .local, localPath: "/Users/syn/Documents")
        let hostARemoteBm = Bookmark(name: "Lab Data", kind: .remote, hostKey: hostA.hostKey, hostDisplayName: hostA.name, remotePath: "/data/yky")
        let hostAPairBm = Bookmark(name: "Lab Pair", kind: .workspacePair, localPath: "/tmp", hostKey: hostA.hostKey, hostDisplayName: hostA.name, remotePath: "/data/yky/proj")
        let hostAAliasBm = Bookmark(name: "Lab Quick Alias", kind: .remote, hostKey: "config:lab-5880", hostDisplayName: "lab-5880", remotePath: "/home/yky")
        let hostBRemoteBm = Bookmark(name: "Prod WWW", kind: .remote, hostKey: hostB.hostKey, hostDisplayName: hostB.name, remotePath: "/var/www")
        let hostBAliasBm = Bookmark(name: "Prod Alias", kind: .remote, hostKey: "config:prod-web", hostDisplayName: "prod-web", remotePath: "/srv/proj")

        for bm in [localBm, hostARemoteBm, hostAPairBm, hostAAliasBm, hostBRemoteBm, hostBAliasBm] {
            appStore.saveBookmark(bm)
        }

        let associated = appStore.bookmarksAssociated(with: hostA)
        #expect(Set(associated.map(\.id)) == Set([hostARemoteBm.id, hostAPairBm.id, hostAAliasBm.id]))

        appStore.deleteHost(hostA)

        #expect(appStore.savedHosts.map(\.id) == [hostB.id])
        let remainingIds = Set(appStore.bookmarks.map(\.id))
        #expect(remainingIds == Set([localBm.id, hostBRemoteBm.id, hostBAliasBm.id]))

        // Verify shared alias bookmarks are preserved when another SavedHost still references the same sshConfigAlias.
        let hostBClone = SavedHost(name: "Prod Web Secondary", sshConfigAlias: "prod-web", hostName: "10.0.1.24", port: 22, user: "deploy")
        appStore.saveHost(hostBClone, password: "", passphrase: "")
        let sharedAssociated = appStore.bookmarksAssociated(with: hostB)
        #expect(Set(sharedAssociated.map(\.id)) == Set([hostBRemoteBm.id]))
        appStore.deleteHost(hostB)
        #expect(appStore.bookmarks.contains(where: { $0.id == hostBAliasBm.id }))

        await appStore.shutdown()
    }

    /// Verifies legacy `PersistedAppState` JSON upgrades cleanly with defaults, plus file associations, `L10n`, recent hosts cap, and session snapshot persistence.
    @Test
    @MainActor
    func legacySettingsUpgradeAssociationsLocalizationRecentCapAndSession() async throws {
        // 1. Legacy JSON lacking all newly added settings keys must decode cleanly with defaults.
        let legacyJSON = """
        {
          "savedHosts": [],
          "bookmarks": [],
          "diffIgnorePatterns": [".git"],
          "diffMtimeToleranceSec": 4,
          "rateLimit": {"uploadBytesPerSec": 0, "downloadBytesPerSec": 0},
          "showHiddenFiles": true
        }
        """
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: Data(legacyJSON.utf8))
        #expect(decoded.showHiddenFiles == true)
        #expect(decoded.diffMtimeToleranceSec == 4)
        #expect(decoded.appLanguage == .zhHans)
        #expect(decoded.appTheme == .system)
        #expect(decoded.uiFontFamily == "System")
        #expect(decoded.uiFontSize == 14)
        #expect(decoded.windowOpacity == 1.0)
        #expect(decoded.showRecentHosts == true)
        #expect(decoded.showTabNumberBadges == true)
        #expect(decoded.remoteDoubleClickAction == .open)
        #expect(decoded.maxConcurrentFiles == 4)
        #expect(decoded.sshKeepAliveIdleSec == 300)
        #expect(decoded.restoreLastSession == true)
        #expect(decoded.diagnosticsEnabled == false)

        // 2. FileAssociation extension matching (case-insensitive, with or without leading dot).
        let yamlAssoc = FileAssociation(fileExtension: "YAML", appPath: "/Applications/Visual Studio Code.app", appName: "VS Code")
        let logAssoc = FileAssociation(fileExtension: ".Log", appPath: "/System/Applications/TextEdit.app", appName: "TextEdit")
        #expect(yamlAssoc.fileExtension == ".yaml")
        #expect(yamlAssoc.matches(fileNameOrPath: "/srv/config/Production.YAML") == true)
        #expect(yamlAssoc.matches(fileNameOrPath: "notes.txt") == false)
        #expect(logAssoc.matches(fileNameOrPath: "nginx-error.log") == true)

        // 3. L10n instant language switching.
        #expect(L10n.t("外观", "Appearance", lang: .zhHans) == "外观")
        #expect(L10n.t("外观", "Appearance", lang: .en) == "Appearance")
        #expect(L10n.themeName(.dark, lang: .zhHans) == "深色")
        #expect(L10n.themeName(.dark, lang: .en) == "Dark")

        // 4. Recent host deduplication & 5-item cap + session snapshot persistence + Mock diagnostics RPCs.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sftpui-settings-test-\(UUID().uuidString)")
            .appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent()) }

        let mock = MockCoreClient()
        let appStore = AppStore(
            coreClient: mock,
            storageStore: AppStorageStore(fileURL: tempURL),
            keychainStore: KeychainStore(service: "com.sftpui.tests.\(UUID().uuidString)")
        )
        await appStore.bootstrap()

        for idx in 1...7 {
            appStore.recordRecentHost(hostKey: "config:host-\(idx)", displayName: "host-\(idx)", endpoint: "u@10.0.0.\(idx):22")
        }
        #expect(appStore.recentHosts.count == 5)
        #expect(appStore.recentHosts.first?.hostKey == "config:host-7")
        #expect(appStore.recentHosts.last?.hostKey == "config:host-3")

        // Re-connecting host-4 moves it to front without exceeding cap.
        appStore.recordRecentHost(hostKey: "config:host-4", displayName: "host-4", endpoint: "u@10.0.0.4:22")
        #expect(appStore.recentHosts.count == 5)
        #expect(appStore.recentHosts.first?.hostKey == "config:host-4")

        // Session snapshot persistence round-trip.
        appStore.tabs[0].localPath = "/tmp"
        appStore.tabs[0].hostKey = "config:prod-web"
        appStore.tabs[0].remotePath = "/var/www"
        appStore.saveCurrentSessionSnapshot()

        let reloaded = AppStorageStore(fileURL: tempURL).load()
        #expect(reloaded.savedSessionTabs.count == 1)
        #expect(reloaded.savedSessionTabs[0].localPath == "/tmp")
        #expect(reloaded.savedSessionTabs[0].hostKey == "config:prod-web")
        #expect(reloaded.savedSessionTabs[0].remotePath == "/var/www")

        // Diagnostics mock RPC workflow.
        appStore.diagnosticsEnabled = true
        await appStore.syncDiagnostics()
        let logs = await appStore.listDiagnosticLogs()
        #expect(!logs.isEmpty)
        let logContent = await appStore.readDiagnosticLog(path: logs[0].path)
        #expect(logContent?.content.isEmpty == false)
        let cleared = await appStore.clearDiagnosticLogs()
        #expect(cleared == logs.count)

        await appStore.shutdown()
    }

    /// Verifies `FilePaneColumnLayout` shrinks metadata columns before Name on narrow panes and honors user drag widths.
    @Test
    func filePaneColumnLayoutPrioritizesNameAndHonorsManualResize() {
        // Tight remote pane (~430pt): Modified/Perms/Size yield space first so Name stays comfortably readable.
        let tightRemote = FilePaneColumnLayout.resolve(
            availablePaneWidth: 430,
            showsPermissions: true,
            customNameWidth: 0,
            customSizeWidth: 0,
            customModTimeWidth: 0,
            customPermWidth: 0
        )
        #expect(tightRemote.nameWidth >= 165)
        #expect(tightRemote.modTimeWidth < FilePaneColumnLayout.defaultModTimeWidth)
        #expect(tightRemote.needsHorizontalScroll == false)

        // Manually narrowing Modified gives all freed width directly back to Name.
        let narrowModified = FilePaneColumnLayout.resolve(
            availablePaneWidth: 430,
            showsPermissions: true,
            customNameWidth: 0,
            customSizeWidth: 0,
            customModTimeWidth: 56,
            customPermWidth: 0
        )
        #expect(narrowModified.modTimeWidth == 56)
        #expect(narrowModified.nameWidth > tightRemote.nameWidth)

        // Manually widening Name beyond pane width keeps Name at requested width and enables horizontal scroll.
        let wideCustomName = FilePaneColumnLayout.resolve(
            availablePaneWidth: 430,
            showsPermissions: true,
            customNameWidth: 320,
            customSizeWidth: 0,
            customModTimeWidth: 0,
            customPermWidth: 0
        )
        #expect(wideCustomName.nameWidth == 320)
        #expect(wideCustomName.needsHorizontalScroll == true)
        #expect(wideCustomName.totalContentWidth > 430)
    }
}
