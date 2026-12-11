import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Reusable local or remote file browser pane with breadcrumbs, filtering, sorting, context menus, and drag-and-drop.
public struct FilePaneView: View {
    @Bindable public var store: AppStore
    @Bindable public var tab: WorkspaceTabState
    public let side: PaneSide

    @State private var isDropTargeted: Bool = false
    @State private var hoveredDropFolderPath: String?

    @AppStorage private var customNameWidth: Double
    @AppStorage private var customSizeWidth: Double
    @AppStorage private var customModTimeWidth: Double
    @AppStorage private var customPermWidth: Double

    /// Creates a `FilePaneView` bound to either the local or remote side of `tab`.
    public init(store: AppStore, tab: WorkspaceTabState, side: PaneSide) {
        self.store = store
        self.tab = tab
        self.side = side
        let keyPrefix = side == .local ? "sftpui.col.local" : "sftpui.col.remote"
        _customNameWidth = AppStorage(wrappedValue: 0, "\(keyPrefix).name")
        _customSizeWidth = AppStorage(wrappedValue: 0, "\(keyPrefix).size")
        _customModTimeWidth = AppStorage(wrappedValue: 0, "\(keyPrefix).modTime")
        _customPermWidth = AppStorage(wrappedValue: 0, "\(keyPrefix).perm")
    }

