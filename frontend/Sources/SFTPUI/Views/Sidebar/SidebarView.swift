import SwiftUI

/// Collapsible native macOS sidebar displaying user-configured Hosts and grouped Bookmarks.
/// Note: `~/.ssh/config` is read in the background solely for alias resolution and never auto-populated here.
public struct SidebarView: View {
    @Bindable public var store: AppStore
    @State private var hoveredHostId: UUID?
    @State private var hoveredBookmarkId: UUID?
    @State private var collapsedRemoteGroups: Set<String> = []
    @State private var selectedSidebarHostKey: String?

    /// Creates a `SidebarView`.
    public init(store: AppStore) {
        self.store = store
    }

    /// Renders the translucent macOS sidebar sections including optional Recent Hosts.
    public var body: some View {
        List {
            if store.showRecentHosts && !store.recentHosts.isEmpty {
                recentHostsSection
            }
            savedHostsSection
            bookmarksSection
        }
        .listStyle(.sidebar)
        .navigationTitle("SFTP UI")
        .frame(minWidth: 240, idealWidth: 270, maxWidth: 340)
    }

    // MARK: - Recent Hosts

    /// Compact section displaying up to 5 recently connected hosts without modifying `~/.ssh/config`.
    private var recentHostsSection: some View {
        let lang = store.appLanguage
        return Section {
            ForEach(store.recentHosts) { entry in
                let isSelected = store.selectBeforeConnect && selectedSidebarHostKey == entry.hostKey
                Button {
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
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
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
        } header: {
            Text(L10n.t("最近连接", "Recent", lang: lang))
                .font(.system(size: 12, weight: .semibold))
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

    /// Section listing only user-configured SSH hosts (supports editing & deletion without touching `~/.ssh/config`).
    private var savedHostsSection: some View {
        let lang = store.appLanguage
        return Section {
            if store.savedHosts.isEmpty {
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
                .padding(.vertical, 6)
            } else {
                ForEach(store.savedHosts) { host in
                    hostRow(host)
                }
            }
        } header: {
            HStack {
                Text(L10n.t("主机", "Hosts", lang: lang))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button {
                    store.activeSheet = .hostEditor(nil)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .quickTooltip(L10n.t("添加主机 (⌘⇧H)", "Add Host (⌘⇧H)", lang: lang), edge: .leading)
            }
        }
    }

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
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
        )
        .onHover { hovering in
            hoveredHostId = hovering ? host.id : (hoveredHostId == host.id ? nil : hoveredHostId)
        }
        .contextMenu {
            Button("Connect in Current Tab") {
                Task { await store.connectSavedHost(host) }
            }
            Button("Connect in New Tab") {
                let newTab = store.createNewTab()
                Task { await store.connectSavedHost(host, inTab: newTab) }
            }
            Divider()
            Button("Edit Host…") {
                store.activeSheet = .hostEditor(host)
            }
            Button("Delete Host…", role: .destructive) {
                store.requestDeleteHost(host)
            }
        }
    }

    // MARK: - Bookmarks

    /// Section grouping Local, Remote (by host), and Workspace Pair bookmarks.
    private var bookmarksSection: some View {
        let lang = store.appLanguage
        return Section {
            let localBookmarks = sortedBookmarks(kind: .local)
            let remoteBookmarks = sortedBookmarks(kind: .remote)
            let pairBookmarks = sortedBookmarks(kind: .workspacePair)

            if localBookmarks.isEmpty && remoteBookmarks.isEmpty && pairBookmarks.isEmpty {
                Button {
                    store.activeSheet = .bookmarkEditor(nil)
                } label: {
                    Label(L10n.t("添加收藏…", "Add Bookmark…", lang: lang), systemImage: "star")
                        .font(store.uiFont(sizeDelta: -1))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 3)
            } else {
                if !pairBookmarks.isEmpty {
                    Text(L10n.t("工作区配对", "Workspace Pairs", lang: lang))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                    ForEach(pairBookmarks) { bookmark in
                        bookmarkRow(bookmark, icon: "rectangle.split.2x1.fill", tint: .indigo)
                    }
                }

                if !localBookmarks.isEmpty {
                    Text(L10n.t("本地路径", "Local Paths", lang: lang))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                    ForEach(localBookmarks) { bookmark in
                        bookmarkRow(bookmark, icon: "folder.fill", tint: .blue)
                    }
                }

                if !remoteBookmarks.isEmpty {
                    Text(L10n.t("远程路径", "Remote Paths", lang: lang))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                    ForEach(groupedRemoteHostNames(remoteBookmarks), id: \.self) { hostLabel in
                        let groupItems = remoteBookmarks.filter {
                            ($0.hostDisplayName ?? $0.hostKey ?? "Remote") == hostLabel
                        }
                        remoteBookmarkGroup(hostLabel: hostLabel, items: groupItems)
                    }
                }
            }
        } header: {
            HStack {
                Text(L10n.t("收藏夹", "Bookmarks", lang: lang))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button {
                    store.activeSheet = .bookmarkEditor(nil)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .quickTooltip(L10n.t("添加收藏 (⌘D)", "Add Bookmark (⌘D)", lang: lang), edge: .leading)
            }
        }
    }

    /// Renders a full-row clickable collapsible remote bookmark host group and its indented child rows.
    @ViewBuilder
    private func remoteBookmarkGroup(hostLabel: String, items: [Bookmark]) -> some View {
        let isExpanded = !collapsedRemoteGroups.contains(hostLabel)
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                toggleRemoteGroup(hostLabel)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                Text(hostLabel)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(items.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        if isExpanded {
            ForEach(items) { bookmark in
                bookmarkRow(bookmark, icon: "network", tint: .orange)
                    .padding(.leading, 14)
            }
        }
    }

    /// Toggles the collapsed state of a remote bookmark host group.
    private func toggleRemoteGroup(_ hostLabel: String) {
        if collapsedRemoteGroups.contains(hostLabel) {
            collapsedRemoteGroups.remove(hostLabel)
        } else {
            collapsedRemoteGroups.insert(hostLabel)
        }
    }

    /// Renders an individual bookmark item with click action, hover delete, and management context menu.
    private func bookmarkRow(_ bookmark: Bookmark, icon: String, tint: Color) -> some View {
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
                            .font(.system(size: 13.5))
                            .lineLimit(1)
                        Text(bookmarkSubtitle(bookmark))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
                .quickTooltip("Delete Bookmark", edge: .leading)
            }
        }
        .padding(.vertical, 2)
        .onHover { hovering in
            hoveredBookmarkId = hovering ? bookmark.id : (hoveredBookmarkId == bookmark.id ? nil : hoveredBookmarkId)
        }
        .contextMenu {
            Button(bookmark.kind == .workspacePair ? "Open Pair in New Tab" : "Open Bookmark") {
                Task { await store.openBookmark(bookmark) }
            }
            Button("Edit / Rename…") {
                store.activeSheet = .bookmarkEditor(bookmark)
            }
            Divider()
            Button("Move Up") {
                store.moveBookmark(bookmark, offset: -1)
            }
            Button("Move Down") {
                store.moveBookmark(bookmark, offset: 1)
            }
            Divider()
            Button("Delete Bookmark", role: .destructive) {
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
