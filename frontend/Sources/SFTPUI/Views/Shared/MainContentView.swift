import AppKit
import SwiftUI

/// Root window layout wiring Sidebar, Multi-Tab Dual-Pane Workspace, Transfer Drawer, Sheets, Keyboard Shortcuts, and Unified Alerts.
public struct MainContentView: View {
    @Environment(\.openWindow) private var openWindow
    @Bindable public var store: AppStore
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var keyMonitor: Any?
    @State private var flagsMonitor: Any?

    /// Creates a `MainContentView`.
    public init(store: AppStore) {
        self.store = store
    }

    /// Renders the complete macOS SFTP UI shell with all sheets, prompts, keyboard monitors, and unified alerts.
    public var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(store: store)
        } detail: {
            VStack(spacing: 0) {
                TopTabBarView(store: store)
                    .zIndex(30)
                Divider()

                if let startupError = store.engineStartupError {
                    InlineErrorBanner(
                        message: startupError,
                        actionTitle: store.canSwitchToMock ? "Switch to Mock Engine" : "Retry",
                        onAction: {
                            Task {
                                if store.canSwitchToMock {
                                    await store.switchToMockEngine()
                                } else {
                                    await store.bootstrap()
                                }
                            }
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }

                if let globalError = store.globalBannerError {
                    InlineErrorBanner(
                        message: globalError,
                        onDismiss: { store.globalBannerError = nil }
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }

                DualPaneWorkspaceView(store: store, tab: store.activeTab)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                TransferDrawerView(store: store)
            }
            .overlay(alignment: .bottomTrailing) {
                if let toast = store.statusToast {
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                        .padding(.trailing, 16)
                        .padding(.bottom, store.transferStore.isDrawerExpanded ? 176 : 48)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.18), value: store.statusToast)
        }
        .frame(minWidth: 1120, minHeight: 720)
        .preferredColorScheme(store.appTheme.colorScheme)
        .background {
            ZStack {
                if store.useGlassBackground {
                    VisualEffectBackgroundView()
                        .ignoresSafeArea()
                }
                WindowAppearanceConfigurator(
                    windowOpacity: store.windowOpacity,
                    useGlassBackground: store.useGlassBackground,
                    keepRunningInBackground: store.keepRunningInBackground,
                    onWindowResolved: { window in
                        store.registerMainWindow(window)
                    }
                )
                .allowsHitTesting(false)
            }
        }
        .task {
            await store.bootstrap()
        }
        .onAppear {
            store.openMainWindowHandler = { openWindow(id: "main") }
            installKeyboardMonitor()
        }
        .onDisappear {
            removeKeyboardMonitor()
        }
        .sheet(item: $store.activeSheet) { sheet in
            switch sheet {
            case .hostEditor(let host):
                HostEditorSheet(store: store, existingHost: host)
            case .bookmarkEditor(let bookmark):
                BookmarkEditorSheet(store: store, existingBookmark: bookmark)
            case .compress(let request):
                CompressSheet(store: store, request: request)
            case .chmod(let request):
                ChmodSheet(store: store, request: request)
            case .inputPrompt(let request):
                InputPromptSheet(store: store, request: request)
            case .settings:
                SettingsSheet(store: store)
            }
        }
        .sheet(
            item: Binding(
                get: { store.transferStore.currentConflict },
                set: { _ in }
            )
        ) { conflict in
            ConflictResolutionSheet(store: store, conflict: conflict)
                .interactiveDismissDisabled()
        }
        .sheet(
            item: Binding(
                get: { store.currentHostKeyPrompt },
                set: { _ in }
            )
        ) { prompt in
            HostKeyPromptSheet(store: store, prompt: prompt)
                .interactiveDismissDisabled()
        }
        .alert(item: $store.activeAlert) { alert in
            buildAlert(for: alert)
        }
    }

    /// Builds a single unified macOS Alert for file deletion, host deletion, or missing remote archive tools.
    private func buildAlert(for activeAlert: ActiveAlert) -> Alert {
        switch activeAlert {
        case .deleteFiles(let request):
            let itemSummary = request.entries.count == 1
                ? "\"\(request.entries[0].name)\""
                : "\(request.entries.count) items"
            return Alert(
                title: Text("Delete \(itemSummary)?"),
                message: Text(
                    request.side == .remote
                        ? "Selected remote files and folders will be permanently deleted (including non-empty directories)."
                        : "Selected local files and folders will be permanently removed."
                ),
                primaryButton: .destructive(Text("Delete")) {
                    Task { await store.confirmDelete(request) }
                },
                secondaryButton: .cancel()
            )

        case .deleteHost(let host):
            let associatedCount = store.bookmarksAssociated(with: host).count
            let bookmarkNote = associatedCount > 0
                ? " This will also remove \(associatedCount) associated bookmark\(associatedCount == 1 ? "" : "s") from SFTP UI."
                : ""
            return Alert(
                title: Text("Remove \"\(host.name)\" from SFTP UI?"),
                message: Text("This removes the saved host and its stored Keychain credentials from SFTP UI only.\(bookmarkNote) Your ~/.ssh/config file will NOT be modified."),
                primaryButton: .destructive(Text("Remove Host")) {
                    store.deleteHost(host)
                },
                secondaryButton: .cancel()
            )

        case .missingCommand(let alert):
            let cmd = alert.command
            let detailSuffix = alert.detail.map { "\n\nDetail: \($0)" } ?? ""
            if let fallback = alert.fallbackCompress, let suggestion = alert.suggestion, suggestion == "tar.gz" {
                return Alert(
                    title: Text("Remote Command \"\(cmd)\" Not Installed"),
                    message: Text("The remote server does not have `\(cmd)` installed. You can install `\(cmd)` on the server or compress using `.tar.gz` instead.\(detailSuffix)"),
                    primaryButton: .default(Text("Use .tar.gz Instead")) {
                        let baseName = fallback.defaultOutputName
                        let tarName = baseName.hasSuffix(".tar.gz") ? baseName : "\(baseName).tar.gz"
                        Task {
                            await store.compressArchive(request: fallback, outputName: tarName, format: .tarGz)
                        }
                    },
                    secondaryButton: .cancel(Text("Dismiss"))
                )
            } else {
                return Alert(
                    title: Text("Remote Command \"\(cmd)\" Not Installed"),
                    message: Text("The remote server is missing required command `\(cmd)`. Install `\(cmd)` on the server to complete this archive action.\(detailSuffix)"),
                    dismissButton: .default(Text("OK"))
                )
            }

        case .remoteDoubleClickAsk(let req):
            let lang = store.appLanguage
            return Alert(
                title: Text(L10n.t("打开或下载 “\(req.entry.name)”？", "Open or Download \"\(req.entry.name)\"?", lang: lang)),
                message: Text(L10n.t("请选择双击该远程文件时要执行的操作。", "Choose what to do when double-clicking this remote file.", lang: lang)),
                primaryButton: .default(Text(L10n.t("使用本机应用打开", "Open with Local App", lang: lang))) {
                    if let tab = store.tabs.first(where: { $0.id == req.tabId }) {
                        Task { await store.openRemoteWithDefaultApp(req.entry, in: tab) }
                    }
                },
                secondaryButton: .default(Text(L10n.t("下载到当前本地栏", "Download to Local", lang: lang))) {
                    if let tab = store.tabs.first(where: { $0.id == req.tabId }) {
                        Task { await store.enqueueDownload(remoteEntries: [req.entry], toLocalDirectory: tab.localPath, in: tab) }
                    }
                }
            )
        }
    }

    /// Installs local keyboard & modifier monitors for Delete, `Cmd+1..9` tab switching, customizable shortcuts, and `Cmd` tab badges.
    private func installKeyboardMonitor() {
        if flagsMonitor == nil {
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [store] event in
                let commandHeld = event.modifierFlags.contains(.command)
                if store.isCommandKeyHeld != commandHeld {
                    store.isCommandKeyHeld = commandHeld
                }
                return event
            }
        }

        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [store] event in
            // Never hijack keystrokes while any modal sheet/alert is open or while a text field is being edited.
            guard store.activeSheet == nil,
                  store.activeAlert == nil,
                  store.transferStore.currentConflict == nil,
                  store.currentHostKeyPrompt == nil else {
                return event
            }
            if let responder = NSApp.keyWindow?.firstResponder,
               responder is NSTextView || responder is NSTextField {
                return event
            }

            if store.handleKeyDownShortcut(event) {
                return nil
            }

            let isDeleteKey = event.keyCode == 51 || event.keyCode == 117
            if isDeleteKey {
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if flags.isEmpty || flags == .command {
                    store.requestDeleteSelectedInActivePane()
                    return nil
                }
            }
            return event
        }
    }

    /// Removes local keyboard and modifier monitors when the root view disappears.
    private func removeKeyboardMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
            flagsMonitor = nil
        }
        store.isCommandKeyHeld = false
    }
}
