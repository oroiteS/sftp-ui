import SwiftUI

/// Collapsible native macOS sidebar displaying Recent Hosts, user-configured Hosts, and multi-level collapsible Bookmarks.
/// Note: `~/.ssh/config` is read in the background solely for alias resolution and never auto-populated here.
public struct SidebarView: View {
    private static let collapsedDefaultsKey = "sftpui.sidebar.collapsedSectionIDs"

    @Bindable public var store: AppStore

    @State private var hoveredHostId: UUID?
    @State private var hoveredBookmarkId: UUID?
    @State private var selectedSidebarHostKey: String?
    @State private var collapsedSectionIDs: Set<String>

    /// Creates a `SidebarView`, restoring any previously collapsed sidebar groups from `UserDefaults`.
    public init(store: AppStore) {
        self.store = store
        let saved = UserDefaults.standard.stringArray(forKey: Self.collapsedDefaultsKey) ?? []
        _collapsedSectionIDs = State(initialValue: Set(saved))
    }

    /// Renders the custom collapsible macOS sidebar inside a section-free `.sidebar` `List` so hit-testing aligns
    /// pixel-for-pixel below the window titlebar while preventing system `Section` disclosure arrows from colliding with `+`.
    public var body: some View {
        let collapsed = collapsedSectionIDs
        let lang = store.appLanguage
        let localBookmarks = sortedBookmarks(kind: .local)
        let remoteBookmarks = sortedBookmarks(kind: .remote)
        let pairBookmarks = sortedBookmarks(kind: .workspacePair)
        let totalBookmarks = localBookmarks.count + remoteBookmarks.count + pairBookmarks.count

        let isRecentExpanded = !collapsed.contains("section:recent")
        let isHostsExpanded = !collapsed.contains("section:hosts")
        let isBookmarksExpanded = !collapsed.contains("section:bookmarks")
        let isPairsExpanded = !collapsed.contains("bookmarks:pairs")
        let isLocalExpanded = !collapsed.contains("bookmarks:local")
        let isRemoteExpanded = !collapsed.contains("bookmarks:remote")

        return List {
            if store.showRecentHosts && !store.recentHosts.isEmpty {
                SidebarTopSectionHeader(
                    title: L10n.t("最近连接", "Recent", lang: lang),
                    count: store.recentHosts.count,
                    isExpanded: isRecentExpanded,
                    onToggle: { toggleSection("section:recent") }
                )
                .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
                .listRowSeparator(.hidden)

                if isRecentExpanded {
                    ForEach(store.recentHosts) { entry in
                        recentHostRow(entry)
                            .padding(.leading, 8)
                            .listRowInsets(EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2))
                            .listRowSeparator(.hidden)
                    }
                }

                sidebarDivider
                    .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
                    .listRowSeparator(.hidden)
            }

            SidebarTopSectionHeader(
                title: L10n.t("主机", "Hosts", lang: lang),
                count: store.savedHosts.count,
                isExpanded: isHostsExpanded,
                actionIcon: "plus",
                actionTooltip: L10n.t("添加主机 (⌘⇧H)", "Add Host (⌘⇧H)", lang: lang),
                onToggle: { toggleSection("section:hosts") },
                onAction: { store.activeSheet = .hostEditor(nil) }
            )
            .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
            .listRowSeparator(.hidden)

            if isHostsExpanded {
                if store.savedHosts.isEmpty {
                    emptyHostsPrompt(lang: lang)
                        .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 6))
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(store.savedHosts) { host in
                        hostRow(host)
                            .padding(.leading, 8)
                            .listRowInsets(EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2))
                            .listRowSeparator(.hidden)
                    }
                }
            }

            sidebarDivider
                .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
                .listRowSeparator(.hidden)

            SidebarTopSectionHeader(
                title: L10n.t("收藏夹", "Bookmarks", lang: lang),
                count: totalBookmarks,
                isExpanded: isBookmarksExpanded,
                actionIcon: "plus",
                actionTooltip: L10n.t("添加收藏 (⌘D)", "Add Bookmark (⌘D)", lang: lang),
                onToggle: { toggleSection("section:bookmarks") },
                onAction: { store.activeSheet = .bookmarkEditor(nil) }
            )
            .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
            .listRowSeparator(.hidden)

            if isBookmarksExpanded {
                if totalBookmarks == 0 {
                    Button {
                        store.activeSheet = .bookmarkEditor(nil)
                    } label: {
                        Label(L10n.t("添加收藏…", "Add Bookmark…", lang: lang), systemImage: "star")
                            .font(store.uiFont(sizeDelta: -1))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 14)
                    .padding(.vertical, 4)
                    .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
                    .listRowSeparator(.hidden)
                } else {
                    if !pairBookmarks.isEmpty {
                        SidebarSubgroupHeader(
                            title: L10n.t("工作区配对", "Workspace Pairs", lang: lang),
                            count: pairBookmarks.count,
                            isExpanded: isPairsExpanded,
                            leadingIndent: 10
                        ) {
                            toggleSection("bookmarks:pairs")
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 1, trailing: 2))
                        .listRowSeparator(.hidden)

                        if isPairsExpanded {
                            ForEach(pairBookmarks) { bookmark in
                                bookmarkRow(bookmark, icon: "rectangle.split.2x1.fill", tint: .indigo)
                                    .padding(.leading, 18)
                                    .listRowInsets(EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2))
                                    .listRowSeparator(.hidden)
                            }
                        }
                    }

                    if !localBookmarks.isEmpty {
                        SidebarSubgroupHeader(
                            title: L10n.t("本地路径", "Local Paths", lang: lang),
                            count: localBookmarks.count,
                            isExpanded: isLocalExpanded,
                            leadingIndent: 10
                        ) {
                            toggleSection("bookmarks:local")
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 1, trailing: 2))
                        .listRowSeparator(.hidden)

                        if isLocalExpanded {
                            ForEach(localBookmarks) { bookmark in
                                bookmarkRow(bookmark, icon: "folder.fill", tint: .blue)
                                    .padding(.leading, 18)
                                    .listRowInsets(EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2))
                                    .listRowSeparator(.hidden)
                            }
                        }
                    }

                    if !remoteBookmarks.isEmpty {
                        SidebarSubgroupHeader(
                            title: L10n.t("远程路径", "Remote Paths", lang: lang),
                            count: remoteBookmarks.count,
                            isExpanded: isRemoteExpanded,
                            leadingIndent: 10
                        ) {
                            toggleSection("bookmarks:remote")
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 1, trailing: 2))
                        .listRowSeparator(.hidden)

                        if isRemoteExpanded {
                            ForEach(groupedRemoteHostNames(remoteBookmarks), id: \.self) { hostLabel in
                                let groupItems = remoteBookmarks.filter {
                                    ($0.hostDisplayName ?? $0.hostKey ?? "Remote") == hostLabel
                                }
                                let isHostExpanded = !collapsed.contains("remote-host:\(hostLabel)")

                                SidebarSubgroupHeader(
                                    title: hostLabel,
                                    count: groupItems.count,
                                    isExpanded: isHostExpanded,
                                    leadingIndent: 22,
                                    isHostLevel: true
                                ) {
                                    toggleSection("remote-host:\(hostLabel)")
                                }
                                .listRowInsets(EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2))
                                .listRowSeparator(.hidden)

                                if isHostExpanded {
                                    ForEach(groupItems) { bookmark in
                                        bookmarkRow(bookmark, icon: "network", tint: .orange)
                                            .padding(.leading, 32)
                                            .listRowInsets(EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2))
                                            .listRowSeparator(.hidden)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("SFTP UI")
        .frame(minWidth: 240, idealWidth: 270, maxWidth: 340)
    }

    /// Empty-state guidance shown when the user has not saved any hosts yet.
    private func emptyHostsPrompt(lang: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                store.activeSheet = .hostEditor(nil)
            } label: {
                Label(L10n.t("添加主机…", "Add Host…", lang: lang), systemImage: "plus.circle.fill")
                    .font(store.uiFont(sizeDelta: -0.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)

            Text(L10n.t("在此添加常用主机，或在顶栏直接输入 ~/.ssh/config 别名连接。", "Add your own hosts here, or type an ~/.ssh/config alias (e.g. lab-5880) in the top bar to connect directly.", lang: lang))
                .font(store.uiFont(sizeDelta: -2))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    /// Toggles the collapsed state of `sectionID` and persists the updated set to `UserDefaults`.
    private func toggleSection(_ sectionID: String) {
        withAnimation(.easeInOut(duration: 0.15)) {
            if collapsedSectionIDs.contains(sectionID) {
                collapsedSectionIDs.remove(sectionID)
            } else {
                collapsedSectionIDs.insert(sectionID)
            }
        }
        UserDefaults.standard.set(Array(collapsedSectionIDs).sorted(), forKey: Self.collapsedDefaultsKey)
    }

    /// Subtle section separator matching macOS sidebar rhythm.
    private var sidebarDivider: some View {
        Divider()
            .opacity(0.35)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
    }

    // MARK: - Recent Hosts

    /// Renders a single recent-host item with optional `selectBeforeConnect` highlighting and connection status.
    private func recentHostRow(_ entry: RecentHostEntry) -> some View {
        let lang = store.appLanguage
        let isSelected = store.selectBeforeConnect && selectedSidebarHostKey == entry.hostKey
        return Button {
            handleHostTap(hostKey: entry.hostKey) {
                Task { await store.connectRecentHost(entry) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayName)
                        .font(store.uiFont(sizeDelta: -0.5, weight: .medium))
                        .lineLimit(1)
                    Text(entry.endpoint)
                        .font(store.uiFont(sizeDelta: -2.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if store.activeTab.hostKey == entry.hostKey && store.activeTab.isConnected {
                    ConnectionStatusDot(state: .connected)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onTapGesture(count: 2) {
            selectedSidebarHostKey = entry.hostKey
            Task { await store.connectRecentHost(entry) }
        }
        .contextMenu {
            Button(L10n.t("在当前标签页连接", "Connect in Current Tab", lang: lang)) {
                Task { await store.connectRecentHost(entry) }
            }
            Button(L10n.t("在新标签页连接", "Connect in New Tab", lang: lang)) {
                let newTab = store.createNewTab()
                Task { await store.connectRecentHost(entry, inTab: newTab) }
            }
        }
    }

    /// Evaluates `selectBeforeConnect` on single-click: selects first if enabled, or connects immediately.
    private func handleHostTap(hostKey: String, connect: () -> Void) {
        if store.selectBeforeConnect {
            if selectedSidebarHostKey == hostKey {
                connect()
            } else {
                selectedSidebarHostKey = hostKey
            }
        } else {
            selectedSidebarHostKey = hostKey
            connect()
        }
    }

    // MARK: - User-Managed Hosts

    /// Renders a single user-managed host row with optional `selectBeforeConnect`, hover actions, and context menu.
    private func hostRow(_ host: SavedHost) -> some View {
        let lang = store.appLanguage
        let isHovered = hoveredHostId == host.id
        let isConnected = store.activeTab.hostKey == host.hostKey && store.activeTab.isConnected
        let isSelected = store.selectBeforeConnect && selectedSidebarHostKey == host.hostKey
        return HStack(spacing: 8) {
            Button {
                handleHostTap(hostKey: host.hostKey) {
                    Task { await store.connectSavedHost(host) }
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: host.sshConfigAlias.isEmpty ? "server.rack" : "terminal.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(host.sshConfigAlias.isEmpty ? Color.teal : Color.accentColor)
                        .frame(width: 18)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(host.name)
                                .font(store.uiFont(sizeDelta: 0, weight: .medium))
                                .lineLimit(1)
                            if !host.sshConfigAlias.isEmpty && host.sshConfigAlias != host.name {
                                Text(host.sshConfigAlias)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.quaternary, in: Capsule())
                            }
                        }
                        Text(host.formattedEndpoint)
                            .font(store.uiFont(sizeDelta: -2).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onTapGesture(count: 2) {
                selectedSidebarHostKey = host.hostKey
                Task { await store.connectSavedHost(host) }
            }

            if isHovered {
                HStack(spacing: 4) {
                    Button {
                        store.activeSheet = .hostEditor(host)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .quickTooltip(L10n.t("编辑主机", "Edit Host", lang: lang), edge: .leading)

                    Button(role: .destructive) {
                        store.requestDeleteHost(host)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.red.opacity(0.85))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .quickTooltip(L10n.t("删除主机（不改动 ~/.ssh/config）", "Delete Host (never modifies ~/.ssh/config)", lang: lang), edge: .leading)
                }
            } else if isConnected {
                ConnectionStatusDot(state: .connected)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
        )
        .onHover { hovering in
            hoveredHostId = hovering ? host.id : (hoveredHostId == host.id ? nil : hoveredHostId)
        }
        .contextMenu {
            Button(L10n.t("在当前标签页连接", "Connect in Current Tab", lang: lang)) {
                Task { await store.connectSavedHost(host) }
            }
            Button(L10n.t("在新标签页连接", "Connect in New Tab", lang: lang)) {
                let newTab = store.createNewTab()
                Task { await store.connectSavedHost(host, inTab: newTab) }
            }
            Divider()
            Button(L10n.t("编辑主机…", "Edit Host…", lang: lang)) {
                store.activeSheet = .hostEditor(host)
            }
            Button(L10n.t("删除主机…", "Delete Host…", lang: lang), role: .destructive) {
                store.requestDeleteHost(host)
            }
        }
    }

    // MARK: - Bookmarks

    /// Renders an individual bookmark item with click action, hover delete, and management context menu.
    private func bookmarkRow(_ bookmark: Bookmark, icon: String, tint: Color) -> some View {
        let lang = store.appLanguage
        let isHovered = hoveredBookmarkId == bookmark.id
        return HStack(spacing: 8) {
            Button {
                Task { await store.openBookmark(bookmark) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 13.5))
                        .foregroundStyle(tint)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bookmark.name)
                            .font(store.uiFont(sizeDelta: -0.5))
                            .lineLimit(1)
                        Text(bookmarkSubtitle(bookmark))
                            .font(store.uiFont(sizeDelta: -2.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isHovered {
                Button(role: .destructive) {
                    store.deleteBookmark(bookmark)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red.opacity(0.8))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .quickTooltip(L10n.t("删除收藏", "Delete Bookmark", lang: lang), edge: .leading)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovered ? Color.primary.opacity(0.05) : Color.clear)
        )
        .onHover { hovering in
            hoveredBookmarkId = hovering ? bookmark.id : (hoveredBookmarkId == bookmark.id ? nil : hoveredBookmarkId)
        }
        .contextMenu {
            Button(
                bookmark.kind == .workspacePair
                    ? L10n.t("在新标签页打开配对", "Open Pair in New Tab", lang: lang)
                    : L10n.t("打开收藏", "Open Bookmark", lang: lang)
            ) {
                Task { await store.openBookmark(bookmark) }
            }
            Button(L10n.t("编辑 / 重命名…", "Edit / Rename…", lang: lang)) {
                store.activeSheet = .bookmarkEditor(bookmark)
            }
            Divider()
            Button(L10n.t("上移", "Move Up", lang: lang)) {
                store.moveBookmark(bookmark, offset: -1)
            }
            Button(L10n.t("下移", "Move Down", lang: lang)) {
                store.moveBookmark(bookmark, offset: 1)
            }
            Divider()
            Button(L10n.t("删除收藏", "Delete Bookmark", lang: lang), role: .destructive) {
                store.deleteBookmark(bookmark)
            }
        }
    }

    /// Returns bookmarks of a given kind sorted by `sortOrder`.
    private func sortedBookmarks(kind: BookmarkKind) -> [Bookmark] {
        store.bookmarks
            .filter { $0.kind == kind }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    /// Extracts sorted distinct host group names for remote bookmarks.
    private func groupedRemoteHostNames(_ items: [Bookmark]) -> [String] {
        Array(Set(items.map { $0.hostDisplayName ?? $0.hostKey ?? "Remote" })).sorted()
    }

    /// Builds a concise subtitle for a bookmark row.
    private func bookmarkSubtitle(_ bookmark: Bookmark) -> String {
        switch bookmark.kind {
        case .local:
            return bookmark.localPath ?? ""
        case .remote:
            return bookmark.remotePath ?? ""
        case .workspacePair:
            let localLeaf = URL(fileURLWithPath: bookmark.localPath ?? "").lastPathComponent
            let remote = bookmark.remotePath ?? "/"
            let host = bookmark.hostDisplayName ?? bookmark.hostKey ?? "Host"
            return "\(localLeaf) <-> \(host):\(remote)"
        }
    }
}

/// Top-level collapsible sidebar section header with prominent leading chevron, full-width hover highlight, and aligned trailing action button.
private struct SidebarTopSectionHeader: View {
    let title: String
    let count: Int?
    let isExpanded: Bool
    var actionIcon: String? = nil
    var actionTooltip: String? = nil
    let onToggle: () -> Void
    var onAction: (() -> Void)? = nil

    @State private var isHeaderHovered: Bool = false

    /// Renders a clickable full-width disclosure header paired with an optional right-aligned action icon.
    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Color.primary.opacity(0.80))
                        .frame(width: 14, height: 14)

                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.90))
                        .lineLimit(1)

                    if let count, count > 0 {
                        Text("\(count)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }

                    Spacer(minLength: 4)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isHeaderHovered ? Color.primary.opacity(0.07) : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHeaderHovered = hovering
            }

            if let actionIcon, let onAction {
                SidebarTrailingIconButton(
                    systemImage: actionIcon,
                    tooltip: actionTooltip,
                    action: onAction
                )
            }
        }
    }
}

/// Collapsible subgroup header for Workspace Pairs, Local Paths, Remote Paths, and remote host sub-groups.
private struct SidebarSubgroupHeader: View {
    let title: String
    let count: Int
    let isExpanded: Bool
    var leadingIndent: CGFloat = 10
    var isHostLevel: Bool = false
    let onToggle: () -> Void

    @State private var isHovered: Bool = false

    /// Renders a clickable subgroup disclosure row with clear leading chevron, count badge, and hover highlight.
    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(isHostLevel ? 0.80 : 0.65))
                    .frame(width: 14, height: 14)

                Text(title)
                    .font(.system(size: isHostLevel ? 12.5 : 12, weight: isHostLevel ? .semibold : .medium))
                    .foregroundStyle(Color.primary.opacity(isHostLevel ? 0.92 : 0.72))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("\(count)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.85))
                    .padding(.trailing, 4)
            }
            .padding(.leading, leadingIndent)
            .padding(.trailing, 5)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

/// Hover-highlighted trailing action button aligned consistently along the right edge of sidebar section headers.
private struct SidebarTrailingIconButton: View {
    let systemImage: String
    let tooltip: String?
    let action: () -> Void

    @State private var isHovered: Bool = false

    /// Renders a 22x22 icon button with a subtle hover pill background.
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isHovered ? Color.primary.opacity(0.10) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .modifier(OptionalQuickTooltipModifier(tooltip: tooltip))
    }
}

/// Conditionally attaches a `quickTooltip` when a non-empty tooltip string is provided.
private struct OptionalQuickTooltipModifier: ViewModifier {
    let tooltip: String?

    /// Applies `quickTooltip` only when `tooltip` is present.
    func body(content: Content) -> some View {
        if let tooltip, !tooltip.isEmpty {
            content.quickTooltip(tooltip, edge: .leading)
        } else {
            content
        }
    }
}
