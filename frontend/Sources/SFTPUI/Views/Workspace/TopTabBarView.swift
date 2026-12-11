import SwiftUI

/// Browser/Finder-style multi-tab bar and workspace toolbar with quick alias connect and controls.
public struct TopTabBarView: View {
    @Bindable public var store: AppStore
    @State private var showRateLimitPopover: Bool = false

    /// Creates a `TopTabBarView`.
    public init(store: AppStore) {
        self.store = store
    }

    /// Renders the top multi-tab strip and integrated toolbar controls.
    public var body: some View {
        VStack(spacing: 0) {
            tabStrip
            Divider()
            toolbarRow
        }
        .background(.bar)
        .zIndex(30)
    }

    /// Horizontal scrollable strip of independent dual-pane tabs with optional `Cmd` 1–9 shortcut badges.
    private var tabStrip: some View {
        let lang = store.appLanguage
        return HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(store.tabs.enumerated()), id: \.element.id) { index, tab in
                        tabPill(for: tab, tabIndex: index)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }

            Button {
                store.createNewTab()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13.5, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .quickTooltip(L10n.t("新建标签页 (⌘T)", "New Tab (⌘T)", lang: lang), edge: .bottom, alignTrailing: true)
            .padding(.trailing, 8)
        }
        .zIndex(2)
    }

    /// Renders an individual tab pill with connection dot, optional `1..9` badge, title, subtitle, and close button.
    private func tabPill(for tab: WorkspaceTabState, tabIndex: Int) -> some View {
        let isActive = tab.id == store.activeTabId
        let lang = store.appLanguage
        let showIndexBadge = store.showTabNumberBadges && store.isCommandKeyHeld && tabIndex < 9
        return HStack(spacing: 8) {
            if showIndexBadge {
                Text("\(tabIndex + 1)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: 17, height: 17)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4))
            } else {
                ConnectionStatusDot(state: tab.connectionState, isConnecting: tab.isConnecting)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(tab.tabTitle)
                        .font(store.uiFont(sizeDelta: -0.5, weight: isActive ? .semibold : .medium))
                        .lineLimit(1)
                    if tab.viewMode == .diff {
                        Text("DIFF")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                }
                Text(tab.tabSubtitle)
                    .font(store.uiFont(sizeDelta: -2.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 130, maxWidth: 230, alignment: .leading)

            Button {
                Task { await store.closeTab(tab.id) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .quickTooltip(L10n.t("关闭标签页 (⌘W)", "Close Tab (⌘W)", lang: lang), edge: .bottom)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isActive ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(isActive ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            store.activeTabId = tab.id
        }
    }

    /// Action toolbar featuring quick SSH alias connect, localized labeled workspace controls, and fast tooltips.
    private var toolbarRow: some View {
        let tab = store.activeTab
        let lang = store.appLanguage
        return HStack(spacing: 8) {
            // Quick SSH Alias Connect
            HStack(spacing: 7) {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .font(.system(size: 14.5))
                TextField(
                    L10n.t("快速连接 ~/.ssh/config 别名（如 lab-5880）…", "Quick connect ~/.ssh/config alias (e.g. lab-5880)…", lang: lang),
                    text: $store.quickConnectAlias
                )
                .textFieldStyle(.plain)
                .font(store.uiFont(sizeDelta: -1))
                .frame(minWidth: 135, idealWidth: 195, maxWidth: 265)
                .onSubmit {
                    let alias = store.quickConnectAlias
                    store.quickConnectAlias = ""
                    Task { await store.connectQuickAlias(alias) }
                }
                if !store.quickConnectAlias.isEmpty {
                    Button(L10n.t("连接", "Connect", lang: lang)) {
                        let alias = store.quickConnectAlias
                        store.quickConnectAlias = ""
                        Task { await store.connectQuickAlias(alias) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
            )

            Spacer(minLength: 6)

            // Diff Compare Toggle
            Button {
                if tab.viewMode == .diff {
                    tab.viewMode = .browser
                } else {
                    store.startDiffScan(for: tab)
                }
            } label: {
                Label(
                    tab.viewMode == .diff
                        ? L10n.t("返回文件浏览", "Back to Browser", lang: lang)
                        : L10n.t("差异对比", "Diff Compare", lang: lang),
                    systemImage: tab.viewMode == .diff ? "rectangle.split.2x1" : "arrow.left.arrow.right.square"
                )
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!tab.isConnected)
            .quickTooltip(tab.viewMode == .diff
                          ? L10n.t("返回双栏文件浏览", "Return to Dual-Pane File Browser", lang: lang)
                          : L10n.t("对比本机与远程目录差异", "Compare Local and Remote Directories", lang: lang))

            // Bookmark Workspace Pair
            Button {
                let defaultName = "\(URL(fileURLWithPath: tab.localPath).lastPathComponent) <-> \(tab.hostDisplayName ?? "Remote")"
                let preset = Bookmark(
                    name: defaultName,
                    kind: .workspacePair,
                    localPath: tab.localPath,
                    hostKey: tab.hostKey,
                    hostDisplayName: tab.hostDisplayName,
                    remotePath: tab.remotePath
                )
                store.activeSheet = .bookmarkEditor(preset)
            } label: {
                Label(L10n.t("收藏配对", "Save Pair", lang: lang), systemImage: "star.square.on.square")
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!tab.isConnected)
            .quickTooltip(L10n.t("将当前本机与远程目录保存为工作区配对", "Bookmark Current Local + Remote Pair", lang: lang))

            // Show / Hide Hidden Files
            Button {
                Task { await store.toggleShowHiddenFiles() }
            } label: {
                Label(L10n.t("隐藏文件", "Hidden", lang: lang), systemImage: store.showHiddenFiles ? "eye.fill" : "eye.slash")
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .tint(store.showHiddenFiles ? .accentColor : nil)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .quickTooltip(store.showHiddenFiles
                          ? L10n.t("隐藏点文件 (⌘⇧.)", "Hide Dotfiles (⌘⇧.)", lang: lang)
                          : L10n.t("显示隐藏文件 (⌘⇧.)", "Show Hidden Files (⌘⇧.)", lang: lang))

            // Refresh Active Tab
            Button {
                Task { await store.refreshActiveTab() }
            } label: {
                Label(L10n.t("刷新", "Refresh", lang: lang), systemImage: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .quickTooltip(L10n.t("刷新当前双栏 (⌘R)", "Refresh Both Panes (⌘R)", lang: lang))

            // Rate Limit Popover Trigger
            Button {
                showRateLimitPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "speedometer")
                        .font(.system(size: 12.5))
                    Text(store.transferStore.rateLimit.isLimited ? rateLimitSummary : L10n.t("限速", "Limit", lang: lang))
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .lineLimit(1)
                }
            }
            .buttonStyle(.bordered)
            .tint(store.transferStore.rateLimit.isLimited ? .orange : nil)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .popover(isPresented: $showRateLimitPopover, arrowEdge: .bottom) {
                RateLimitPopoverView(store: store)
            }
            .quickTooltip(L10n.t("实时设置上传/下载限速", "Configure Upload / Download Rate Limits", lang: lang), edge: .bottom, alignTrailing: true)

            // Settings Sheet Trigger
            Button {
                store.activeSheet = .settings
            } label: {
                Label(L10n.t("设置", "Settings", lang: lang), systemImage: "gearshape")
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .quickTooltip(L10n.t("偏好设置 (⌘,)", "Settings (⌘,)", lang: lang), edge: .bottom, alignTrailing: true)

            // Engine Status Badge
            HStack(spacing: 5) {
                Circle()
                    .fill(store.engineReady ? (store.coreClient.isMock ? Color.purple : Color.green) : Color.red)
                    .frame(width: 7.5, height: 7.5)
                Text(store.engineStatusText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.55), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .zIndex(1)
    }

    /// Concise badge text describing active upload/download limits.
    private var rateLimitSummary: String {
        let up = store.transferStore.rateLimit.uploadBytesPerSec
        let down = store.transferStore.rateLimit.downloadBytesPerSec
        var parts: [String] = []
        if up > 0 { parts.append("↑\(ByteFormatting.formatSpeed(up))") }
        if down > 0 { parts.append("↓\(ByteFormatting.formatSpeed(down))") }
        return parts.joined(separator: " ")
    }
}
