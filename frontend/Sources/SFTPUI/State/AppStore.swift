import AppKit
import Foundation
import Observation
import SwiftUI

/// Modal sheet requests driven by `AppStore`.
public enum ActiveSheet: Identifiable {
    case hostEditor(SavedHost?)
    case bookmarkEditor(Bookmark?)
    case compress(CompressRequest)
    case chmod(ChmodRequest)
    case inputPrompt(InputPromptRequest)
    case settings

    /// Stable identifier for SwiftUI `.sheet(item:)`.
    public var id: String {
        switch self {
        case .hostEditor(let host): return "host-\(host?.id.uuidString ?? "new")"
        case .bookmarkEditor(let bm): return "bm-\(bm?.id.uuidString ?? "new")"
        case .compress(let req): return "compress-\(req.id.uuidString)"
        case .chmod(let req): return "chmod-\(req.id.uuidString)"
        case .inputPrompt(let req): return "input-\(req.id.uuidString)"
        case .settings: return "settings"
        }
    }
}

/// Parameters for the Compress Options sheet.
public struct CompressRequest: Identifiable, Sendable {
    public let id = UUID()
    public let tabId: UUID
    public let side: PaneSide
    public let workingDir: String
    public let targets: [String]
    public let defaultOutputName: String

    /// Creates a `CompressRequest`.
    public init(tabId: UUID, side: PaneSide, workingDir: String, targets: [String], defaultOutputName: String) {
        self.tabId = tabId
        self.side = side
        self.workingDir = workingDir
        self.targets = targets
        self.defaultOutputName = defaultOutputName
    }
}

/// Parameters for the Remote Chmod sheet.
public struct ChmodRequest: Identifiable, Sendable {
    public let id = UUID()
    public let tabId: UUID
    public let entry: FileEntry

    /// Creates a `ChmodRequest`.
    public init(tabId: UUID, entry: FileEntry) {
        self.tabId = tabId
        self.entry = entry
    }
}

/// Context for single-field text prompt sheets (New File, New Folder, Rename).
public struct InputPromptRequest: Identifiable, Sendable {
    public enum Kind: Sendable {
        case newFile(tabId: UUID, side: PaneSide)
        case newFolder(tabId: UUID, side: PaneSide)
        case rename(tabId: UUID, side: PaneSide, entry: FileEntry)
    }

    public let id = UUID()
    public let kind: Kind
    public let title: String
    public let message: String
    public let placeholder: String
    public let initialValue: String
    public let confirmLabel: String

    /// Creates an `InputPromptRequest`.
    public init(
        kind: Kind,
        title: String,
        message: String,
        placeholder: String,
        initialValue: String = "",
        confirmLabel: String = "Confirm"
    ) {
        self.kind = kind
        self.title = title
        self.message = message
        self.placeholder = placeholder
        self.initialValue = initialValue
        self.confirmLabel = confirmLabel
    }
}

/// Context for delete confirmation alerts.
public struct DeleteConfirmationRequest: Identifiable, Sendable {
    public let id = UUID()
    public let tabId: UUID
    public let side: PaneSide
    public let entries: [FileEntry]

    /// Creates a `DeleteConfirmationRequest`.
    public init(tabId: UUID, side: PaneSide, entries: [FileEntry]) {
        self.tabId = tabId
        self.side = side
        self.entries = entries
    }
}

/// Context for `ERR_REMOTE_COMMAND_MISSING` alerts with optional one-click `.tar.gz` fallback.
public struct MissingRemoteCommandAlert: Identifiable, Sendable {
    public let id = UUID()
    public let command: String
    public let suggestion: String?
    public let detail: String?
    public let fallbackCompress: CompressRequest?

    /// Creates a `MissingRemoteCommandAlert`.
    public init(
        command: String,
        suggestion: String?,
        detail: String?,
        fallbackCompress: CompressRequest?
    ) {
        self.command = command
        self.suggestion = suggestion
        self.detail = detail
        self.fallbackCompress = fallbackCompress
    }
}

/// Context for the "Ask Each Time" double-click prompt on a remote file.
public struct RemoteDoubleClickAskRequest: Identifiable, Sendable {
    public let id = UUID()
    public let tabId: UUID
    public let entry: FileEntry

    /// Creates a `RemoteDoubleClickAskRequest`.
    public init(tabId: UUID, entry: FileEntry) {
        self.tabId = tabId
        self.entry = entry
    }
}

/// Unified modal alert descriptor preventing SwiftUI sibling `.alert` overrides.
public enum ActiveAlert: Identifiable, Sendable {
    case deleteFiles(DeleteConfirmationRequest)
    case deleteHost(SavedHost)
    case missingCommand(MissingRemoteCommandAlert)
    case remoteDoubleClickAsk(RemoteDoubleClickAskRequest)

    /// Stable alert identity.
    public var id: String {
        switch self {
        case .deleteFiles(let req): return "delete-files-\(req.id.uuidString)"
        case .deleteHost(let host): return "delete-host-\(host.id.uuidString)"
        case .missingCommand(let alert): return "missing-cmd-\(alert.id.uuidString)"
        case .remoteDoubleClickAsk(let req): return "remote-dblclick-\(req.id.uuidString)"
        }
    }
}

/// Root `@Observable` `@MainActor` store coordinating core bridge, tabs, hosts, bookmarks, transfers, and prompts.
@Observable
@MainActor
public final class AppStore {
    public var coreClient: any CoreClientProtocol
    public var engineReady: Bool = false
    public var engineStatusText: String = "Starting…"
    public var engineStartupError: String?
    public var canSwitchToMock: Bool = false

    public var sshConfigHosts: [SSHConfigHost] = []
    public var savedHosts: [SavedHost] = []
    public var bookmarks: [Bookmark] = []
    public var diffIgnorePatterns: [String] = PersistedAppState.defaultIgnorePatterns
    public var diffMtimeToleranceSec: Int = 2
    public var showHiddenFiles: Bool = false

    // MARK: - Appearance Settings
    public var appLanguage: AppLanguage = .zhHans
    public var appTheme: AppTheme = .system
    public var uiFontFamily: String = "System"
    public var uiFontSize: Double = 14
    public var windowOpacity: Double = 1.0
    public var useGlassBackground: Bool = false
    public var showRecentHosts: Bool = true
    public var selectBeforeConnect: Bool = false
    public var recentHosts: [RecentHostEntry] = []

    // MARK: - Shortcut Settings
    public var showTabNumberBadges: Bool = true
    public var customShortcuts: [String: ShortcutBinding] = [:]
    public var globalHotkeyEnabled: Bool = false
    public var globalHotkey: ShortcutBinding = .defaultGlobalHotkey
    public var isCommandKeyHeld: Bool = false

    // MARK: - SFTP & Transfer Settings
    public var remoteDoubleClickAction: RemoteDoubleClickAction = .open
    public var defaultDownloadDir: String = ""
    public var fileAssociations: [FileAssociation] = []
    public var compressFolderUpload: Bool = false
    public var archiveFolderDownload: Bool = false
    public var maxConcurrentFiles: Int = 4
    public var skipUnchangedFiles: Bool = false
    public var preventSleepDuringTransfer = false {
        didSet { updateSleepAssertion() }
    }
    public var isPreventingSleep: Bool { sleepAssertionController.isPreventingSleep }
    let sleepAssertionController: SleepAssertionController
    let queueStorage: TransferQueueStorage
    @ObservationIgnored var pendingQueueSave: Task<Void, Never>?
    @ObservationIgnored var controllingItems = Set<String>()
    @ObservationIgnored var inFlightPreviewCount = 0 {
        didSet { updateSleepAssertion() }
    }
    public var sshKeepAliveIdleSec: Int = 300

    // MARK: - System & Diagnostics Settings
    public var restoreLastSession: Bool = true
    public var savedSessionTabs: [SavedTabSnapshot] = []
    public var keepRunningInBackground: Bool = false
    public var showMenuBarIcon: Bool = false
    public var customPreviewCacheDir: String = ""
    public var diagnosticsEnabled: Bool = false
    public var diagnosticsLogDir: String = ""
    public var keychainAvailable: Bool = true
    public var keychainStatusDetail: String = ""

    public var tabs: [WorkspaceTabState] = []
    public var activeTabId: UUID
    public var quickConnectAlias: String = ""

    public var transferStore: TransferStore
    public var pendingHostKeyPrompts: [HostKeyPromptEvent] = []

    public var activeSheet: ActiveSheet?
    public var activeAlert: ActiveAlert?
    public var globalBannerError: String?
    public var statusToast: String?
    public var pathEditTriggerCount: Int = 0
    public var pathEditTargetSide: PaneSide = .local

    /// Convenience accessor bridging delete-file alerts onto unified `activeAlert`.
    public var deleteConfirmation: DeleteConfirmationRequest? {
        get {
            if case .deleteFiles(let req) = activeAlert { return req }
            return nil
        }
        set {
            if let newValue {
                activeAlert = .deleteFiles(newValue)
            } else if case .deleteFiles = activeAlert {
                activeAlert = nil
            }
        }
    }

    /// Convenience accessor bridging missing-command alerts onto unified `activeAlert`.
    public var missingCommandAlert: MissingRemoteCommandAlert? {
        get {
            if case .missingCommand(let alert) = activeAlert { return alert }
            return nil
        }
        set {
            if let newValue {
                activeAlert = .missingCommand(newValue)
            } else if case .missingCommand = activeAlert {
                activeAlert = nil
            }
        }
    }