    /// Renders the complete file pane including header, breadcrumbs, sortable columns, and file list.
    public var body: some View {
        let isActiveSide = tab.activePaneSide == side
        return VStack(spacing: 0) {
            paneHeader(isActiveSide: isActiveSide)
                .zIndex(20)
            Divider()

            if let errorMessage = activeError {
                InlineErrorBanner(
                    message: errorMessage,
                    actionTitle: side == .remote && tab.lastConnectParams != nil && !tab.isConnected ? "Reconnect" : nil,
                    onAction: side == .remote && tab.lastConnectParams != nil && !tab.isConnected ? {
                        Task { await store.reconnectTab(tab) }
                    } : nil,
                    onDismiss: {
                        clearActiveError()
                    }
                )
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }

            if side == .remote && !tab.isConnected && !tab.isConnecting {
                remoteEmptyState
            } else {
                PathBreadcrumbBar(
                    path: currentPath,
                    editTrigger: store.pathEditTargetSide == side ? store.pathEditTriggerCount : 0,
                    fontSize: store.uiFontSize
                ) { destination in
                    tab.activePaneSide = side
                    navigate(to: destination)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .zIndex(15)

                GeometryReader { geo in
                    let layout = resolveColumnLayout(for: geo.size.width)
                    ScrollView(.horizontal, showsIndicators: layout.needsHorizontalScroll) {
                        VStack(spacing: 0) {
                            columnHeaders(layout: layout)
                            Divider()
                            fileListContent(layout: layout)
                        }
                        .frame(width: layout.totalContentWidth, height: geo.size.height, alignment: .topLeading)
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color.clear,
                    lineWidth: isDropTargeted ? 2.5 : 0
                )
                .padding(2)
        )
        .onDrop(
            of: [UTType.utf8PlainText, UTType.plainText, UTType.fileURL],
            isTargeted: $isDropTargeted
        ) { providers in
            handleDrop(providers: providers, targetDirectory: currentPath)
        }
    }

    // MARK: - Header

    /// Top bar showing pane identity, quick filter search, and pane-level actions.
    private func paneHeader(isActiveSide: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: side == .local ? "laptopcomputer" : "externaldrive.connected.to.line.below")
                .foregroundStyle(side == .local ? Color.blue : Color.accentColor)
                .font(.system(size: 15, weight: .medium))

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(side == .local
                         ? L10n.t("本地 Mac", "Local Mac", lang: store.appLanguage)
                         : (tab.hostDisplayName ?? L10n.t("远程主机", "Remote Host", lang: store.appLanguage)))
                        .font(store.uiFont(sizeDelta: 0.5, weight: .semibold))
                        .lineLimit(1)
                    if isActiveSide {
                        Circle()
                            .fill(Color.accentColor.opacity(0.85))
                            .frame(width: 6, height: 6)
                    }
                }
                if side == .remote, let endpoint = tab.resolvedEndpoint, tab.isConnected {
                    Text(endpoint)
                        .font(store.uiFont(sizeDelta: -2).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if side == .remote && tab.isConnecting {
                ProgressView()
                    .controlSize(.small)
            }

            Spacer(minLength: 4)

            // Quick Filter Field
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField("Filter…", text: filterBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .frame(minWidth: 68, idealWidth: 92, maxWidth: 112)
                if !filterBinding.wrappedValue.isEmpty {
                    Button {
                        filterBinding.wrappedValue = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))

            // Up Level
            Button {
                tab.activePaneSide = side
                navigateUp()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(side == .remote && !tab.isConnected)
            .quickTooltip("Parent Directory", edge: .bottom)

            // New Folder
            Button {
                tab.activePaneSide = side
                presentNewFolderPrompt()
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 13))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(side == .remote && !tab.isConnected)
            .quickTooltip("New Folder (⌘⇧N)", edge: .bottom, alignTrailing: true)

            // Bookmark Current Path
            Button {
                bookmarkCurrentPath()
            } label: {
                Image(systemName: "star")
                    .font(.system(size: 13))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(side == .remote && !tab.isConnected)
            .quickTooltip("Bookmark Current Directory", edge: .bottom, alignTrailing: true)

            if side == .remote && tab.isConnected {
                Button {
                    Task { await store.disconnectTab(tab) }
                } label: {
                    Image(systemName: "eject.fill")
                        .font(.system(size: 12.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .quickTooltip("Disconnect", edge: .bottom, alignTrailing: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar.opacity(0.65))
        .onTapGesture {
            tab.activePaneSide = side
        }
    }

    // MARK: - Column Headers & Resizing

    /// Computes effective column widths for the current pane width while preserving user-dragged overrides.
    private func resolveColumnLayout(for paneWidth: CGFloat) -> FilePaneColumnLayout {
        FilePaneColumnLayout.resolve(
            availablePaneWidth: paneWidth,
            showsPermissions: side == .remote,
            customNameWidth: CGFloat(customNameWidth),
            customSizeWidth: CGFloat(customSizeWidth),
            customModTimeWidth: CGFloat(customModTimeWidth),
            customPermWidth: CGFloat(customPermWidth)
        )
    }

    /// Resets all customized column widths on this pane side back to smart adaptive defaults.
    private func resetAllColumnWidths() {
        customNameWidth = 0
        customSizeWidth = 0
        customModTimeWidth = 0
        customPermWidth = 0
    }

    /// Sortable, manually resizable column header bar aligned pixel-for-pixel with file row columns.
    private func columnHeaders(layout: FilePaneColumnLayout) -> some View {
        let lang = store.appLanguage
        return HStack(spacing: 0) {
            sortableHeaderButton(L10n.t("名称", "Name", lang: lang), column: .name)
                .frame(width: layout.nameWidth, alignment: .leading)
                .clipped()

            ColumnResizeHandle(
                currentWidth: layout.nameWidth,
                range: FilePaneColumnLayout.nameRange,
                onWidthChange: { customNameWidth = Double($0) },
                onReset: { customNameWidth = 0 }
            )

            sortableHeaderButton(L10n.t("大小", "Size", lang: lang), column: .size)
                .frame(width: layout.sizeWidth, alignment: .trailing)
                .clipped()

            ColumnResizeHandle(
                currentWidth: layout.sizeWidth,
                range: FilePaneColumnLayout.sizeRange,
                onWidthChange: { customSizeWidth = Double($0) },
                onReset: { customSizeWidth = 0 }
            )

            sortableHeaderButton(L10n.t("修改时间", "Modified", lang: lang), column: .modTime)
                .frame(width: layout.modTimeWidth, alignment: .trailing)
                .clipped()

            ColumnResizeHandle(
                currentWidth: layout.modTimeWidth,
                range: FilePaneColumnLayout.modTimeRange,
                onWidthChange: { customModTimeWidth = Double($0) },
                onReset: { customModTimeWidth = 0 }
            )

            if layout.showsPermissions {
                sortableHeaderButton(L10n.t("权限", "Perms", lang: lang), column: .permissions)
                    .frame(width: layout.permWidth, alignment: .trailing)
                    .clipped()

                ColumnResizeHandle(
                    currentWidth: layout.permWidth,
                    range: FilePaneColumnLayout.permRange,
                    onWidthChange: { customPermWidth = Double($0) },
                    onReset: { customPermWidth = 0 }
                )
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, FilePaneColumnLayout.horizontalPadding)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.35))
        .contextMenu {
            Button(L10n.t("重置默认列宽", "Reset Column Widths", lang: lang)) {
                resetAllColumnWidths()
            }
        }
    }

    /// Clickable column sort toggle button.
    private func sortableHeaderButton(_ title: String, column: FileSortColumn) -> some View {
        let activeColumn = side == .local ? tab.localSortColumn : tab.remoteSortColumn
        let ascending = side == .local ? tab.localSortAscending : tab.remoteSortAscending
        return Button {
            tab.activePaneSide = side
            tab.toggleSort(column: column, side: side)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(activeColumn == column ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if activeColumn == column {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - File List

    /// Scrollable list of file rows with empty-space context menu and selection support.
    private func fileListContent(layout: FilePaneColumnLayout) -> some View {
        let entries = displayedEntries
        return ZStack {
            if isLoading && entries.isEmpty {
                ProgressView("Loading directory…")
                    .controlSize(.regular)
                    .font(.system(size: 13.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(filterBinding.wrappedValue.isEmpty ? "Empty Directory" : "No Matching Items")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { entry in
                            fileRowContainer(entry, layout: layout)
                            Divider().opacity(0.35)
                        }
                    }
                    .padding(.bottom, 28)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            tab.activePaneSide = side
        }
        .contextMenu {
            backgroundContextMenuItems
        }
    }

    /// Attaches folder-only `.onDrop` so non-folder rows never swallow drops intended for the current directory.
    @ViewBuilder
    private func fileRowContainer(_ entry: FileEntry, layout: FilePaneColumnLayout) -> some View {
        if entry.isDir {
            fileRowBody(entry, layout: layout)
                .onDrop(
                    of: [UTType.utf8PlainText, UTType.plainText, UTType.fileURL],
                    isTargeted: Binding(
                        get: { hoveredDropFolderPath == entry.path },
                        set: { targeted in
                            hoveredDropFolderPath = targeted ? entry.path : (hoveredDropFolderPath == entry.path ? nil : hoveredDropFolderPath)
                        }
                    )
                ) { providers in
                    handleDrop(providers: providers, targetDirectory: entry.path)
                }
        } else {
            fileRowBody(entry, layout: layout)
        }
    }

    /// Renders a single file/folder row with Finder-style hidden translucency, multi-select, drag, and context menu.
    private func fileRowBody(_ entry: FileEntry, layout: FilePaneColumnLayout) -> some View {
        let selected = currentSelection.contains(entry.path)
        let isHoveredFolder = entry.isDir && hoveredDropFolderPath == entry.path
        let contentOpacity: Double = entry.isHidden ? (selected ? 0.68 : 0.50) : 1.0
        let gutter = FilePaneColumnLayout.handleWidth

        return HStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: DesignSystem.iconName(for: entry))
                    .font(.system(size: 15))
                    .foregroundStyle(DesignSystem.iconColor(for: entry))
                    .frame(width: 20)

                HStack(spacing: 5) {
                    Text(entry.name)
                        .font(store.uiFont(sizeDelta: 0))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if entry.isSymlink {
                        Image(systemName: "arrow.uturn.right")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: layout.nameWidth, alignment: .leading)
            .clipped()

            Color.clear.frame(width: gutter, height: 1)

            Text(entry.isDir ? "--" : ByteFormatting.formatBytes(entry.size))
                .font(store.uiFont(sizeDelta: -1).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: layout.sizeWidth, alignment: .trailing)
                .clipped()

            Color.clear.frame(width: gutter, height: 1)

            Text(ByteFormatting.formatTimestamp(entry.modTime))
                .font(store.uiFont(sizeDelta: -1).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: layout.modTimeWidth, alignment: .trailing)
                .clipped()

            Color.clear.frame(width: gutter, height: 1)

            if layout.showsPermissions {
                Text(entry.modeString)
                    .font(store.monoFont(sizeDelta: -1.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: layout.permWidth, alignment: .trailing)
                    .clipped()

                Color.clear.frame(width: gutter, height: 1)
            }

            Spacer(minLength: 0)
        }
        .opacity(contentOpacity)
        .padding(.horizontal, FilePaneColumnLayout.horizontalPadding)
        .padding(.vertical, 7)
        .background(
            rowBackground(selected: selected, isHoveredFolder: isHoveredFolder)
        )
        .contentShape(Rectangle())
        .overlay {
            FileRowInteractionOverlay(
                tabId: tab.id,
                side: side,
                connectionId: side == .remote ? tab.connectionId : nil,
                entry: entry,
                dragEntriesProvider: {
                    dragEntries(for: entry)
                },
                onSelect: { toggle, extendRange in
                    tab.selectEntry(entry, side: side, toggle: toggle, extendRange: extendRange)
                },
                onDoubleClick: {
                    handleDoubleClick(entry)
                },
                remoteFinderDownloadHandler: makeRemoteFinderDownloadHandler()
            )
        }
        .contextMenu {
            rowContextMenuItems(for: entry)
        }
    }

    /// Builds a `@Sendable` download handler bridging Finder file-promise writes to `AppStore`.
    private func makeRemoteFinderDownloadHandler() -> (@Sendable (FileEntry, URL, String) async throws -> Void)? {
        guard side == .remote else { return nil }
        let appStore = store
        return { @Sendable targetEntry, destinationURL, activeConnId in
            try await appStore.downloadPromiseToFinder(
                entry: targetEntry,
                destinationURL: destinationURL,
                connectionId: activeConnId
            )
        }
    }

    /// Computes row highlight color for selection or active folder drop targeting.
    private func rowBackground(selected: Bool, isHoveredFolder: Bool) -> Color {
        if isHoveredFolder {
            return Color.accentColor.opacity(0.32)
        }
        if selected {
            return Color.accentColor.opacity(0.22)
        }
        return Color.clear
    }

    // MARK: - Disconnected Remote Empty State

    /// Polished disconnected state on the remote pane displaying user-saved hosts and quick alias guidance.
    private var remoteEmptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "network.slash")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text("Not Connected to a Remote Host")
                    .font(.title3.weight(.semibold))
                Text("Select a saved host from the sidebar, add a new host, or type an ~/.ssh/config alias (e.g. lab-5880) in the top bar.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }

            if !store.savedHosts.isEmpty {
                VStack(alignment: .center, spacing: 8) {
                    Text("Saved Hosts")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    HStack(spacing: 8) {
                        ForEach(store.savedHosts.prefix(4)) { host in
                            Button {
                                Task { await store.connectSavedHost(host, inTab: tab) }
                            } label: {
                                Label(host.name, systemImage: host.sshConfigAlias.isEmpty ? "server.rack" : "terminal")
                                    .font(.system(size: 13))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        }
                    }
                }
                .padding(.top, 4)
            } else {
                Button {
                    store.activeSheet = .hostEditor(nil)
                } label: {
                    Label("Add Host…", systemImage: "plus.circle.fill")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: - Context Menus

    /// Context menu displayed when right-clicking a file or folder row.
    @ViewBuilder
    private func rowContextMenuItems(for entry: FileEntry) -> some View {
        let targets = effectiveContextTargets(for: entry)

        if side == .local && tab.isConnected {
            Button(L10n.t("上传到远程", "Upload to Remote", lang: store.appLanguage)) {
                let urls = targets.map { URL(fileURLWithPath: $0.path) }
                Task { await store.enqueueUpload(localURLs: urls, toRemoteDirectory: tab.remotePath, in: tab) }
            }
            Divider()
        } else if side == .remote && tab.isConnected {
            Button(L10n.t("下载到当前本地栏", "Download to Local", lang: store.appLanguage)) {
                Task { await store.enqueueDownload(remoteEntries: targets, toLocalDirectory: tab.localPath, in: tab) }
            }
            Button(L10n.t("下载到默认目录", "Download to Default Folder", lang: store.appLanguage)) {
                Task { await store.downloadToDefaultDirectory(targets, in: tab) }
            }
            if !entry.isDir {
                Button(L10n.t("使用本机应用打开", "Open with Default App", lang: store.appLanguage)) {
                    Task { await store.openRemoteWithDefaultApp(entry, in: tab) }
                }
            }
            Divider()
        }

        if side == .local {
            Button("Reveal in Finder") {
                store.revealInFinder(entry.path)
            }
            if !entry.isDir {
                Button("Open with Default App") {
                    store.openLocalWithDefaultApp(entry)
                }
            }
            Divider()
        }

        Button("New File…") {
            presentNewFilePrompt()
        }
        Button("New Folder…") {
            presentNewFolderPrompt()
        }

        if targets.count == 1 {
            Button("Rename…") {
                store.activeSheet = .inputPrompt(
                    InputPromptRequest(
                        kind: .rename(tabId: tab.id, side: side, entry: entry),
                        title: "Rename Item",
                        message: "Enter a new name for \"\(entry.name)\".",
                        placeholder: entry.name,
                        initialValue: entry.name,
                        confirmLabel: "Rename"
                    )
                )
            }
        }

        Button("Copy Path") {
            store.copyPathToPasteboard(entry.path)
        }

        if entry.isDir {
            Button("Bookmark This Folder") {
                bookmarkFolder(entry)
            }
        }

        Divider()

        Button("Compress Selected…") {
            let names = targets.map(\.name)
            let stem = targets.count == 1 ? entry.name : "archive"
            store.activeSheet = .compress(
                CompressRequest(
                    tabId: tab.id,
                    side: side,
                    workingDir: currentPath,
                    targets: names,
                    defaultOutputName: stem
                )
            )
        }

        if targets.count == 1 && !entry.isDir && DesignSystem.isSupportedArchive(entry.name) {
            Button("Extract Here") {
                Task { await store.extractArchive(entry, in: tab, side: side) }
            }
        }

        if side == .remote && targets.count == 1 {
            Divider()
            Button("Change Permissions (chmod)…") {
                store.activeSheet = .chmod(ChmodRequest(tabId: tab.id, entry: entry))
            }
        }

        Divider()

        Button("Delete…", role: .destructive) {
            store.activeAlert = .deleteFiles(DeleteConfirmationRequest(tabId: tab.id, side: side, entries: targets))
        }
    }

    /// Context menu displayed when right-clicking empty space inside the pane.
    @ViewBuilder
    private var backgroundContextMenuItems: some View {
        Button("New File…") {
            presentNewFilePrompt()
        }
        .disabled(side == .remote && !tab.isConnected)

        Button("New Folder…") {
            presentNewFolderPrompt()
        }
        .disabled(side == .remote && !tab.isConnected)

        Divider()

        Button("Refresh") {
            refreshPane()
        }
        Button("Copy Current Path") {
            store.copyPathToPasteboard(currentPath)
        }
        Button("Bookmark Current Path") {
            bookmarkCurrentPath()
        }
        .disabled(side == .remote && !tab.isConnected)

        if side == .local {
            Divider()
            Button("Reveal in Finder") {
                store.revealInFinder(currentPath)
            }
        }
    }

    // MARK: - Selection, Navigation & Actions

    /// Current path for this pane side.
    private var currentPath: String {
        side == .local ? tab.localPath : tab.remotePath
    }

    /// Filtered and sorted entries for this pane side.
    private var displayedEntries: [FileEntry] {
        side == .local ? tab.displayedLocalEntries : tab.displayedRemoteEntries
    }

    /// Active selection set for this pane side.
    private var currentSelection: Set<String> {
        side == .local ? tab.localSelection : tab.remoteSelection
    }

    /// Active loading indicator flag for this pane side.
    private var isLoading: Bool {
        side == .local ? tab.isLoadingLocal : tab.isLoadingRemote
    }

    /// Active error banner text for this pane side.
    private var activeError: String? {
        side == .local ? tab.localError : tab.remoteError
    }

    /// Two-way binding for the pane's quick-filter search box.
    private var filterBinding: Binding<String> {
        Binding(
            get: { side == .local ? tab.localFilterText : tab.remoteFilterText },
            set: { newValue in
                if side == .local {
                    tab.localFilterText = newValue
                } else {
                    tab.remoteFilterText = newValue
                }
            }
        )
    }

    /// Clears the inline error banner for this pane side.
    private func clearActiveError() {
        if side == .local {
            tab.localError = nil
        } else {
            tab.remoteError = nil
        }
    }

    /// Navigates this pane to a specific directory path.
    private func navigate(to path: String) {
        if side == .local {
            tab.navigateLocal(to: path, showHidden: store.showHiddenFiles)
        } else {
            Task { await tab.navigateRemote(to: path, using: store.coreClient, showHidden: store.showHiddenFiles) }
        }
    }

    /// Navigates this pane up one directory level.
    private func navigateUp() {
        if side == .local {
            tab.navigateLocalUp(showHidden: store.showHiddenFiles)
        } else {
            Task { await tab.navigateRemoteUp(using: store.coreClient, showHidden: store.showHiddenFiles) }
        }
    }

    /// Refreshes this pane's directory listing.
    private func refreshPane() {
        if side == .local {
            tab.refreshLocal(showHidden: store.showHiddenFiles)
        } else {
            Task { await tab.refreshRemote(using: store.coreClient, showHidden: store.showHiddenFiles) }
        }
    }

    /// Handles double-click: enters directories, opens local files, or honors `remoteDoubleClickAction` for remote files.
    private func handleDoubleClick(_ entry: FileEntry) {
        if entry.isDir {
            navigate(to: entry.path)
        } else if side == .local {
            store.openLocalWithDefaultApp(entry)
        } else {
            Task { await store.handleRemoteFileDoubleClick(entry, in: tab) }
        }
    }

    /// Returns selected entries if `entry` is already selected, otherwise just `[entry]`.
    private func effectiveContextTargets(for entry: FileEntry) -> [FileEntry] {
        let entries = displayedEntries
        if currentSelection.contains(entry.path) {
            let selected = entries.filter { currentSelection.contains($0.path) }
            if !selected.isEmpty { return selected }
        }
        return [entry]
    }

    /// Resolves entries included in an outgoing drag gesture.
    private func dragEntries(for entry: FileEntry) -> [FileEntry] {
        effectiveContextTargets(for: entry)
    }

    /// Processes incoming drops from the opposite pane or from macOS Finder.
    private func handleDrop(providers: [NSItemProvider], targetDirectory: String) -> Bool {
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            let extracted = await DropPayloadExtractor.extract(providers: providers)
            if let payload = extracted.panePayload {
                if payload.sourceSide == .local && side == .remote {
                    let urls = payload.entries.map { URL(fileURLWithPath: $0.path) }
                    store.transferStore.isDrawerExpanded = true
                    await store.enqueueUpload(localURLs: urls, toRemoteDirectory: targetDirectory, in: tab)
                } else if payload.sourceSide == .remote && side == .local {
                    store.transferStore.isDrawerExpanded = true
                    await store.enqueueDownload(remoteEntries: payload.entries, toLocalDirectory: targetDirectory, in: tab)
                }
            } else if !extracted.finderURLs.isEmpty && side == .remote {
                store.transferStore.isDrawerExpanded = true
                await store.enqueueUpload(localURLs: extracted.finderURLs, toRemoteDirectory: targetDirectory, in: tab)
            }
        }
        return true
    }

    /// Opens the New File sheet for this pane.
    private func presentNewFilePrompt() {
        store.activeSheet = .inputPrompt(
            InputPromptRequest(
                kind: .newFile(tabId: tab.id, side: side),
                title: "New File",
                message: "Create an empty file in \(currentPath)",
                placeholder: "filename.txt",
                confirmLabel: "Create"
            )
        )
    }

    /// Opens the New Folder sheet for this pane.
    private func presentNewFolderPrompt() {
        store.activeSheet = .inputPrompt(
            InputPromptRequest(
                kind: .newFolder(tabId: tab.id, side: side),
                title: "New Folder",
                message: "Create a new folder in \(currentPath)",
                placeholder: "folder-name",
                confirmLabel: "Create"
            )
        )
    }

    /// Opens the Bookmark editor pre-populated with the pane's current directory.
    private func bookmarkCurrentPath() {
        let leaf = URL(fileURLWithPath: currentPath).lastPathComponent
        let bookmark = Bookmark(
            name: leaf.isEmpty ? currentPath : leaf,
            kind: side == .local ? .local : .remote,
            localPath: side == .local ? currentPath : nil,
            hostKey: side == .remote ? tab.hostKey : nil,
            hostDisplayName: side == .remote ? tab.hostDisplayName : nil,
            remotePath: side == .remote ? currentPath : nil
        )
        store.activeSheet = .bookmarkEditor(bookmark)
    }

    /// Opens the Bookmark editor pre-populated with a specific folder entry.
    private func bookmarkFolder(_ entry: FileEntry) {
        let bookmark = Bookmark(
            name: entry.name,
            kind: side == .local ? .local : .remote,
            localPath: side == .local ? entry.path : nil,
            hostKey: side == .remote ? tab.hostKey : nil,
            hostDisplayName: side == .remote ? tab.hostDisplayName : nil,
            remotePath: side == .remote ? entry.path : nil
        )
        store.activeSheet = .bookmarkEditor(bookmark)
    }
}
