import SwiftUI

/// Entry point for the native macOS SFTP UI application.
@main
public struct SFTPUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = AppStore()

    /// Creates the application instance.
    public init() {}

    /// Defines the main macOS window group and native keyboard shortcut menu commands.
    public var body: some Scene {
        WindowGroup("SFTP UI", id: "main") {
            MainContentView(store: store)
                .onAppear {
                    appDelegate.store = store
                }
        }
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    store.showMainWindow(openSettings: true)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .newItem) {
                Button("New Workspace Tab") {
                    store.createNewTab()
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("Close Workspace Tab") {
                    Task { await store.closeTab(store.activeTabId) }
                }
                .keyboardShortcut("w", modifiers: .command)

                Divider()

                Button("Add SSH Host…") {
                    store.activeSheet = .hostEditor(nil)
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Button("Add Bookmark…") {
                    store.activeSheet = .bookmarkEditor(nil)
                }
                .keyboardShortcut("d", modifiers: .command)
            }

            CommandMenu("Workspace") {
                Button("Refresh Active Tab") {
                    Task { await store.refreshActiveTab() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("New Folder") {
                    let tab = store.activeTab
                    let side: PaneSide = tab.isConnected ? .remote : .local
                    let targetPath = side == .remote ? tab.remotePath : tab.localPath
                    store.activeSheet = .inputPrompt(
                        InputPromptRequest(
                            kind: .newFolder(tabId: tab.id, side: side),
                            title: "New Folder",
                            message: "Create a new folder in \(targetPath)",
                            placeholder: "folder-name",
                            confirmLabel: "Create"
                        )
                    )
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Button("Open Selected File with Default App") {
                    openSelectedFileWithDefaultApp()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Edit Active Address Bar") {
                    store.requestFocusAddressBar()
                }
                .keyboardShortcut("l", modifiers: .command)

                Button("Select All in Active Pane") {
                    store.selectAllInActivePane()
                }
                .keyboardShortcut("a", modifiers: .command)

                Button("Delete Selected Items…") {
                    store.requestDeleteSelectedInActivePane()
                }
                .keyboardShortcut(.delete, modifiers: .command)

                Divider()

                Button(store.showHiddenFiles ? "Hide Hidden Files" : "Show Hidden Files") {
                    Task { await store.toggleShowHiddenFiles() }
                }
                .keyboardShortcut(".", modifiers: [.command, .shift])

                Button(store.activeTab.viewMode == .diff ? "Exit Diff Compare" : "Compare Local & Remote Directories") {
                    let tab = store.activeTab
                    if tab.viewMode == .diff {
                        tab.viewMode = .browser
                    } else if tab.isConnected {
                        store.startDiffScan(for: tab)
                    }
                }
                .disabled(!store.activeTab.isConnected)

                Divider()

                Button("Clear Preview Cache") {
                    store.cleanupPreviewCache()
                    store.showToast("Cleared preview cache")
                }

                if !store.coreClient.isMock {
                    Button("Switch to Mock Engine") {
                        Task { await store.switchToMockEngine() }
                    }
                }
            }
        }
    }

    /// Opens the currently selected remote or local file using macOS default application (`Cmd+O`).
    @MainActor
    private func openSelectedFileWithDefaultApp() {
        let tab = store.activeTab
        if let remotePath = tab.remoteSelection.first,
           let entry = tab.remoteEntries.first(where: { $0.path == remotePath && !$0.isDir }) {
            Task { await store.openRemoteWithDefaultApp(entry, in: tab) }
            return
        }
        if let localPath = tab.localSelection.first,
           let entry = tab.localEntries.first(where: { $0.path == localPath && !$0.isDir }) {
            store.openLocalWithDefaultApp(entry)
        }
    }
}