    public let storageStore: AppStorageStore
    public let keychainStore: KeychainStore
    @ObservationIgnored public weak var mainWindow: NSWindow?
    @ObservationIgnored public var openMainWindowHandler: (() -> Void)?
    private let localBrowser = LocalFileBrowser()
    private let menuBarController = MenuBarController()
    private var eventLoopTask: Task<Void, Never>?
    private var hasRestoredSession = false
    @ObservationIgnored public var hasCompletedShutdown = false

    /// Creates the root `AppStore`, selecting real `sftp-core` or `MockCoreClient` based on arguments/environment.
    public init(
        coreClient: (any CoreClientProtocol)? = nil,
        storageStore: AppStorageStore = AppStorageStore(),
        keychainStore: KeychainStore = KeychainStore(),
        queueURL: URL? = nil,
        sleepAssertionController: SleepAssertionController? = nil
    ) {
        self.sleepAssertionController = sleepAssertionController ?? SleepAssertionController()
        self.queueStorage = TransferQueueStorage(
            fileURL: queueURL ?? storageStore.fileURL.deletingLastPathComponent().appendingPathComponent("transfers.json")
        )
        self.storageStore = storageStore
        self.keychainStore = keychainStore

        let persisted = storageStore.load()
        self.savedHosts = persisted.savedHosts
        self.bookmarks = persisted.bookmarks
        self.diffIgnorePatterns = persisted.diffIgnorePatterns
        self.diffMtimeToleranceSec = persisted.diffMtimeToleranceSec
        self.showHiddenFiles = persisted.showHiddenFiles
        self.transferStore = TransferStore(rateLimit: persisted.rateLimit)

        self.appLanguage = persisted.appLanguage
        self.appTheme = persisted.appTheme
        self.uiFontFamily = persisted.uiFontFamily
        self.uiFontSize = persisted.uiFontSize
        self.windowOpacity = persisted.windowOpacity
        self.useGlassBackground = persisted.useGlassBackground
        self.showRecentHosts = persisted.showRecentHosts
        self.selectBeforeConnect = persisted.selectBeforeConnect
        self.recentHosts = persisted.recentHosts

        self.showTabNumberBadges = persisted.showTabNumberBadges
        self.customShortcuts = persisted.customShortcuts
        self.globalHotkeyEnabled = persisted.globalHotkeyEnabled
        self.globalHotkey = persisted.globalHotkey

        self.remoteDoubleClickAction = persisted.remoteDoubleClickAction
        self.defaultDownloadDir = persisted.defaultDownloadDir
        self.fileAssociations = persisted.fileAssociations
        self.compressFolderUpload = persisted.compressFolderUpload
        self.archiveFolderDownload = persisted.archiveFolderDownload
        self.maxConcurrentFiles = persisted.maxConcurrentFiles
        self.skipUnchangedFiles = persisted.skipUnchangedFiles
        self.preventSleepDuringTransfer = persisted.preventSleepDuringTransfer
        self.sshKeepAliveIdleSec = persisted.sshKeepAliveIdleSec

        self.restoreLastSession = persisted.restoreLastSession
        self.savedSessionTabs = persisted.savedSessionTabs
        self.keepRunningInBackground = persisted.keepRunningInBackground
        self.showMenuBarIcon = persisted.showMenuBarIcon
        self.customPreviewCacheDir = persisted.customPreviewCacheDir
        self.diagnosticsEnabled = persisted.diagnosticsEnabled
        self.diagnosticsLogDir = persisted.diagnosticsLogDir

        if let coreClient {
            self.coreClient = coreClient
        } else if Self.shouldDefaultToMockMode() {
            self.coreClient = MockCoreClient()
        } else {
            self.coreClient = ProcessCoreClient()
        }

        let initialTab = WorkspaceTabState(localPath: NSHomeDirectory())
        self.tabs = [initialTab]
        self.activeTabId = initialTab.id

        do {
            self.transferStore.items = try queueStorage.load()
        } catch {
            self.transferStore.lastTransferError = error.localizedDescription
        }
        self.transferStore.onQueueChanged = { [weak self] in
            self?.updateSleepAssertion()
            self?.scheduleQueueSave()
        }
        self.transferStore.onTransferCompleted = { [weak self] event in
            guard let self else { return }
            Task { @MainActor in
                await self.handleTransferCompletionRefresh(event)
            }
        }

        initialTab.refreshLocal(showHidden: showHiddenFiles)
    }

    /// Evaluates CLI flags (`--mock`) and environment (`SFTP_UI_MOCK=1`) to decide mock mode.
    public static func shouldDefaultToMockMode() -> Bool {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--mock") {
            return true
        }
        let env = ProcessInfo.processInfo.environment
        if env["SFTP_UI_MOCK"] == "1" || env["SFTP_UI_MOCK"]?.lowercased() == "true" {
            return true
        }
        return false
    }

    /// Returns the currently selected `WorkspaceTabState`.
    public var activeTab: WorkspaceTabState {
        tabs.first(where: { $0.id == activeTabId }) ?? tabs[0]
    }

    /// Currently active SSH host key verification prompt, if any.
    public var currentHostKeyPrompt: HostKeyPromptEvent? {
        pendingHostKeyPrompts.first
    }

    /// Starts the core engine, registers the event loop, syncs all backend settings, loads `~/.ssh/config`, and restores session tabs.
    public func bootstrap() async {
        updateSleepAssertion()
        eventLoopTask?.cancel()
        engineStartupError = nil
        canSwitchToMock = false

        applyGlobalHotKey()
        applyMenuBarIcon()

        do {
            let ping = try await coreClient.start()
            engineReady = true
            engineStatusText = "\(coreClient.modeDescription) v\(ping.version)"
            startEventLoop()
            await syncAllBackendSettings()
            await refreshSSHConfigHosts()
            await restoreSavedSessionIfNeeded()
        } catch {
            engineReady = false
            engineStartupError = error.localizedDescription
            engineStatusText = "Engine Unavailable"
            canSwitchToMock = !coreClient.isMock
        }
    }

    /// Switches the app from an unavailable real binary into the interactive in-memory `MockCoreClient`.
    public func switchToMockEngine() async {
        await coreClient.shutdown()
        eventLoopTask?.cancel()
        coreClient = MockCoreClient()
        await bootstrap()
        showToast(L10n.t("已切换至模拟引擎模式", "Switched to Mock Engine mode", lang: appLanguage))
    }

    /// Gracefully saves session tabs, shuts down the core engine, and cleans temporary preview caches.
    public func shutdown() async {
        guard !hasCompletedShutdown else { return }
        hasCompletedShutdown = true
        sleepAssertionController.release()
        saveCurrentSessionSnapshot()
        if transferStore.hasInFlightTransfers {
            let pause = Task { await pauseAllTransfers() }
            for _ in 0..<50 {
                if !transferStore.hasInFlightTransfers { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            pause.cancel()
        }
        saveTransferQueue()
        for tab in tabs {
            tab.cancelDiffScan()
        }
        eventLoopTask?.cancel()
        await coreClient.shutdown()
        cleanupPreviewCache()
    }

    /// Persists all non-sensitive application state and settings to disk.
    public func persistState() {
        let sessionToSave = restoreLastSession ? currentTabSnapshots() : []
        savedSessionTabs = sessionToSave
        let state = PersistedAppState(
            savedHosts: savedHosts,
            bookmarks: bookmarks,
            diffIgnorePatterns: diffIgnorePatterns,
            diffMtimeToleranceSec: diffMtimeToleranceSec,
            rateLimit: transferStore.rateLimit,
            showHiddenFiles: showHiddenFiles,
            appLanguage: appLanguage,
            appTheme: appTheme,
            uiFontFamily: uiFontFamily,
            uiFontSize: uiFontSize,
            windowOpacity: windowOpacity,
            useGlassBackground: useGlassBackground,
            showRecentHosts: showRecentHosts,
            selectBeforeConnect: selectBeforeConnect,
            recentHosts: recentHosts,
            showTabNumberBadges: showTabNumberBadges,
            customShortcuts: customShortcuts,
            globalHotkeyEnabled: globalHotkeyEnabled,
            globalHotkey: globalHotkey,
            remoteDoubleClickAction: remoteDoubleClickAction,
            defaultDownloadDir: defaultDownloadDir,
            fileAssociations: fileAssociations,
            compressFolderUpload: compressFolderUpload,
            archiveFolderDownload: archiveFolderDownload,
            maxConcurrentFiles: maxConcurrentFiles,
            preventSleepDuringTransfer: preventSleepDuringTransfer,
            skipUnchangedFiles: skipUnchangedFiles,
            sshKeepAliveIdleSec: sshKeepAliveIdleSec,
            restoreLastSession: restoreLastSession,
            savedSessionTabs: sessionToSave,
            keepRunningInBackground: keepRunningInBackground,
            showMenuBarIcon: showMenuBarIcon,
            customPreviewCacheDir: customPreviewCacheDir,
            diagnosticsEnabled: diagnosticsEnabled,
            diagnosticsLogDir: diagnosticsLogDir
        )
        do {
            try storageStore.save(state)
        } catch {
            globalBannerError = "Failed to save preferences: \(error.localizedDescription)"
        }
    }

    // MARK: - Event Stream Routing

    /// Launches the background listener routing `CoreEvent` notifications to MainActor stores.
    private func startEventLoop() {
        let stream = coreClient.events
        eventLoopTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard let self else { break }
                self.handleCoreEvent(event)
            }
            guard let self, !self.hasCompletedShutdown, !Task.isCancelled else { return }
            self.pauseTransfersAfterEngineExit()
        }
    }

    /// Preserve unfinished work for recovery when the engine exits without a shutdown request.
    private func pauseTransfersAfterEngineExit() {
        var rows = transferStore.items
        for index in rows.indices where [.running, .queued, .waitingConflict].contains(rows[index].state) {
            rows[index].state = .paused
            rows[index].isRestoredFromDisk = true
            rows[index].speedBytesPerSec = 0
        }
        transferStore.items = rows
        transferStore.pendingConflicts.removeAll()
        for tab in tabs where tab.connectionState != .disconnected {
            tab.connectionState = .disconnected
        }
        updateSleepAssertion()
        saveTransferQueue()
    }

    /// Dispatches a single incoming `CoreEvent`.
    private func handleCoreEvent(_ event: CoreEvent) {
        switch event {
        case .sshHostKeyPrompt(let prompt):
            if !pendingHostKeyPrompts.contains(where: { $0.promptId == prompt.promptId }) {
                pendingHostKeyPrompts.append(prompt)
            }
        case .transferStateChanged(let stateEvent):
            transferStore.handleStateChanged(stateEvent)
            menuBarController.updateStatusBadge()
        case .transferProgress(let progressEvent):
            transferStore.handleProgress(progressEvent)
        case .transferConflict(let conflictEvent):
            transferStore.handleConflict(conflictEvent)
        case .diffProgress(let diffEvent):
            for tab in tabs where tab.isScanningDiff {
                tab.diffProgress = diffEvent
            }
        case .connectionStateChanged(let connEvent):
            for tab in tabs where tab.connectionId == connEvent.connectionId {
                tab.connectionState = connEvent.state
                if connEvent.state == .disconnected, let reason = connEvent.reason, !reason.isEmpty {
                    tab.remoteError = "Connection closed (\(reason)). Click Reconnect to resume."
                }
            }
        }
    }

    /// Refreshes local or remote listings on tabs affected by a completed transfer.
    private func handleTransferCompletionRefresh(_ event: TransferStateChangedEvent) async {
        for tab in tabs {
            if event.direction == .download {
                let localDir = URL(fileURLWithPath: event.localPath).deletingLastPathComponent().path
                if localDir == tab.localPath || event.localPath.hasPrefix(tab.localPath) {
                    tab.refreshLocal(showHidden: showHiddenFiles)
                }
            } else if tab.isConnected {
                let remoteDir = (event.remotePath as NSString).deletingLastPathComponent
                if remoteDir == tab.remotePath || event.remotePath.hasPrefix(tab.remotePath) {
                    await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
                }
            }
        }
    }

    /// Pushes all persisted backend settings right after `system.ping` handshake succeeds.
    public func syncAllBackendSettings() async {
        await syncTransferOptions()
        await syncSSHPoolOptions()
        await syncInitialRateLimit()
        await syncDiagnostics()
    }

    /// Pushes persisted rate limits to the backend right after startup.
    private func syncInitialRateLimit() async {
        if transferStore.rateLimit.isLimited {
            await transferStore.updateRateLimit(
                uploadBytesPerSec: transferStore.rateLimit.uploadBytesPerSec,
                downloadBytesPerSec: transferStore.rateLimit.downloadBytesPerSec,
                using: coreClient
            )
        }
    }

    /// Synchronizes transfer concurrency, skip-unchanged, and tar archive options via `transfer.setOptions`.
    public func syncTransferOptions() async {
        guard engineReady else { return }
        let payload = TransferOptionsPayload(
            maxConcurrentFiles: maxConcurrentFiles,
            skipUnchanged: skipUnchangedFiles,
            mtimeToleranceSec: diffMtimeToleranceSec,
            compressFolderUpload: compressFolderUpload,
            archiveFolderDownload: archiveFolderDownload,
            checkpointDir: queueStorage.checkpointDirectory.path
        )
        _ = try? await coreClient.setTransferOptions(payload)
    }

    /// Synchronizes SSH pool idle keep-alive seconds via `ssh.setPoolOptions`.
    public func syncSSHPoolOptions() async {
        guard engineReady else { return }
        _ = try? await coreClient.setSSHPoolOptions(SSHPoolOptionsPayload(keepAliveIdleSec: sshKeepAliveIdleSec))
    }

    /// Synchronizes SSH/SFTP diagnostic logging via `system.setDiagnostics`.
    public func syncDiagnostics() async {
        guard engineReady else { return }
        _ = try? await coreClient.setDiagnostics(
            SystemDiagnosticsPayload(enabled: diagnosticsEnabled, logDir: resolvedDiagnosticsLogDir)
        )
    }

    // MARK: - Tabs

    /// Opens a new independent workspace tab and activates it.
    @discardableResult
    public func createNewTab(localPath: String? = nil) -> WorkspaceTabState {
        let baseLocal = localPath ?? activeTab.localPath
        let tab = WorkspaceTabState(localPath: baseLocal)
        tab.refreshLocal(showHidden: showHiddenFiles)
        tabs.append(tab)
        activeTabId = tab.id
        return tab
    }

    /// Closes a workspace tab and releases its pooled SSH connection reference.
    public func closeTab(_ tabId: UUID) async {
        guard let index = tabs.firstIndex(where: { $0.id == tabId }) else { return }
        let tab = tabs[index]
        tab.cancelDiffScan()

        if let connectionId = tab.connectionId {
            _ = try? await coreClient.disconnect(connectionId: connectionId)
        }

        if tabs.count == 1 {
            let replacement = WorkspaceTabState(localPath: NSHomeDirectory())
            replacement.refreshLocal(showHidden: showHiddenFiles)
            tabs = [replacement]
            activeTabId = replacement.id
            return
        }

        tabs.remove(at: index)
        if activeTabId == tabId {
            let nextIndex = min(index, tabs.count - 1)
            activeTabId = tabs[nextIndex].id
        }
    }

    /// Toggles hidden files visibility across all workspace tabs and persists the preference.
    public func toggleShowHiddenFiles() async {
        showHiddenFiles.toggle()
        persistState()
        for tab in tabs {
            tab.refreshLocal(showHidden: showHiddenFiles)
            if tab.isConnected {
                await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
            }
        }
    }

    /// Refreshes both local and remote panes of the currently active tab.
    public func refreshActiveTab() async {
        let tab = activeTab
        tab.refreshLocal(showHidden: showHiddenFiles)
        if tab.isConnected {
            await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
        }
    }

    // MARK: - SSH Connections & Host Management

    /// Fetches named hosts from `~/.ssh/config` via `ssh.listConfigHosts`.
    public func refreshSSHConfigHosts() async {
        do {
            sshConfigHosts = try await coreClient.listConfigHosts()
        } catch {
            globalBannerError = "Failed to load ~/.ssh/config: \(error.localizedDescription)"
        }
    }

    /// Connects a workspace tab to an `~/.ssh/config` alias.
    public func connectConfigHost(
        _ host: SSHConfigHost,
        inTab targetTab: WorkspaceTabState? = nil,
        initialRemotePath: String? = nil
    ) async {
        let tab = targetTab ?? activeTab
        let params = SSHConnectParams(
            hostKey: "config:\(host.alias)",
            alias: host.alias,
            hostName: host.hostName,
            port: host.port,
            user: host.user ?? "",
            authType: .auto,
            keyPath: host.identityFiles?.first ?? "",
            proxyJump: host.proxyJump ?? ""
        )
        await connectTab(
            tab,
            params: params,
            displayName: host.alias,
            initialRemotePath: initialRemotePath
        )
    }

    /// Connects using a raw alias typed into the quick-connect toolbar bar.
    public func connectQuickAlias(_ rawAlias: String, inNewTab: Bool = false) async {
        let alias = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !alias.isEmpty else { return }
        let tab = inNewTab ? createNewTab() : activeTab
        let params = SSHConnectParams(
            hostKey: "config:\(alias)",
            alias: alias,
            authType: .auto
        )
        await connectTab(tab, params: params, displayName: alias, initialRemotePath: nil)
    }

    /// Connects a workspace tab to a user-defined `SavedHost`, reading credentials from Keychain.
    public func connectSavedHost(
        _ host: SavedHost,
        inTab targetTab: WorkspaceTabState? = nil,
        initialRemotePath: String? = nil
    ) async {
        let tab = targetTab ?? activeTab
        let password = (try? keychainStore.readSecret(for: host.hostKey, kind: .password)) ?? ""
        let passphrase = (try? keychainStore.readSecret(for: host.hostKey, kind: .passphrase)) ?? ""

        if !host.defaultLocalPath.isEmpty {
            tab.navigateLocal(to: host.defaultLocalPath, showHidden: showHiddenFiles)
        }

        let params = SSHConnectParams(
            hostKey: host.hostKey,
            alias: host.sshConfigAlias,
            hostName: host.hostName,
            port: host.port,
            user: host.user,
            authType: host.authType,
            password: password,
            keyPath: host.keyPath,
            passphrase: passphrase,
            proxyJump: host.proxyJump
        )
        let remoteTarget = initialRemotePath ?? (host.defaultRemotePath.isEmpty ? nil : host.defaultRemotePath)
        await connectTab(tab, params: params, displayName: host.name, initialRemotePath: remoteTarget)
    }

    /// Reconnects a tab using its last known SSH connection parameters.
    public func reconnectTab(_ tab: WorkspaceTabState) async {
        guard let params = tab.lastConnectParams else { return }
        await connectTab(
            tab,
            params: params,
            displayName: tab.hostDisplayName ?? params.hostName,
            initialRemotePath: tab.remotePath
        )
    }

    /// Disconnects the remote session attached to a workspace tab.
    public func disconnectTab(_ tab: WorkspaceTabState) async {
        guard let connId = tab.connectionId else { return }
        _ = try? await coreClient.disconnect(connectionId: connId)
        tab.connectionId = nil
        tab.connectionState = .disconnected
        tab.remoteEntries = []
        tab.remoteSelection = []
    }

    /// Core connection routine shared by SSH config aliases, saved hosts, and bookmarks.
    private func connectTab(
        _ tab: WorkspaceTabState,
        params: SSHConnectParams,
        displayName: String,
        initialRemotePath: String?
    ) async {
        if let existingId = tab.connectionId {
            _ = try? await coreClient.disconnect(connectionId: existingId)
            tab.connectionId = nil
        }

        tab.isConnecting = true
        tab.remoteError = nil
        tab.hostKey = params.hostKey
        tab.hostDisplayName = displayName
        tab.lastConnectParams = params

        do {
            let result = try await coreClient.connect(params)
            tab.connectionId = result.connectionId
            tab.connectionState = .connected
            let endpoint = "\(result.resolvedUser)@\(result.resolvedHost):\(String(result.resolvedPort))"
            tab.resolvedEndpoint = endpoint
            tab.remotePath = initialRemotePath ?? result.homeDir
            await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
            recordRecentHost(hostKey: params.hostKey, displayName: displayName, endpoint: endpoint)
            saveCurrentSessionSnapshot()
            showToast(result.reused
                      ? L10n.t("已复用连接：\(displayName)", "Reused connection to \(displayName)", lang: appLanguage)
                      : L10n.t("已连接：\(displayName)", "Connected to \(displayName)", lang: appLanguage))
        } catch {
            tab.connectionState = .disconnected
            tab.remoteError = error.localizedDescription
        }
        tab.isConnecting = false
    }

    /// Responds to an `ssh.hostKeyPrompt` sheet confirmation.
    public func respondToHostKeyPrompt(_ prompt: HostKeyPromptEvent, accept: Bool, saveToKnownHosts: Bool) async {
        pendingHostKeyPrompts.removeAll { $0.promptId == prompt.promptId }
        do {
            _ = try await coreClient.respondHostKey(
                SSHRespondHostKeyParams(
                    promptId: prompt.promptId,
                    accept: accept,
                    saveToKnownHosts: saveToKnownHosts
                )
            )
        } catch {
            globalBannerError = error.localizedDescription
        }
    }

    /// Saves or updates a `SavedHost` and stores non-empty secrets in macOS Keychain.
    public func saveHost(_ host: SavedHost, password: String?, passphrase: String?) {
        if let idx = savedHosts.firstIndex(where: { $0.id == host.id }) {
            savedHosts[idx] = host
        } else {
            savedHosts.append(host)
        }
        do {
            if let password {
                try keychainStore.saveSecret(password, for: host.hostKey, kind: .password)
            }
            if let passphrase {
                try keychainStore.saveSecret(passphrase, for: host.hostKey, kind: .passphrase)
            }
        } catch {
            globalBannerError = "Host saved, but Keychain update failed: \(error.localizedDescription)"
        }
        persistState()
    }

    /// Prompts the user to confirm deletion of a saved host (never touches `~/.ssh/config`).
    public func requestDeleteHost(_ host: SavedHost) {
        activeAlert = .deleteHost(host)
    }

    /// Returns all bookmarks associated with `host`, including `saved:<uuid>` references and unshared `config:<alias>` references.
    public func bookmarksAssociated(with host: SavedHost) -> [Bookmark] {
        let alias = host.sshConfigAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        let aliasSharedWithOtherHost = !alias.isEmpty && savedHosts.contains(where: {
            $0.id != host.id && $0.sshConfigAlias.trimmingCharacters(in: .whitespacesAndNewlines) == alias
        })
        let aliasHostKey = (!alias.isEmpty && !aliasSharedWithOtherHost) ? "config:\(alias)" : nil

        return bookmarks.filter { bookmark in
            guard let bmHostKey = bookmark.hostKey else { return false }
            if bmHostKey == host.hostKey {
                return true
            }
            if let aliasHostKey, bmHostKey == aliasHostKey {
                return true
            }
            return false
        }
    }

    /// Deletes a `SavedHost`, cascade-deletes its associated bookmarks, removes recent entries, and scrubs Keychain credentials without modifying `~/.ssh/config`.
    public func deleteHost(_ host: SavedHost) {
        let associatedIds = Set(bookmarksAssociated(with: host).map(\.id))
        savedHosts.removeAll { $0.id == host.id }
        recentHosts.removeAll { $0.hostKey == host.hostKey }
        if !associatedIds.isEmpty {
            bookmarks.removeAll { associatedIds.contains($0.id) }
        }
        keychainStore.deleteAllSecrets(for: host.hostKey)
        persistState()
        if associatedIds.isEmpty {
            showToast("Removed \"\(host.name)\" (~/.ssh/config unchanged)")
        } else {
            showToast("Removed \"\(host.name)\" and \(associatedIds.count) bookmark(s) (~/.ssh/config unchanged)")
        }
    }

    /// Requests inline editing focus on the active pane's address bar (`Cmd+L`).
    public func requestFocusAddressBar(side: PaneSide? = nil) {
        pathEditTargetSide = side ?? activeTab.activePaneSide
        pathEditTriggerCount += 1
    }

    /// Triggers the delete confirmation alert for currently selected files in the active pane.
    public func requestDeleteSelectedInActivePane() {
        let tab = activeTab
        let side = tab.activePaneSide
        if side == .remote && !tab.isConnected { return }
        let selection = side == .local ? tab.localSelection : tab.remoteSelection
        guard !selection.isEmpty else { return }
        let displayed = side == .local ? tab.displayedLocalEntries : tab.displayedRemoteEntries
        let targets = displayed.filter { selection.contains($0.path) }
        guard !targets.isEmpty else { return }
        activeAlert = .deleteFiles(DeleteConfirmationRequest(tabId: tab.id, side: side, entries: targets))
    }

    /// Selects all visible files in the active pane (`Cmd+A`).
    public func selectAllInActivePane() {
        let tab = activeTab
        if tab.activePaneSide == .remote && !tab.isConnected {
            tab.selectAll(side: .local)
        } else {
            tab.selectAll(side: tab.activePaneSide)
        }
    }

    // MARK: - Bookmarks

    /// Adds or updates a bookmark and persists changes.
    public func saveBookmark(_ bookmark: Bookmark) {
        if let idx = bookmarks.firstIndex(where: { $0.id == bookmark.id }) {
            bookmarks[idx] = bookmark
        } else {
            var next = bookmark
            next.sortOrder = (bookmarks.map(\.sortOrder).max() ?? -1) + 1
            bookmarks.append(next)
        }
        persistState()
    }

    /// Removes a bookmark by ID.
    public func deleteBookmark(_ bookmark: Bookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        persistState()
    }

    /// Moves a bookmark earlier or later within its group.
    public func moveBookmark(_ bookmark: Bookmark, offset: Int) {
        let sameKind = bookmarks
            .filter { $0.kind == bookmark.kind }
            .sorted { $0.sortOrder < $1.sortOrder }
        guard let currentIndex = sameKind.firstIndex(where: { $0.id == bookmark.id }) else { return }
        let targetIndex = currentIndex + offset
        guard sameKind.indices.contains(targetIndex) else { return }
        let other = sameKind[targetIndex]
        if let idxA = bookmarks.firstIndex(where: { $0.id == bookmark.id }),
           let idxB = bookmarks.firstIndex(where: { $0.id == other.id }) {
            let tmp = bookmarks[idxA].sortOrder
            bookmarks[idxA].sortOrder = bookmarks[idxB].sortOrder
            bookmarks[idxB].sortOrder = tmp
            persistState()
        }
    }

    /// Activates a bookmark (local path jump, remote path jump with auto-connect, or new paired tab).
    public func openBookmark(_ bookmark: Bookmark) async {
        switch bookmark.kind {
        case .local:
            if let localPath = bookmark.localPath {
                activeTab.navigateLocal(to: localPath, showHidden: showHiddenFiles)
            }
        case .remote:
            guard let remotePath = bookmark.remotePath else { return }
            if activeTab.hostKey == bookmark.hostKey, activeTab.isConnected {
                await activeTab.navigateRemote(to: remotePath, using: coreClient, showHidden: showHiddenFiles)
            } else if let hostKey = bookmark.hostKey {
                await connectByHostKey(hostKey, inTab: activeTab, initialRemotePath: remotePath)
            }
        case .workspacePair:
            let newTab = createNewTab(localPath: bookmark.localPath ?? NSHomeDirectory())
            if let hostKey = bookmark.hostKey {
                await connectByHostKey(hostKey, inTab: newTab, initialRemotePath: bookmark.remotePath)
            }
        }
    }

    /// Resolves a `hostKey` (`config:...` or `saved:...`) and connects the target tab.
    func connectByHostKey(_ hostKey: String, inTab tab: WorkspaceTabState, initialRemotePath: String?) async {
        if hostKey.hasPrefix("config:") {
            let alias = String(hostKey.dropFirst("config:".count))
            if let cfg = sshConfigHosts.first(where: { $0.alias == alias }) {
                await connectConfigHost(cfg, inTab: tab, initialRemotePath: initialRemotePath)
            } else {
                let params = SSHConnectParams(hostKey: hostKey, alias: alias)
                await connectTab(tab, params: params, displayName: alias, initialRemotePath: initialRemotePath)
            }
        } else if let saved = savedHosts.first(where: { $0.hostKey == hostKey }) {
            await connectSavedHost(saved, inTab: tab, initialRemotePath: initialRemotePath)
        } else {
            tab.remoteError = "Referenced host (\(hostKey)) was not found."
        }
    }

    // MARK: - File Actions (Local & Remote)

    /// Executes an input prompt (New File, New Folder, Rename) on local or remote filesystems.
    public func submitInputPrompt(_ request: InputPromptRequest, value: String) async {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch request.kind {
        case .newFile(let tabId, let side):
            guard let tab = tabs.first(where: { $0.id == tabId }) else { return }
            await createFile(named: trimmed, in: tab, side: side)
        case .newFolder(let tabId, let side):
            guard let tab = tabs.first(where: { $0.id == tabId }) else { return }
            await createFolder(named: trimmed, in: tab, side: side)
        case .rename(let tabId, let side, let entry):
            guard let tab = tabs.first(where: { $0.id == tabId }) else { return }
            await renameEntry(entry, to: trimmed, in: tab, side: side)
        }
    }

    /// Creates a new empty file in the specified pane.
    public func createFile(named name: String, in tab: WorkspaceTabState, side: PaneSide) async {
        switch side {
        case .local:
            let full = URL(fileURLWithPath: tab.localPath).appendingPathComponent(name).path
            do {
                try localBrowser.createEmptyFile(at: full)
                tab.refreshLocal(showHidden: showHiddenFiles)
            } catch {
                tab.localError = error.localizedDescription
            }
        case .remote:
            guard let connId = tab.connectionId else { return }
            let full = joinRemotePath(tab.remotePath, name)
            do {
                _ = try await coreClient.createFileRemote(connectionId: connId, path: full)
                await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
            } catch {
                tab.remoteError = error.localizedDescription
            }
        }
    }

    /// Creates a new folder in the specified pane.
    public func createFolder(named name: String, in tab: WorkspaceTabState, side: PaneSide) async {
        switch side {
        case .local:
            let full = URL(fileURLWithPath: tab.localPath).appendingPathComponent(name).path
            do {
                try localBrowser.createDirectory(at: full)
                tab.refreshLocal(showHidden: showHiddenFiles)
            } catch {
                tab.localError = error.localizedDescription
            }
        case .remote:
            guard let connId = tab.connectionId else { return }
            let full = joinRemotePath(tab.remotePath, name)
            do {
                _ = try await coreClient.mkdirRemote(connectionId: connId, path: full)
                await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
            } catch {
                tab.remoteError = error.localizedDescription
            }
        }
    }

    /// Renames a local or remote file entry.
    public func renameEntry(_ entry: FileEntry, to newName: String, in tab: WorkspaceTabState, side: PaneSide) async {
        switch side {
        case .local:
            let parent = URL(fileURLWithPath: entry.path).deletingLastPathComponent()
            let dest = parent.appendingPathComponent(newName).path
            do {
                try localBrowser.renameItem(from: entry.path, to: dest)
                tab.refreshLocal(showHidden: showHiddenFiles)
            } catch {
                tab.localError = error.localizedDescription
            }
        case .remote:
            guard let connId = tab.connectionId else { return }
            let parent = (entry.path as NSString).deletingLastPathComponent
            let dest = joinRemotePath(parent.isEmpty ? "/" : parent, newName)
            do {
                _ = try await coreClient.renameRemote(connectionId: connId, oldPath: entry.path, newPath: dest)
                await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
            } catch {
                tab.remoteError = error.localizedDescription
            }
        }
    }

    /// Confirms and executes deletion of local or remote entries.
    public func confirmDelete(_ request: DeleteConfirmationRequest) async {
        deleteConfirmation = nil
        guard let tab = tabs.first(where: { $0.id == request.tabId }) else { return }
        let paths = request.entries.map(\.path)
        switch request.side {
        case .local:
            do {
                try localBrowser.deleteItems(at: paths)
                tab.refreshLocal(showHidden: showHiddenFiles)
            } catch {
                tab.localError = error.localizedDescription
            }
        case .remote:
            guard let connId = tab.connectionId else { return }
            do {
                _ = try await coreClient.deleteRemote(connectionId: connId, paths: paths, recursive: true)
                await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
            } catch {
                tab.remoteError = error.localizedDescription
            }
        }
    }

    /// Updates POSIX permissions on a remote entry via `sftp.chmod`.
    public func applyChmod(_ request: ChmodRequest, mode: UInt32) async {
        guard let tab = tabs.first(where: { $0.id == request.tabId }),
              let connId = tab.connectionId else { return }
        do {
            _ = try await coreClient.chmodRemote(connectionId: connId, path: request.entry.path, mode: mode)
            await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
            showToast("Updated permissions to \(ByteFormatting.formatOctalMode(mode))")
        } catch {
            tab.remoteError = error.localizedDescription
        }
    }

    /// Copies a file path to the macOS pasteboard.
    public func copyPathToPasteboard(_ path: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(path, forType: .string)
        showToast("Copied path")
    }

    /// Reveals a local file or directory in macOS Finder.
    public func revealInFinder(_ path: String) {
        localBrowser.revealInFinder(path: path)
    }

    /// Opens a remote file with a matching custom extension app association or falls back to the macOS default app (download-only preview, no sync-back watcher).
    public func openRemoteWithDefaultApp(_ entry: FileEntry, in tab: WorkspaceTabState) async {
        guard !entry.isDir, let connId = tab.connectionId else { return }
        inFlightPreviewCount += 1
        defer { inFlightPreviewCount -= 1 }
        let cacheDir = previewCacheDirectory(for: tab.hostKey ?? "remote")
        do {
            let result = try await coreClient.downloadPreview(
                TransferDownloadPreviewParams(
                    connectionId: connId,
                    remotePath: entry.path,
                    cacheDir: cacheDir
                )
            )
            let fileURL = URL(fileURLWithPath: result.localPath)
            openLocalFileRespectingAssociations(fileURL)
            showToast(L10n.t("已打开预览：\(entry.name)", "Opened preview of \(entry.name)", lang: appLanguage))
        } catch {
            tab.remoteError = error.localizedDescription
        }
    }

    /// Handles double-clicking a remote file according to `remoteDoubleClickAction` (`open` / `download` / `ask`).
    public func handleRemoteFileDoubleClick(_ entry: FileEntry, in tab: WorkspaceTabState) async {
        guard !entry.isDir else { return }
        switch remoteDoubleClickAction {
        case .open:
            await openRemoteWithDefaultApp(entry, in: tab)
        case .download:
            await enqueueDownload(remoteEntries: [entry], toLocalDirectory: tab.localPath, in: tab)
        case .ask:
            activeAlert = .remoteDoubleClickAsk(RemoteDoubleClickAskRequest(tabId: tab.id, entry: entry))
        }
    }

    /// Resolves the best matching `FileAssociation` for a given file name or path (case-insensitive).
    public func matchingFileAssociation(for fileNameOrPath: String) -> FileAssociation? {
        fileAssociations.first(where: { $0.matches(fileNameOrPath: fileNameOrPath) })
    }

    /// Opens a downloaded local file using a matched extension-specific `.app`, falling back to `NSWorkspace.shared.open`.
    private func openLocalFileRespectingAssociations(_ fileURL: URL) {
        if let association = matchingFileAssociation(for: fileURL.lastPathComponent),
           FileManager.default.fileExists(atPath: association.appPath) {
            let appURL = URL(fileURLWithPath: association.appPath)
            NSWorkspace.shared.open(
                [fileURL],
                withApplicationAt: appURL,
                configuration: NSWorkspace.OpenConfiguration()
            )
            return
        }
        NSWorkspace.shared.open(fileURL)
    }

    /// Downloads selected remote entries directly into the configured default download folder (`~/Downloads` by default).
    public func downloadToDefaultDirectory(_ entries: [FileEntry], in tab: WorkspaceTabState) async {
        let destination = resolvedDefaultDownloadDir
        try? FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
        await enqueueDownload(remoteEntries: entries, toLocalDirectory: destination, in: tab)
    }

    /// Returns the effective local default download folder path (`~/Downloads` when unconfigured).
    public var resolvedDefaultDownloadDir: String {
        let trimmed = defaultDownloadDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return (trimmed as NSString).expandingTildeInPath
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads").path
    }

    /// Opens a local file with its default macOS application.
    public func openLocalWithDefaultApp(_ entry: FileEntry) {
        guard !entry.isDir else { return }
        localBrowser.openWithDefaultApp(path: entry.path)
    }

    // MARK: - Transfers & Drag-and-Drop

    /// Enqueues local files/folders to upload into a remote directory.
    public func enqueueUpload(
        localURLs: [URL],
        toRemoteDirectory remoteDir: String,
        in tab: WorkspaceTabState,
        policy: ConflictPolicy = .ask
    ) async {
        guard let connId = tab.connectionId else {
            tab.remoteError = "Connect to a remote host before uploading."
            return
        }
        let fm = FileManager.default
        let items: [TransferEnqueueItem] = localURLs.map { url in
            var isDir: ObjCBool = false
            fm.fileExists(atPath: url.path, isDirectory: &isDir)
            return TransferEnqueueItem(
                localPath: url.path,
                remotePath: joinRemotePath(remoteDir, url.lastPathComponent),
                isDir: isDir.boolValue
            )
        }
        guard !items.isEmpty else { return }
        let hostKey = tab.hostKey
        let hostDisplayName = tab.hostDisplayName
        do {
            let result = try await coreClient.enqueueTransfer(
                TransferEnqueueParams(
                    connectionId: connId,
                    direction: .upload,
                    items: items,
                    defaultConflictPolicy: policy
                )
            )
            transferStore.recordEnqueuedBatch(
                result: result, connectionId: connId, direction: .upload,
                hostKey: hostKey, hostDisplayName: hostDisplayName, policy: policy
            )
        } catch {
            tab.remoteError = error.localizedDescription
        }
    }

    /// Enqueues remote entries to download into a local directory.
    public func enqueueDownload(
        remoteEntries: [FileEntry],
        toLocalDirectory localDir: String,
        in tab: WorkspaceTabState,
        policy: ConflictPolicy = .ask
    ) async {
        guard let connId = tab.connectionId else { return }
        let items: [TransferEnqueueItem] = remoteEntries.map { entry in
            TransferEnqueueItem(
                localPath: URL(fileURLWithPath: localDir).appendingPathComponent(entry.name).path,
                remotePath: entry.path,
                isDir: entry.isDir
            )
        }
        guard !items.isEmpty else { return }
        let hostKey = tab.hostKey
        let hostDisplayName = tab.hostDisplayName
        do {
            let result = try await coreClient.enqueueTransfer(
                TransferEnqueueParams(
                    connectionId: connId,
                    direction: .download,
                    items: items,
                    defaultConflictPolicy: policy
                )
            )
            transferStore.recordEnqueuedBatch(
                result: result, connectionId: connId, direction: .download,
                hostKey: hostKey, hostDisplayName: hostDisplayName, policy: policy
            )
        } catch {
            tab.remoteError = error.localizedDescription
        }
    }

    /// Downloads a single remote entry directly to an arbitrary destination URL for Finder drag-out promises.
    public func downloadPromiseToFinder(
        entry: FileEntry,
        destinationURL: URL,
        connectionId: String
    ) async throws {
        if !entry.isDir {
            inFlightPreviewCount += 1
            defer { inFlightPreviewCount -= 1 }
            let cacheDir = destinationURL.deletingLastPathComponent().path
            let preview = try await coreClient.downloadPreview(
                TransferDownloadPreviewParams(
                    connectionId: connectionId,
                    remotePath: entry.path,
                    cacheDir: cacheDir
                )
            )
            if preview.localPath != destinationURL.path {
                let fm = FileManager.default
                if fm.fileExists(atPath: destinationURL.path) {
                    try fm.removeItem(at: destinationURL)
                }
                try fm.moveItem(atPath: preview.localPath, toPath: destinationURL.path)
            }
        } else {
            let result = try await coreClient.enqueueTransfer(
                TransferEnqueueParams(
                    connectionId: connectionId,
                    direction: .download,
                    items: [
                        TransferEnqueueItem(
                            localPath: destinationURL.path,
                            remotePath: entry.path,
                            isDir: true
                        )
                    ],
                    defaultConflictPolicy: .overwrite
                )
            )
            let tab = tabs.first { $0.connectionId == connectionId }
            transferStore.recordEnqueuedBatch(
                result: result, connectionId: connectionId, direction: .download,
                hostKey: tab?.hostKey, hostDisplayName: tab?.hostDisplayName, policy: .overwrite
            )
        }
    }

    // MARK: - Archives

    /// Runs `archive.compress` and surfaces structured `ERR_REMOTE_COMMAND_MISSING` fallback alerts.
    public func compressArchive(
        request: CompressRequest,
        outputName: String,
        format: ArchiveFormat
    ) async {
        guard let tab = tabs.first(where: { $0.id == request.tabId }) else { return }
        let scope: ArchiveScope = request.side == .remote ? .remote : .local
        let params = ArchiveCompressParams(
            scope: scope,
            connectionId: scope == .remote ? tab.connectionId : nil,
            workingDir: request.workingDir,
            targets: request.targets,
            outputName: outputName,
            format: format
        )
        do {
            let result = try await coreClient.compressArchive(params)
            if scope == .remote {
                await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
            } else {
                tab.refreshLocal(showHidden: showHiddenFiles)
            }
            showToast("Created archive \(URL(fileURLWithPath: result.outputPath).lastPathComponent)")
        } catch let coreError as CoreError {
            if coreError.errorKey == .remoteCommandMissing {
                missingCommandAlert = MissingRemoteCommandAlert(
                    command: coreError.data?.command ?? "zip",
                    suggestion: coreError.data?.suggestion,
                    detail: coreError.data?.detail,
                    fallbackCompress: coreError.data?.suggestion == "tar.gz" ? request : nil
                )
            } else if coreError.errorKey == .remoteExecUnsupported {
                globalBannerError = coreError.errorDescription
            } else {
                if scope == .remote {
                    tab.remoteError = coreError.errorDescription
                } else {
                    tab.localError = coreError.errorDescription
                }
            }
        } catch {
            if scope == .remote {
                tab.remoteError = error.localizedDescription
            } else {
                tab.localError = error.localizedDescription
            }
        }
    }

    /// Runs `archive.extract` on a local or remote archive file.
    public func extractArchive(_ entry: FileEntry, in tab: WorkspaceTabState, side: PaneSide) async {
        let scope: ArchiveScope = side == .remote ? .remote : .local
        let destDir = side == .remote ? tab.remotePath : tab.localPath
        do {
            _ = try await coreClient.extractArchive(
                ArchiveExtractParams(
                    scope: scope,
                    connectionId: scope == .remote ? tab.connectionId : nil,
                    archivePath: entry.path,
                    destDir: destDir
                )
            )
            if scope == .remote {
                await tab.refreshRemote(using: coreClient, showHidden: showHiddenFiles)
            } else {
                tab.refreshLocal(showHidden: showHiddenFiles)
            }
            showToast("Extracted \(entry.name)")
        } catch let coreError as CoreError {
            if coreError.errorKey == .remoteCommandMissing {
                missingCommandAlert = MissingRemoteCommandAlert(
                    command: coreError.data?.command ?? "unzip",
                    suggestion: coreError.data?.suggestion,
                    detail: coreError.data?.detail,
                    fallbackCompress: nil
                )
            } else if coreError.errorKey == .remoteExecUnsupported {
                globalBannerError = coreError.errorDescription
            } else {
                if scope == .remote {
                    tab.remoteError = coreError.errorDescription
                } else {
                    tab.localError = coreError.errorDescription
                }
            }
        } catch {
            if scope == .remote {
                tab.remoteError = error.localizedDescription
            } else {
                tab.localError = error.localizedDescription
            }
        }
    }

    // MARK: - Directory Diff & Sync

    /// Launches a cancellable `diff.compare` scan for the given tab.
    public func startDiffScan(for tab: WorkspaceTabState) {
        guard let connId = tab.connectionId else {
            tab.diffError = "Connect to a remote host before comparing directories."
            return
        }
        tab.cancelDiffScan()
        tab.viewMode = .diff
        tab.isScanningDiff = true
        tab.diffError = nil
        tab.diffProgress = nil

        let params = DiffCompareParams(
            connectionId: connId,
            localDir: tab.localPath,
            remoteDir: tab.remotePath,
            ignorePatterns: diffIgnorePatterns,
            mtimeToleranceSec: diffMtimeToleranceSec,
            includeSame: tab.diffIncludeSame
        )

        tab.diffScanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await self.coreClient.compareDiff(params)
                if Task.isCancelled { return }
                tab.diffResult = result
                tab.diffSelectedPaths = Set(
                    result.items.filter { $0.status != .same }.map(\.relativePath)
                )
            } catch is CancellationError {
                tab.diffError = nil
            } catch let coreError as CoreError where coreError.errorKey == .cancelled {
                tab.diffError = nil
            } catch {
                tab.diffError = error.localizedDescription
            }
            tab.isScanningDiff = false
            tab.diffScanTask = nil
        }
    }

    /// Enqueues selected diff items into the unified transfer queue for Push (upload) or Pull (download).
    public func syncDiffItems(in tab: WorkspaceTabState, direction: TransferDirection) async {
        guard let connId = tab.connectionId, let result = tab.diffResult else { return }
        let selected = result.items.filter { tab.diffSelectedPaths.contains($0.relativePath) }
        var enqueueItems: [TransferEnqueueItem] = []

        for item in selected {
            let localPath = URL(fileURLWithPath: result.localDir).appendingPathComponent(item.relativePath).path
            let remotePath = joinRemotePath(result.remoteDir, item.relativePath)
            switch direction {
            case .upload:
                guard item.localMeta != nil else { continue }
                enqueueItems.append(TransferEnqueueItem(localPath: localPath, remotePath: remotePath, isDir: item.isDir))
            case .download:
                guard item.remoteMeta != nil else { continue }
                enqueueItems.append(TransferEnqueueItem(localPath: localPath, remotePath: remotePath, isDir: item.isDir))
            }
        }

        guard !enqueueItems.isEmpty else {
            showToast(direction == .upload ? "No selected items exist locally to push" : "No selected items exist remotely to pull")
            return
        }

        let hostKey = tab.hostKey
        let hostDisplayName = tab.hostDisplayName
        do {
            let batch = try await coreClient.enqueueTransfer(
                TransferEnqueueParams(
                    connectionId: connId,
                    direction: direction,
                    items: enqueueItems,
                    defaultConflictPolicy: .ask
                )
            )
            transferStore.recordEnqueuedBatch(
                result: batch, connectionId: connId, direction: direction,
                hostKey: hostKey, hostDisplayName: hostDisplayName, policy: .ask
            )
            showToast("Queued \(enqueueItems.count) item(s) to \(direction == .upload ? "Push" : "Pull")")
        } catch {
            tab.diffError = error.localizedDescription
        }
    }

    // MARK: - Preview Cache & Utilities

    /// Default preview cache root inside macOS user Caches directory.
    public static var defaultPreviewCacheRootPath: String {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return caches
            .appendingPathComponent("com.sftpui.app", isDirectory: true)
            .appendingPathComponent("preview", isDirectory: true)
            .path
    }

    /// Returns the active preview cache root path (honoring `customPreviewCacheDir` when configured).
    public var previewCacheRootPath: String {
        let trimmed = customPreviewCacheDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return (trimmed as NSString).expandingTildeInPath
        }
        return Self.defaultPreviewCacheRootPath
    }

    /// Computes total disk usage in bytes under `previewCacheRootPath`.
    public func computePreviewCacheSizeBytes() -> Int64 {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: previewCacheRootPath, isDirectory: true)
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    /// Default diagnostics log directory (`~/Library/Logs/SFTPUI`).
    public static var defaultDiagnosticsLogDir: String {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Logs/SFTPUI", isDirectory: true)
            .path
    }

    /// Effective diagnostics log directory (honoring `diagnosticsLogDir` when configured).
    public var resolvedDiagnosticsLogDir: String {
        let trimmed = diagnosticsLogDir.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultDiagnosticsLogDir : (trimmed as NSString).expandingTildeInPath
    }

    /// Lists available diagnostic log files from the core engine.
    public func listDiagnosticLogs() async -> [DiagnosticLogFile] {
        do {
            let result = try await coreClient.listDiagnosticLogs(SystemListLogsParams(logDir: resolvedDiagnosticsLogDir))
            return result.files
        } catch {
            return []
        }
    }

    /// Reads the tail contents of a single diagnostic log file via `system.readLog`.
    public func readDiagnosticLog(path: String, maxBytes: Int = 65_536) async -> SystemReadLogResult? {
        try? await coreClient.readDiagnosticLog(SystemReadLogParams(path: path, maxBytes: maxBytes))
    }

    /// Clears all `.log` files in the diagnostics directory via `system.clearLogs`.
    public func clearDiagnosticLogs() async -> Int {
        do {
            let res = try await coreClient.clearDiagnosticLogs(SystemClearLogsParams(logDir: resolvedDiagnosticsLogDir))
            showToast(L10n.t("已清空 \(res.removedCount) 个日志文件", "Cleared \(res.removedCount) log file(s)", lang: appLanguage))
            return res.removedCount
        } catch {
            globalBannerError = error.localizedDescription
            return 0
        }
    }

    /// Runs a non-destructive Keychain availability probe and updates `keychainAvailable` and `keychainStatusDetail`.
    public func refreshKeychainHealth() {
        let probe = keychainStore.checkAvailability()
        keychainAvailable = probe.available
        keychainStatusDetail = probe.detail
    }

    // MARK: - Appearance, Recent Hosts & Fonts

    /// Returns a scaled UI font honoring `uiFontFamily` and `uiFontSize` (`12...18`).
    public func uiFont(sizeDelta: CGFloat = 0, weight: Font.Weight = .regular) -> Font {
        let resolvedSize = max(10, CGFloat(uiFontSize) + sizeDelta)
        if uiFontFamily == "System" || uiFontFamily.isEmpty {
            return .system(size: resolvedSize, weight: weight)
        }
        return .custom(uiFontFamily, size: resolvedSize).weight(weight)
    }

    /// Returns a scaled monospaced font proportional to `uiFontSize`.
    public func monoFont(sizeDelta: CGFloat = -1, weight: Font.Weight = .regular) -> Font {
        let resolvedSize = max(10, CGFloat(uiFontSize) + sizeDelta)
        return .system(size: resolvedSize, weight: weight, design: .monospaced)
    }

    /// Records a host connection into `recentHosts`, deduplicating by `hostKey` or identical endpoint and capping at 5 entries.
    public func recordRecentHost(hostKey: String, displayName: String, endpoint: String) {
        recentHosts.removeAll {
            $0.hostKey == hostKey || ($0.displayName == displayName && $0.endpoint == endpoint)
        }
        recentHosts.insert(
            RecentHostEntry(hostKey: hostKey, displayName: displayName, endpoint: endpoint),
            at: 0
        )
        if recentHosts.count > 5 {
            recentHosts = Array(recentHosts.prefix(5))
        }
        persistState()
    }

    /// Connects a workspace tab to a recently used host entry.
    public func connectRecentHost(_ entry: RecentHostEntry, inTab targetTab: WorkspaceTabState? = nil) async {
        let tab = targetTab ?? activeTab
        await connectByHostKey(entry.hostKey, inTab: tab, initialRemotePath: nil)
    }

    // MARK: - Session Restoration

    /// Captures snapshots of all currently open tabs for session restoration.
    public func currentTabSnapshots() -> [SavedTabSnapshot] {
        tabs.map { tab in
            SavedTabSnapshot(
                localPath: tab.localPath,
                hostKey: tab.hostKey,
                hostDisplayName: tab.hostDisplayName,
                remotePath: tab.remotePath
            )
        }
    }

    /// Saves the current open tab snapshots to disk when `restoreLastSession` is enabled.
    public func saveCurrentSessionSnapshot() {
        guard restoreLastSession else { return }
        savedSessionTabs = currentTabSnapshots()
        persistState()
    }

    /// Restores previously saved tabs on initial startup when `restoreLastSession` is enabled.
    private func restoreSavedSessionIfNeeded() async {
        guard !hasRestoredSession else { return }
        hasRestoredSession = true
        guard restoreLastSession, !savedSessionTabs.isEmpty else { return }

        let snapshots = savedSessionTabs
        var restoredTabs: [WorkspaceTabState] = []
        for snap in snapshots {
            let localPath = FileManager.default.fileExists(atPath: snap.localPath) ? snap.localPath : NSHomeDirectory()
            let tab = WorkspaceTabState(
                localPath: localPath,
                hostKey: snap.hostKey,
                hostDisplayName: snap.hostDisplayName,
                remotePath: snap.remotePath
            )
            tab.refreshLocal(showHidden: showHiddenFiles)
            restoredTabs.append(tab)
        }
        guard !restoredTabs.isEmpty else { return }
        tabs = restoredTabs
        activeTabId = restoredTabs[0].id

        for (tab, snap) in zip(restoredTabs, snapshots) {
            if let hostKey = snap.hostKey, !hostKey.isEmpty {
                // Leave hosts with restored transfers dormant until the user requests a connection.
                if transferStore.items.contains(where: { $0.isRestoredFromDisk && $0.hostKey == hostKey }) { continue }
                await connectByHostKey(hostKey, inTab: tab, initialRemotePath: snap.remotePath)
            }
        }
    }

    // MARK: - Shortcuts & Tab Navigation

    /// Returns the effective `ShortcutBinding` for an in-app action (custom override or built-in default).
    public func shortcut(for action: ShortcutActionID) -> ShortcutBinding {
        customShortcuts[action.rawValue] ?? action.defaultBinding
    }

    /// Assigns a customized `ShortcutBinding` for an in-app action and persists preferences.
    public func setShortcut(_ binding: ShortcutBinding, for action: ShortcutActionID) {
        if binding == action.defaultBinding {
            customShortcuts.removeValue(forKey: action.rawValue)
        } else {
            customShortcuts[action.rawValue] = binding
        }
        persistState()
    }

    /// Resets a single in-app shortcut back to its built-in default.
    public func resetShortcut(for action: ShortcutActionID) {
        customShortcuts.removeValue(forKey: action.rawValue)
        persistState()
    }

    /// Resets all customized in-app shortcuts back to built-in defaults.
    public func resetAllShortcuts() {
        customShortcuts.removeAll()
        persistState()
    }

    /// Switches to the tab at zero-based `index` if within bounds (`Cmd+1..9`).
    public func selectTab(atIndex index: Int) {
        guard tabs.indices.contains(index) else { return }
        activeTabId = tabs[index].id
    }

    /// Activates the previous workspace tab (wrapping around).
    public func selectPreviousTab() {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == activeTabId }) else { return }
        let prev = (idx - 1 + tabs.count) % tabs.count
        activeTabId = tabs[prev].id
    }

    /// Activates the next workspace tab (wrapping around).
    public func selectNextTab() {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == activeTabId }) else { return }
        let next = (idx + 1) % tabs.count
        activeTabId = tabs[next].id
    }

    /// Matches a live `NSEvent` against `Cmd+1..9` tab switching and all customizable in-app shortcuts.
    public func handleKeyDownShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command, let chars = event.charactersIgnoringModifiers, let digit = Int(chars), (1...9).contains(digit) {
            let targetIndex = digit - 1
            if tabs.indices.contains(targetIndex) {
                selectTab(atIndex: targetIndex)
                return true
            }
        }

        for action in ShortcutActionID.allCases {
            if shortcut(for: action).matches(event: event) {
                executeShortcutAction(action)
                return true
            }
        }
        return false
    }

    /// Executes a matched `ShortcutActionID` on `@MainActor`.
    public func executeShortcutAction(_ action: ShortcutActionID) {
        switch action {
        case .newTab:
            createNewTab()
        case .closeTab:
            Task { await closeTab(activeTabId) }
        case .prevTab:
            selectPreviousTab()
        case .nextTab:
            selectNextTab()
        case .refresh:
            Task { await refreshActiveTab() }
        case .focusAddress:
            requestFocusAddressBar()
        case .newFolder:
            let tab = activeTab
            let side: PaneSide = (tab.activePaneSide == .remote && tab.isConnected) ? .remote : .local
            let targetPath = side == .remote ? tab.remotePath : tab.localPath
            activeSheet = .inputPrompt(
                InputPromptRequest(
                    kind: .newFolder(tabId: tab.id, side: side),
                    title: L10n.t("新建文件夹", "New Folder", lang: appLanguage),
                    message: L10n.t("在 \(targetPath) 中新建文件夹", "Create a new folder in \(targetPath)", lang: appLanguage),
                    placeholder: "folder-name",
                    confirmLabel: L10n.t("创建", "Create", lang: appLanguage)
                )
            )
        case .openFile:
            let tab = activeTab
            if tab.activePaneSide == .remote,
               let remotePath = tab.remoteSelection.first,
               let entry = tab.remoteEntries.first(where: { $0.path == remotePath && !$0.isDir }) {
                Task { await openRemoteWithDefaultApp(entry, in: tab) }
            } else if let localPath = tab.localSelection.first,
                      let entry = tab.localEntries.first(where: { $0.path == localPath && !$0.isDir }) {
                openLocalWithDefaultApp(entry)
            }
        case .toggleHidden:
            Task { await toggleShowHiddenFiles() }
        case .selectAll:
            selectAllInActivePane()
        case .deleteSelected:
            requestDeleteSelectedInActivePane()
        case .openSettings:
            activeSheet = .settings
        }
    }

    // MARK: - Window, Global Hotkey & Menu Bar Integrations

    /// Registers the concrete `NSWindow` hosting `MainContentView` so window restoration never hits internal helper windows.
    public func registerMainWindow(_ window: NSWindow) {
        guard !window.isSheet, !(window is NSPanel) else { return }
        mainWindow = window
    }

    /// Resolves the primary SFTP UI application window while excluding sheets, panels, and SwiftUI auxiliary helper windows.
    public func resolveMainWindow() -> NSWindow? {
        if let mainWindow, !mainWindow.isSheet, !(mainWindow is NSPanel) {
            return mainWindow
        }
        guard NSApp != nil else { return nil }
        if let titled = NSApp.windows.first(where: {
            $0.title == "SFTP UI" && !$0.isSheet && !($0 is NSPanel)
        }) {
            mainWindow = titled
            return titled
        }
        if let fallback = NSApp.windows.first(where: {
            $0.canBecomeMain && !$0.isSheet && !($0 is NSPanel) && $0.frame.width >= 900
        }) {
            mainWindow = fallback
            return fallback
        }
        return nil
    }

    /// Indicates whether the primary SFTP UI window is currently visible, unminimized, on the active Space, and frontmost.
    public var isMainWindowFrontmost: Bool {
        guard NSApp != nil, let window = resolveMainWindow() else { return false }
        return NSApp.isActive && window.isVisible && !window.isMiniaturized && window.isOnActiveSpace
    }

    /// Brings the primary SFTP UI window to the front and activates the application (reopening via `WindowGroup` if closed).
    public func showMainWindow(openSettings: Bool = false) {
        guard NSApp != nil else { return }
        let performActivation: @MainActor () -> Void = { [weak self] in
            guard let self, NSApp != nil else { return }
            NSApp.unhide(nil)
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            NSApp.activate()
            if let window = self.resolveMainWindow() {
                if window.isMiniaturized {
                    window.deminiaturize(nil)
                }
                window.orderFrontRegardless()
                window.makeKeyAndOrderFront(nil)
                if let attachedSheet = window.attachedSheet {
                    attachedSheet.makeKeyAndOrderFront(nil)
                }
            } else {
                self.openMainWindowHandler?()
            }
            if openSettings {
                self.activeSheet = .settings
            }
        }

        // Run immediately and once more on the next main run-loop turn so NSMenu dismissal cannot steal focus back.
        performActivation()
        DispatchQueue.main.async {
            performActivation()
        }
    }

    /// Hides the primary SFTP UI window cleanly into the background without hiding the menu bar status item.
    public func hideMainWindow() {
        guard NSApp != nil, let window = resolveMainWindow() else { return }
        window.orderOut(nil)
    }

    /// Toggles showing/activating or hiding the main SFTP UI window (used by global hotkey & menu bar).
    public func toggleMainWindowVisibility() {
        guard NSApp != nil else { return }
        if isMainWindowFrontmost {
            hideMainWindow()
        } else {
            showMainWindow()
        }
    }

    /// Synchronizes the macOS Carbon global hotkey registration with current settings.
    public func applyGlobalHotKey() {
        guard NSApp != nil else { return }
        GlobalHotKeyManager.shared.configure(
            enabled: globalHotkeyEnabled,
            binding: globalHotkey
        ) { [weak self] in
            self?.toggleMainWindowVisibility()
        }
    }

    /// Synchronizes the macOS menu bar status item with `showMenuBarIcon`.
    public func applyMenuBarIcon() {
        guard NSApp != nil else { return }
        menuBarController.configure(store: self, enabled: showMenuBarIcon)
    }

    /// Tears down global hotkey and menu bar integrations prior to application exit.
    public func teardownSystemIntegrations() {
        sleepAssertionController.release()
        GlobalHotKeyManager.shared.shutdown()
        menuBarController.removeStatusItem()
    }

    /// Reliably quits the application from menu bar or background state, running full graceful shutdown before terminating.
    public func requestQuitApplication() {
        guard NSApp != nil else { return }
        // Defer out of NSMenu's event-tracking run-loop mode so termination is never ignored when triggered from NSStatusItem.
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                NSApp.terminate(nil)
                return
            }
            Task { @MainActor in
                self.activeSheet = nil
                self.activeAlert = nil
                self.teardownSystemIntegrations()
                await self.shutdown()

                // Close any hidden or visible windows so SwiftUI cannot veto termination from background mode.
                for window in NSApp.windows {
                    window.orderOut(nil)
                }
                NSApp.terminate(nil)

                // Safety net: if macOS stalls NSApp.terminate while app is backgrounded without foreground events, exit cleanly now that shutdown has finished.
                try? await Task.sleep(for: .milliseconds(350))
                exit(0)
            }
        }
    }

    /// Explicitly updates hidden file visibility across all tabs and persists the preference.
    public func setShowHiddenFiles(_ visible: Bool) async {
        guard showHiddenFiles != visible else { return }
        await toggleShowHiddenFiles()
    }

    /// Resets directory diff ignore patterns back to built-in defaults and persists state.
    public func resetDiffIgnorePatterns() {
        diffIgnorePatterns = PersistedAppState.defaultIgnorePatterns
        persistState()
        showToast("Restored default diff ignore patterns")
    }

    /// Returns the preview cache directory for a given host key.
    public func previewCacheDirectory(for hostKey: String) -> String {
        let sanitized = hostKey.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        return URL(fileURLWithPath: previewCacheRootPath, isDirectory: true)
            .appendingPathComponent(sanitized, isDirectory: true)
            .path
    }

    /// Clears temporary preview files downloaded for default-app viewing.
    public func cleanupPreviewCache() {
        try? FileManager.default.removeItem(atPath: previewCacheRootPath)
    }

    /// Joins a POSIX remote directory and relative component cleanly.
    public func joinRemotePath(_ dir: String, _ name: String) -> String {
        let cleanDir = WorkspaceTabState.normalizeRemotePath(dir)
        let cleanName = name.hasPrefix("/") ? String(name.dropFirst()) : name
        return cleanDir == "/" ? "/\(cleanName)" : "\(cleanDir)/\(cleanName)"
    }

    /// Displays a transient status toast message for 3 seconds.
    public func showToast(_ message: String) {
        statusToast = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if self?.statusToast == message {
                self?.statusToast = nil
            }
        }
    }
}
