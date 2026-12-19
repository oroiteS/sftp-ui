import AppKit
import SwiftUI

/// Categories displayed in the left navigation rail of the two-pane Settings window.
public enum SettingsCategory: String, CaseIterable, Identifiable {
    case appearance
    case shortcuts
    case sftp
    case diff
    case system

    /// Identifiable conformance.
    public var id: String { rawValue }

    /// SF Symbol representing this category.
    public var systemImage: String {
        switch self {
        case .appearance: return "paintbrush.fill"
        case .shortcuts: return "keyboard"
        case .sftp: return "arrow.up.arrow.down.circle.fill"
        case .diff: return "arrow.left.arrow.right.square.fill"
        case .system: return "gearshape.2.fill"
        }
    }

    /// Accent color for the category icon badge.
    public var tint: Color {
        switch self {
        case .appearance: return .blue
        case .shortcuts: return .purple
        case .sftp: return .teal
        case .diff: return .orange
        case .system: return .indigo
        }
    }

    /// Localized title for this settings category.
    public func title(lang: AppLanguage) -> String {
        switch self {
        case .appearance: return L10n.t("外观", "Appearance", lang: lang)
        case .shortcuts: return L10n.t("快捷键", "Shortcuts", lang: lang)
        case .sftp: return L10n.t("SFTP 与传输", "SFTP & Transfers", lang: lang)
        case .diff: return L10n.t("差异对比", "Diff Compare", lang: lang)
        case .system: return L10n.t("系统与诊断", "System & Diagnostics", lang: lang)
        }
    }
}

/// Interactive key-capture button allowing users to record a new modifier + key shortcut cleanly.
private struct ShortcutRecorderButton: View {
    let binding: ShortcutBinding
    let language: AppLanguage
    let onRecord: (ShortcutBinding) -> Void

    @State private var isRecording: Bool = false
    @State private var monitor: Any?

    /// Renders either the current shortcut cap or an active "Press shortcut…" recording prompt.
    var body: some View {
        Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        } label: {
            Text(isRecording
                 ? L10n.t("请按下组合键… (Esc 取消)", "Press keys… (Esc)", lang: language)
                 : binding.displayString)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(isRecording ? Color.accentColor : .primary)
                .padding(.horizontal, 10)
                .frame(minWidth: 92)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isRecording ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isRecording ? Color.accentColor : Color.primary.opacity(0.22), lineWidth: isRecording ? 1.5 : 1)
                )
        }
        .buttonStyle(.plain)
        .onDisappear {
            stopRecording()
        }
    }

    /// Installs a temporary local `keyDown` monitor to capture the next modifier+key combination.
    private func startRecording() {
        stopRecording()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc cancels recording
                stopRecording()
                return nil
            }
            if let captured = ShortcutBinding.from(event: event) {
                stopRecording()
                onRecord(captured)
                return nil
            }
            return nil
        }
    }

    /// Stops recording and removes the local `NSEvent` monitor.
    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

/// Full two-pane searchable native Settings window covering Appearance, Shortcuts, SFTP & Transfers, Diff, and System & Diagnostics.
public struct SettingsSheet: View {
    @Bindable public var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCategory: SettingsCategory = .appearance
    @State private var searchText: String = ""

    // Transfer rate limit fields
    @State private var uploadValueText: String = ""
    @State private var uploadUnit: RateLimitUnit = .mbps
    @State private var downloadValueText: String = ""
    @State private var downloadUnit: RateLimitUnit = .mbps

    // File association draft
    @State private var newAssocExtension: String = ""
    @State private var newAssocAppPath: String = ""
    @State private var newAssocAppName: String = ""

    // Diff ignore draft
    @State private var newIgnorePattern: String = ""

    // System & Diagnostics state
    @State private var previewCacheSizeBytes: Int64 = 0
    @State private var logFiles: [DiagnosticLogFile] = []
    @State private var expandedLogPaths: Set<String> = []
    @State private var loadedLogContents: [String: SystemReadLogResult] = [:]
    @State private var isLoadingLogs: Bool = false

    private let installedFontFamilies: [String]

    /// Creates a `SettingsSheet` preloading available macOS font families.
    public init(store: AppStore) {
        self.store = store
        let families = NSFontManager.shared.availableFontFamilies.sorted()
        self.installedFontFamilies = ["System"] + families
    }

    /// Convenience accessor for the active interface language.
    private var lang: AppLanguage {
        store.appLanguage
    }

    /// Renders the two-pane searchable macOS Settings window.
    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                leftNavigationRail
                Divider()
                rightContentPane
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            SheetFooterBar {
                Text(L10n.t("设置实时保存并生效", "Settings save and apply immediately", lang: lang))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } trailing: {
                Button(L10n.t("完成", "Done", lang: lang)) {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 860, height: 620)
        .onAppear {
            syncRateLimitFields()
            previewCacheSizeBytes = store.computePreviewCacheSizeBytes()
            store.refreshKeychainHealth()
            Task { await reloadDiagnosticLogs() }
        }
    }

    // MARK: - Left Navigation Rail

    /// Left sidebar rail with real-time Search Settings box and 5 category navigation buttons.
    private var leftNavigationRail: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Search Box
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                TextField(L10n.t("搜索设置…", "Search settings…", lang: lang), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
            )

            // Categories
            VStack(spacing: 4) {
                ForEach(SettingsCategory.allCases) { category in
                    let isSelected = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedCategory == category
                    Button {
                        searchText = ""
                        selectedCategory = category
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(category.tint.opacity(isSelected ? 0.25 : 0.14))
                                Image(systemName: category.systemImage)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(category.tint)
                            }
                            .frame(width: 24, height: 24)

                            Text(category.title(lang: lang))
                                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            // Compact engine indicator at bottom of rail
            HStack(spacing: 6) {
                Circle()
                    .fill(store.engineReady ? (store.coreClient.isMock ? Color.purple : Color.green) : Color.red)
                    .frame(width: 7.5, height: 7.5)
                Text(store.engineStatusText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(14)
        .frame(width: 215)
        .frame(maxHeight: .infinity)
        .background(.bar.opacity(0.55))
    }

    // MARK: - Right Content Pane

    /// Right scrollable pane showing either the active category or cross-category search results.
    private var rightContentPane: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 0) {
            SheetHeaderBar(
                systemImage: query.isEmpty ? selectedCategory.systemImage : "magnifyingglass",
                tint: query.isEmpty ? selectedCategory.tint : .accentColor,
                title: query.isEmpty
                    ? selectedCategory.title(lang: lang)
                    : L10n.t("搜索结果：“\(query)”", "Search Results: \"\(query)\"", lang: lang),
                subtitle: query.isEmpty
                    ? categorySubtitle(selectedCategory)
                    : L10n.t("正在跨全部分类匹配设置项", "Showing matching settings across all categories", lang: lang)
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if query.isEmpty {
                        categoryContent(selectedCategory)
                    } else {
                        searchResultsContent(query: query)
                    }
                }
                .padding(18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Returns a concise localized subtitle for each settings category header.
    private func categorySubtitle(_ category: SettingsCategory) -> String {
        switch category {
        case .appearance:
            return L10n.t("自定义语言、主题、字体缩放、窗口不透明度与侧边栏主机交互。", "Customize language, theme, typography, window opacity, and sidebar host behavior.", lang: lang)
        case .shortcuts:
            return L10n.t("配置标签页角标切换、应用内快捷键与全局系统唤出热键。", "Configure tab badges, customizable in-app shortcuts, and system-wide toggle hotkey.", lang: lang)
        case .sftp:
            return L10n.t("设置远程双击行为、扩展名打开应用、并发传输、打包加速与限速。", "Configure remote double-click behavior, file associations, concurrency, tar transfers, and rate limits.", lang: lang)
        case .diff:
            return L10n.t("配置目录差异扫描时钟容差与默认忽略路径规则。", "Configure directory comparison clock tolerance and default ignore rules.", lang: lang)
        case .system:
            return L10n.t("管理会话恢复、后台运行、预览缓存、Keychain 健康探测与 SSH 诊断日志。", "Manage session restore, background running, preview cache, Keychain probe, and SSH diagnostic logs.", lang: lang)
        }
    }

    /// Renders all cards for a single selected category.
    @ViewBuilder
    private func categoryContent(_ category: SettingsCategory) -> some View {
        switch category {
        case .appearance:
            appearanceLanguageThemeCard
            appearanceTypographyWindowCard
            appearanceHostListCard
        case .shortcuts:
            shortcutsTabsAndGlobalCard
            shortcutsInAppTableCard
        case .sftp:
            sftpInteractionAndDownloadsCard
            sftpFileAssociationsCard
            sftpTransferEngineCard
            sftpRateLimitsCard
        case .diff:
            diffSettingsCard
        case .system:
            systemSessionBackgroundCard
            systemCacheAndKeychainCard
            systemDiagnosticsLogsCard
        }
    }

    /// Renders matching setting cards across all 5 categories when searching.
    @ViewBuilder
    private func searchResultsContent(query: String) -> some View {
        let q = query.lowercased()
        let matchLanguageTheme = matches(q, ["language", "语言", "theme", "主题", "dark", "light", "深色", "浅色"])
        let matchTypography = matches(q, ["font", "字体", "size", "字号", "opacity", "不透明度", "透明度", "glass", "毛玻璃", "window", "窗口"])
        let matchHostList = matches(q, ["recent", "最近", "select", "先选中", "host", "主机", "sidebar", "侧边栏"])
        let matchGlobalShortcuts = matches(q, ["tab", "badge", "角标", "标签", "global", "全局", "hotkey", "热键", "shortcut", "快捷键"])
        let matchInAppShortcuts = matches(q, ["shortcut", "快捷键", "key", "刷新", "新建", "关闭", "删除", "地址栏", "refresh", "delete"])
        let matchSFTPBehavior = matches(q, ["double", "双击", "hidden", "隐藏", "download", "下载", "folder", "目录"])
        let matchFileAssoc = matches(q, ["association", "关联", "extension", "扩展名", "app", "打开", "yaml", "log"])
        let matchTransferEngine = matches(q, ["compress", "archive", "打包", "压缩", "concurrent", "并发", "skip", "跳过", "unchanged", "未改", "keepalive", "保活", "ssh", "sleep", "休眠", "awake", "唤醒", "power", "电源", "caffeine", "idle"])
        let matchRateLimit = matches(q, ["rate", "limit", "speed", "限速", "上传", "下载", "upload", "download", "bandwidth"])
        let matchDiff = matches(q, ["diff", "差异", "tolerance", "容差", "ignore", "忽略", "venv", "git"])
        let matchSessionBg = matches(q, ["session", "restore", "会话", "恢复", "background", "后台", "menu bar", "菜单栏", "tray", "图标"])
        let matchCacheKeychain = matches(q, ["cache", "缓存", "preview", "预览", "keychain", "凭据", "钥匙串"])
        let matchDiagnostics = matches(q, ["diagnostic", "诊断", "log", "日志", "ssh"])

        let anyMatch = matchLanguageTheme || matchTypography || matchHostList || matchGlobalShortcuts
            || matchInAppShortcuts || matchSFTPBehavior || matchFileAssoc || matchTransferEngine
            || matchRateLimit || matchDiff || matchSessionBg || matchCacheKeychain || matchDiagnostics

        if !anyMatch {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.secondary)
                Text(L10n.t("未找到匹配的设置项", "No matching settings found", lang: lang))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 60)
        } else {
            if matchLanguageTheme { appearanceLanguageThemeCard }
            if matchTypography { appearanceTypographyWindowCard }
            if matchHostList { appearanceHostListCard }
            if matchGlobalShortcuts { shortcutsTabsAndGlobalCard }
            if matchInAppShortcuts { shortcutsInAppTableCard }
            if matchSFTPBehavior { sftpInteractionAndDownloadsCard }
            if matchFileAssoc { sftpFileAssociationsCard }
            if matchTransferEngine { sftpTransferEngineCard }
            if matchRateLimit { sftpRateLimitsCard }
            if matchDiff { diffSettingsCard }
            if matchSessionBg { systemSessionBackgroundCard }
            if matchCacheKeychain { systemCacheAndKeychainCard }
            if matchDiagnostics { systemDiagnosticsLogsCard }
        }
    }

    /// Evaluates whether a lowercased query matches any keyword in `keywords`.
    private func matches(_ query: String, _ keywords: [String]) -> Bool {
        keywords.contains(where: { $0.contains(query) || query.contains($0) })
    }

    // MARK: - 1. Appearance Cards

    /// Language and Theme selection card.
    private var appearanceLanguageThemeCard: some View {
        FormSectionCard(L10n.t("语言与主题", "Language & Theme", lang: lang)) {
            HStack(alignment: .bottom, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    FormFieldLabel(L10n.t("界面语言", "Interface Language", lang: lang))
                    Picker("", selection: $store.appLanguage) {
                        ForEach(AppLanguage.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: store.appLanguage) { _, _ in
                        store.persistState()
                        store.applyMenuBarIcon()
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    FormFieldLabel(L10n.t("主题模式", "Theme", lang: lang))
                    Picker("", selection: $store.appTheme) {
                        ForEach(AppTheme.allCases) { option in
                            Text(L10n.themeName(option, lang: lang)).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: store.appTheme) { _, _ in
                        store.persistState()
                    }
                }
            }
        }
    }

    /// Typography, Window Opacity, and Glass Background card.
    private var appearanceTypographyWindowCard: some View {
        FormSectionCard(L10n.t("字体与窗口视觉", "Typography & Window", lang: lang)) {
            HStack(alignment: .bottom, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    FormFieldLabel(L10n.t("界面字体", "Interface Font", lang: lang))
                    BorderedMenuSelector(
                        title: store.uiFontFamily == "System" ? L10n.t("系统默认 (System)", "System Default", lang: lang) : store.uiFontFamily,
                        systemImage: "textformat"
                    ) {
                        ForEach(installedFontFamilies, id: \.self) { family in
                            Button(family == "System" ? L10n.t("系统默认 (System)", "System Default", lang: lang) : family) {
                                store.uiFontFamily = family
                                store.persistState()
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    FormFieldLabel(L10n.t("界面字号", "Font Size", lang: lang), badge: "\(Int(store.uiFontSize)) pt")
                    HStack(spacing: 8) {
                        Slider(value: $store.uiFontSize, in: 12...18, step: 1)
                            .onChange(of: store.uiFontSize) { _, _ in
                                store.persistState()
                            }
                        Stepper("", value: $store.uiFontSize, in: 12...18, step: 1)
                            .labelsHidden()
                    }
                    .frame(height: 34)
                }
            }

            Divider().opacity(0.45)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    FormFieldLabel(L10n.t("窗口不透明度", "Window Opacity", lang: lang), badge: "\(Int((store.windowOpacity * 100).rounded()))%")
                    HStack(spacing: 6) {
                        ForEach([1.0, 0.85, 0.70], id: \.self) { preset in
                            Button("\(Int((preset * 100).rounded()))%") {
                                store.windowOpacity = preset
                                store.persistState()
                            }
                            .buttonStyle(.bordered)
                            .tint(abs(store.windowOpacity - preset) < 0.01 ? .accentColor : nil)
                            .controlSize(.small)
                        }
                    }
                }
                Text(L10n.t("调节整个应用窗口的不透明度（100% 为完全不透明，数值越低越透明）。", "Adjust main window opacity (100% is fully opaque, lower values are more transparent).", lang: lang))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Slider(value: $store.windowOpacity, in: 0.70...1.0, step: 0.01)
                    .onChange(of: store.windowOpacity) { _, _ in
                        store.persistState()
                    }
            }

            Divider().opacity(0.45)

            settingsToggleRow(
                title: L10n.t("启用毛玻璃窗口背景", "Enable Translucent Glass Background", lang: lang),
                subtitle: L10n.t("在窗口底层启用 macOS NSVisualEffectView 磨砂材质（100% 不透明时效果较淡）。", "Applies macOS NSVisualEffectView behind-window blur material (subtle at 100% opacity).", lang: lang),
                isOn: Binding(
                    get: { store.useGlassBackground },
                    set: { newVal in
                        store.useGlassBackground = newVal
                        store.persistState()
                    }
                )
            )
        }
    }

    /// Sidebar host list interaction preferences card.
    private var appearanceHostListCard: some View {
        FormSectionCard(L10n.t("侧边栏主机列表", "Sidebar Host List", lang: lang)) {
            settingsToggleRow(
                title: L10n.t("显示最近连接的主机", "Show Recent Hosts", lang: lang),
                subtitle: L10n.t("在侧边栏 Hosts 上方显示最近连接的 5 台主机，绝不修改 ~/.ssh/config。", "Shows up to 5 recently connected hosts above Hosts without modifying ~/.ssh/config.", lang: lang),
                isOn: Binding(
                    get: { store.showRecentHosts },
                    set: { newVal in
                        store.showRecentHosts = newVal
                        store.persistState()
                    }
                )
            )

            Divider().opacity(0.45)

            settingsToggleRow(
                title: L10n.t("先选中再连接", "Select Before Connecting", lang: lang),
                subtitle: L10n.t("开启后单击侧边栏主机仅高亮选中，双击或再次单击才发起连接。", "Single-clicking a sidebar host selects it; double-clicking or clicking again connects.", lang: lang),
                isOn: Binding(
                    get: { store.selectBeforeConnect },
                    set: { newVal in
                        store.selectBeforeConnect = newVal
                        store.persistState()
                    }
                )
            )
        }
    }

    // MARK: - 2. Shortcuts Cards

    /// Tab number badges and global system-wide hotkey configuration card.
    private var shortcutsTabsAndGlobalCard: some View {
        FormSectionCard(L10n.t("标签页切换与全局热键", "Tab Switching & Global Hotkey", lang: lang)) {
            settingsToggleRow(
                title: L10n.t("按住 ⌘ 时显示标签页序号角标", "Show Tab Number Badges When Holding ⌘", lang: lang),
                subtitle: L10n.t("在前 9 个标签页上显示 1~9 角标，配合 ⌘1~⌘9 快速切换工作区。", "Displays 1–9 badges on the first 9 tabs for instant ⌘1–⌘9 switching.", lang: lang),
                isOn: Binding(
                    get: { store.showTabNumberBadges },
                    set: { newVal in
                        store.showTabNumberBadges = newVal
                        store.persistState()
                    }
                )
            )

            Divider().opacity(0.45)

            settingsToggleRow(
                title: L10n.t("启用全局系统唤出快捷键", "Enable System-Wide Global Hotkey", lang: lang),
                subtitle: L10n.t("在任意 macOS 应用中一键显示或隐藏 SFTP UI 窗口（基于 Carbon 热键，无需辅助功能权限）。", "Toggle showing or hiding SFTP UI from any app using macOS Carbon hotkeys (no Accessibility prompt).", lang: lang),
                isOn: Binding(
                    get: { store.globalHotkeyEnabled },
                    set: { newVal in
                        store.globalHotkeyEnabled = newVal
                        store.persistState()
                        store.applyGlobalHotKey()
                    }
                )
            )

            if store.globalHotkeyEnabled {
                HStack(spacing: 10) {
                    Text(L10n.t("全局切换窗口快捷键", "Global Toggle Window Hotkey", lang: lang))
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    ShortcutRecorderButton(binding: store.globalHotkey, language: lang) { recorded in
                        store.globalHotkey = recorded
                        store.persistState()
                        store.applyGlobalHotKey()
                    }
                    Button(L10n.t("重置", "Reset", lang: lang)) {
                        store.globalHotkey = .defaultGlobalHotkey
                        store.persistState()
                        store.applyGlobalHotKey()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.globalHotkey == .defaultGlobalHotkey)
                }
            }
        }
    }

    /// Customizable in-app shortcuts table card with per-row recorder, per-row reset, and Reset All.
    private var shortcutsInAppTableCard: some View {
        FormSectionCard(L10n.t("应用内自定义快捷键", "In-App Shortcuts", lang: lang)) {
            HStack {
                Text(L10n.t("点击任意快捷键录制新的修饰键+按键组合。", "Click any shortcut pill to record a new modifier + key combo.", lang: lang))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.t("全部重置", "Reset All", lang: lang)) {
                    store.resetAllShortcuts()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.customShortcuts.isEmpty)
            }

            Divider().opacity(0.45)

            VStack(spacing: 8) {
                ForEach(ShortcutActionID.allCases) { action in
                    let current = store.shortcut(for: action)
                    let isCustomized = current != action.defaultBinding
                    HStack(spacing: 10) {
                        Text(L10n.shortcutTitle(action, lang: lang))
                            .font(.system(size: 13))
                        Spacer()
                        ShortcutRecorderButton(binding: current, language: lang) { recorded in
                            store.setShortcut(recorded, for: action)
                        }
                        Button(L10n.t("重置", "Reset", lang: lang)) {
                            store.resetShortcut(for: action)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!isCustomized)
                    }
                }
            }
        }
    }

    // MARK: - 3. SFTP & Transfers Cards

    /// Remote double-click behavior, hidden files toggle, and default download folder card.
    private var sftpInteractionAndDownloadsCard: some View {
        FormSectionCard(L10n.t("文件交互与默认下载", "File Actions & Downloads", lang: lang)) {
            VStack(alignment: .leading, spacing: 6) {
                FormFieldLabel(L10n.t("双击远程文件行为（文件夹始终打开）", "Remote File Double-Click Action (Folders Always Open)", lang: lang))
                Picker("", selection: $store.remoteDoubleClickAction) {
                    ForEach(RemoteDoubleClickAction.allCases) { action in
                        Text(L10n.doubleClickActionName(action, lang: lang)).tag(action)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: store.remoteDoubleClickAction) { _, _ in
                    store.persistState()
                }
            }

            Divider().opacity(0.45)

            settingsToggleRow(
                title: L10n.t("显示隐藏文件（点文件）", "Show Hidden Files (Dotfiles)", lang: lang),
                subtitle: L10n.t("与顶栏按钮同步；隐藏文件将以 macOS Finder 风格半透明展示。", "Synced with the toolbar toggle; dotfiles render semi-transparently like macOS Finder.", lang: lang),
                isOn: Binding(
                    get: { store.showHiddenFiles },
                    set: { newVal in
                        Task { await store.setShowHiddenFiles(newVal) }
                    }
                )
            )

            Divider().opacity(0.45)

            HStack(alignment: .bottom, spacing: 10) {
                LabeledInputField(
                    L10n.t("默认下载文件夹", "Default Download Folder", lang: lang),
                    placeholder: store.resolvedDefaultDownloadDir,
                    text: $store.defaultDownloadDir,
                    badge: store.defaultDownloadDir.isEmpty ? L10n.t("默认 ~/Downloads", "Default ~/Downloads", lang: lang) : nil,
                    isMonospaced: true
                ) {
                    store.persistState()
                }
                .onChange(of: store.defaultDownloadDir) { _, _ in
                    store.persistState()
                }

                FormAccessoryButton(L10n.t("浏览…", "Browse…", lang: lang), systemImage: "folder") {
                    if let path = pickFolder(initialPath: store.resolvedDefaultDownloadDir) {
                        store.defaultDownloadDir = path
                        store.persistState()
                    }
                }
            }
        }
    }

    /// Extension-to-App file association manager card.
    private var sftpFileAssociationsCard: some View {
        FormSectionCard(L10n.t("按扩展名关联本机打开应用（仅下载打开，不自动回传）", "File Associations by Extension (Download-Only, No Auto Sync-Back)", lang: lang)) {
            if store.fileAssociations.isEmpty {
                Text(L10n.t("暂未配置自定义关联；打开远程文件时将使用 macOS 默认应用。", "No custom associations yet; remote files open with macOS default apps.", lang: lang))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(store.fileAssociations) { assoc in
                        HStack(spacing: 10) {
                            Text(assoc.fileExtension)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                            VStack(alignment: .leading, spacing: 1) {
                                Text(assoc.appName)
                                    .font(.system(size: 13, weight: .medium))
                                Text(assoc.appPath)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                store.fileAssociations.removeAll { $0.id == assoc.id }
                                store.persistState()
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12.5))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }

            Divider().opacity(0.45)

            HStack(alignment: .bottom, spacing: 8) {
                LabeledInputField(
                    L10n.t("扩展名", "Extension", lang: lang),
                    placeholder: ".yaml",
                    text: $newAssocExtension,
                    isMonospaced: true
                )
                .frame(width: 110)

                LabeledInputField(
                    L10n.t("应用程序", "Application", lang: lang),
                    placeholder: L10n.t("选择 .app 应用…", "Choose .app bundle…", lang: lang),
                    text: $newAssocAppName,
                    isMonospaced: false
                )

                FormAccessoryButton(L10n.t("选择应用…", "Choose App…", lang: lang), systemImage: "app.badge") {
                    pickApplicationBundle()
                }

                FormAccessoryButton(L10n.t("添加", "Add", lang: lang), systemImage: "plus") {
                    addFileAssociation()
                }
                .disabled(FileAssociation.normalizeExtension(newAssocExtension).isEmpty || newAssocAppPath.isEmpty)
            }
        }
    }

    /// Concurrency, skip unchanged, tar archive transfers, and SSH pool keep-alive card.
    private var sftpTransferEngineCard: some View {
        FormSectionCard(L10n.t("传输引擎与 SSH 连接保活", "Transfer Engine & SSH Keep-Alive", lang: lang)) {
            HStack(alignment: .bottom, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    FormFieldLabel(L10n.t("最大并发文件数", "Max Concurrent Files", lang: lang), badge: "\(store.maxConcurrentFiles)")
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(store.maxConcurrentFiles) },
                                set: { store.maxConcurrentFiles = Int($0.rounded()) }
                            ),
                            in: 1...12,
                            step: 1
                        )
                        .onChange(of: store.maxConcurrentFiles) { _, _ in
                            store.persistState()
                            Task { await store.syncTransferOptions() }
                        }
                    }
                    .frame(height: 34)
                }

                VStack(alignment: .leading, spacing: 5) {
                    FormFieldLabel(L10n.t("SSH 连接保活时间", "SSH Pool Keep-Alive", lang: lang))
                    BorderedMenuSelector(
                        title: L10n.keepAliveLabel(store.sshKeepAliveIdleSec, lang: lang),
                        systemImage: "bolt.shield"
                    ) {
                        ForEach([0, 60, 300, 900, 1800], id: \.self) { sec in
                            Button(L10n.keepAliveLabel(sec, lang: lang)) {
                                store.sshKeepAliveIdleSec = sec
                                store.persistState()
                                Task { await store.syncSSHPoolOptions() }
                            }
                        }
                    }
                }
            }

            Divider().opacity(0.45)

            settingsToggleRow(
                title: L10n.t("传输时阻止电脑休眠", "Prevent Mac from Sleeping During Transfers", lang: lang),
                subtitle: L10n.t(
                    "有活跃传输时阻止系统空闲休眠并禁用 App Nap（允许屏幕息屏，无法阻止合盖休眠）；全部暂停或完成后自动恢复。",
                    "Prevents idle system sleep and App Nap while transfers are active (display may still sleep; does not override lid-close sleep). Automatically released when paused or finished.",
                    lang: lang
                ),
                isOn: Binding(
                    get: { store.preventSleepDuringTransfer },
                    set: { newValue in
                        store.preventSleepDuringTransfer = newValue
                        store.persistState()
                    }
                )
            )

            Divider().opacity(0.45)

            settingsToggleRow(
                title: L10n.t("跳过未改文件（类 rsync）", "Skip Unchanged Files (rsync-style)", lang: lang),
                subtitle: L10n.t("目标已存在且大小与修改时间在容差内一致时自动跳过，不弹冲突框。", "Automatically skips destination files matching size and mtime tolerance.", lang: lang),
                isOn: Binding(
                    get: { store.skipUnchangedFiles },
                    set: { newVal in
                        store.skipUnchangedFiles = newVal
                        store.persistState()
                        Task { await store.syncTransferOptions() }
                    }
                )
            )

            Divider().opacity(0.45)

            settingsToggleRow(
                title: L10n.t("文件夹压缩传输（上传）", "Compress Folder Upload (tar.gz)", lang: lang),
                subtitle: L10n.t("上传目录时尝试流式 tar.gz 经 SSH 解压，远端不支持时静默回退 SFTP。", "Streams tar.gz over SSH exec for folder uploads; falls back to SFTP automatically.", lang: lang),
                isOn: Binding(
                    get: { store.compressFolderUpload },
                    set: { newVal in
                        store.compressFolderUpload = newVal
                        store.persistState()
                        Task { await store.syncTransferOptions() }
                    }
                )
            )

            Divider().opacity(0.45)

            settingsToggleRow(
                title: L10n.t("打包下载（下载目录）", "Archive Folder Download (tar.gz)", lang: lang),
                subtitle: L10n.t("下载目录时尝试远端 tar.gz 流式回传本地解压（防路径穿越），不支持时自动回退 SFTP。", "Streams remote tar.gz archives locally with path-traversal protection; falls back cleanly.", lang: lang),
                isOn: Binding(
                    get: { store.archiveFolderDownload },
                    set: { newVal in
                        store.archiveFolderDownload = newVal
                        store.persistState()
                        Task { await store.syncTransferOptions() }
                    }
                )
            )
        }
    }

    /// Global live upload/download speed limits card.
    private var sftpRateLimitsCard: some View {
        FormSectionCard(L10n.t("实时带宽限速", "Real-Time Bandwidth Limits", lang: lang)) {
            rateLimitBlock(
                title: L10n.t("上传限速", "Upload Speed Limit", lang: lang),
                icon: "arrow.up.circle.fill",
                tint: .blue,
                currentBytesPerSec: store.transferStore.rateLimit.uploadBytesPerSec,
                customText: $uploadValueText,
                unit: $uploadUnit
            ) { bytesPerSec in
                applyRateLimits(upload: bytesPerSec, download: store.transferStore.rateLimit.downloadBytesPerSec)
            }

            Divider().opacity(0.45)

            rateLimitBlock(
                title: L10n.t("下载限速", "Download Speed Limit", lang: lang),
                icon: "arrow.down.circle.fill",
                tint: .green,
                currentBytesPerSec: store.transferStore.rateLimit.downloadBytesPerSec,
                customText: $downloadValueText,
                unit: $downloadUnit
            ) { bytesPerSec in
                applyRateLimits(upload: store.transferStore.rateLimit.uploadBytesPerSec, download: bytesPerSec)
            }
        }
    }

    // MARK: - 4. Diff Compare Card

    /// Directory diff clock tolerance and editable ignore pattern chips card.
    private var diffSettingsCard: some View {
        FormSectionCard(L10n.t("目录差异对比", "Directory Diff Defaults", lang: lang)) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("时钟容差", "Clock Tolerance", lang: lang))
                        .font(.system(size: 13.5, weight: .medium))
                    Text(L10n.t("规避本机与服务器系统时钟微小偏差（同时作用于跳过未改文件）。", "Ignores small mtime skew between Mac and remote servers (also used by Skip Unchanged).", lang: lang))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Stepper(value: $store.diffMtimeToleranceSec, in: 0...60) {
                    Text("\(store.diffMtimeToleranceSec) s")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .frame(width: 48, alignment: .trailing)
                }
                .onChange(of: store.diffMtimeToleranceSec) { _, _ in
                    store.persistState()
                    Task { await store.syncTransferOptions() }
                }
            }

            Divider().opacity(0.45)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    FormFieldLabel(L10n.t("默认忽略规则", "Default Ignore Patterns", lang: lang), badge: "\(store.diffIgnorePatterns.count)")
                    Button(L10n.t("重置默认", "Reset Defaults", lang: lang)) {
                        store.resetDiffIgnorePatterns()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.diffIgnorePatterns, id: \.self) { pattern in
                            HStack(spacing: 5) {
                                Text(pattern)
                                    .font(.system(size: 12, design: .monospaced))
                                Button {
                                    store.diffIgnorePatterns.removeAll { $0 == pattern }
                                    store.persistState()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack(alignment: .bottom, spacing: 8) {
                    LabeledInputField(
                        "",
                        placeholder: L10n.t("添加忽略模式（如 .tox、dist、*.pyc）", "Add ignore pattern (e.g. .tox, dist, *.pyc)", lang: lang),
                        text: $newIgnorePattern,
                        isMonospaced: true
                    ) {
                        addIgnorePattern()
                    }
                    FormAccessoryButton(L10n.t("添加", "Add", lang: lang), systemImage: "plus") {
                        addIgnorePattern()
                    }
                    .disabled(newIgnorePattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - 5. System & Diagnostics Cards

    /// Session restore, background running, and menu bar icon card.
    private var systemSessionBackgroundCard: some View {
        FormSectionCard(L10n.t("会话与后台运行", "Session & Background", lang: lang)) {
            settingsToggleRow(
                title: L10n.t("恢复上次的标签页和工作区", "Restore Last Session Tabs", lang: lang),
                subtitle: L10n.t("下次启动时自动还原上次打开的本机目录与远程主机工作区。", "Automatically restores open local paths and reconnects remote tabs on next launch.", lang: lang),
                isOn: Binding(
                    get: { store.restoreLastSession },
                    set: { newVal in
                        store.restoreLastSession = newVal
                        store.persistState()
                    }
                )
            )

            Divider().opacity(0.45)

            settingsToggleRow(
                title: L10n.t("关闭窗口后在后台运行", "Keep Running in Background When Window Closes", lang: lang),
                subtitle: L10n.t("点击关闭按钮时隐藏主窗口而非退出，保持传输与 SSH 保活连接不断开；点击程序坞或菜单栏图标可恢复。", "Hides the window on close to keep active transfers and SSH keep-alive running; click Dock or menu bar icon to reopen.", lang: lang),
                isOn: Binding(
                    get: { store.keepRunningInBackground },
                    set: { newVal in
                        store.keepRunningInBackground = newVal
                        store.persistState()
                    }
                )
            )

            Divider().opacity(0.45)

            settingsToggleRow(
                title: L10n.t("显示菜单栏图标", "Show Menu Bar Icon", lang: lang),
                subtitle: L10n.t("在 macOS 顶部菜单栏显示快捷图标，支持查看活跃传输数量、唤出窗口与退出。", "Shows an NSStatusItem in the macOS menu bar with active transfer count and quick window controls.", lang: lang),
                isOn: Binding(
                    get: { store.showMenuBarIcon },
                    set: { newVal in
                        store.showMenuBarIcon = newVal
                        store.persistState()
                        store.applyMenuBarIcon()
                    }
                )
            )
        }
    }

    /// Preview cache directory, size readout, and Keychain availability probe card.
    private var systemCacheAndKeychainCard: some View {
        FormSectionCard(L10n.t("缓存与凭据保护", "Preview Cache & Keychain", lang: lang)) {
            VStack(alignment: .leading, spacing: 6) {
                FormFieldLabel(
                    L10n.t("临时预览缓存目录", "Temporary Preview Cache Directory", lang: lang),
                    badge: ByteFormatting.formatBytes(previewCacheSizeBytes)
                )
                HStack(alignment: .bottom, spacing: 8) {
                    LabeledInputField(
                        "",
                        placeholder: AppStore.defaultPreviewCacheRootPath,
                        text: $store.customPreviewCacheDir,
                        isMonospaced: true
                    ) {
                        store.persistState()
                        previewCacheSizeBytes = store.computePreviewCacheSizeBytes()
                    }
                    .onChange(of: store.customPreviewCacheDir) { _, _ in
                        store.persistState()
                        previewCacheSizeBytes = store.computePreviewCacheSizeBytes()
                    }

                    FormAccessoryButton(L10n.t("浏览…", "Browse…", lang: lang), systemImage: "folder") {
                        if let path = pickFolder(initialPath: store.previewCacheRootPath) {
                            store.customPreviewCacheDir = path
                            store.persistState()
                            previewCacheSizeBytes = store.computePreviewCacheSizeBytes()
                        }
                    }

                    FormAccessoryButton(L10n.t("清理", "Clear", lang: lang), systemImage: "trash") {
                        store.cleanupPreviewCache()
                        previewCacheSizeBytes = store.computePreviewCacheSizeBytes()
                        store.showToast(L10n.t("已清理预览缓存", "Cleared preview cache", lang: lang))
                    }
                }
            }

            Divider().opacity(0.45)

            HStack(spacing: 10) {
                Image(systemName: store.keychainAvailable ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(store.keychainAvailable ? .green : .red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("凭据保护状态（macOS Keychain）", "Credential Protection (macOS Keychain)", lang: lang))
                        .font(.system(size: 13.5, weight: .medium))
                    Text(store.keychainAvailable
                         ? L10n.t("可用（macOS Keychain 读写正常）", "Available (macOS Keychain OK)", lang: lang)
                         : store.keychainStatusDetail)
                        .font(.system(size: 12))
                        .foregroundStyle(store.keychainAvailable ? .green : .red)
                }
                Spacer()
                FormAccessoryButton(L10n.t("重新检测", "Refresh", lang: lang), systemImage: "arrow.clockwise") {
                    store.refreshKeychainHealth()
                }
            }
        }
    }

    /// SSH/SFTP diagnostics toggle, directory picker, and expandable date-grouped log viewer card.
    private var systemDiagnosticsLogsCard: some View {
        FormSectionCard(L10n.t("SSH 诊断日志", "SSH Diagnostics Logs", lang: lang)) {
            settingsToggleRow(
                title: L10n.t("启用 SSH / SFTP 诊断日志", "Enable SSH / SFTP Diagnostic Logging", lang: lang),
                subtitle: L10n.t("按日期记录连接、握手与传输错误日志（严禁记录任何密码与私钥口令）。", "Writes dated connection, handshake, and transfer error logs (never logs passwords or passphrases).", lang: lang),
                isOn: Binding(
                    get: { store.diagnosticsEnabled },
                    set: { newVal in
                        store.diagnosticsEnabled = newVal
                        store.persistState()
                        Task {
                            await store.syncDiagnostics()
                            await reloadDiagnosticLogs()
                        }
                    }
                )
            )

            Divider().opacity(0.45)

            HStack(alignment: .bottom, spacing: 8) {
                LabeledInputField(
                    L10n.t("日志目录", "Log Directory", lang: lang),
                    placeholder: AppStore.defaultDiagnosticsLogDir,
                    text: $store.diagnosticsLogDir,
                    isMonospaced: true
                ) {
                    store.persistState()
                    Task {
                        await store.syncDiagnostics()
                        await reloadDiagnosticLogs()
                    }
                }

                FormAccessoryButton(L10n.t("浏览…", "Browse…", lang: lang), systemImage: "folder") {
                    if let path = pickFolder(initialPath: store.resolvedDiagnosticsLogDir) {
                        store.diagnosticsLogDir = path
                        store.persistState()
                        Task {
                            await store.syncDiagnostics()
                            await reloadDiagnosticLogs()
                        }
                    }
                }

                FormAccessoryButton(L10n.t("在访达中打开", "Finder", lang: lang), systemImage: "arrow.up.forward.square") {
                    try? FileManager.default.createDirectory(atPath: store.resolvedDiagnosticsLogDir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: store.resolvedDiagnosticsLogDir))
                }
            }

            HStack(spacing: 8) {
                Text(L10n.t("按日期记录（\(logFiles.count) 个文件）", "Logs by Date (\(logFiles.count) file(s))", lang: lang))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await reloadDiagnosticLogs() }
                } label: {
                    Label(L10n.t("刷新", "Refresh", lang: lang), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    Task {
                        _ = await store.clearDiagnosticLogs()
                        expandedLogPaths.removeAll()
                        loadedLogContents.removeAll()
                        await reloadDiagnosticLogs()
                    }
                } label: {
                    Label(L10n.t("清空日志", "Clear All Logs", lang: lang), systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(logFiles.isEmpty)
            }

            if isLoadingLogs {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else if logFiles.isEmpty {
                Text(L10n.t("暂无诊断日志文件。", "No diagnostic log files found.", lang: lang))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 6) {
                    ForEach(logFiles) { file in
                        logDateRow(file)
                    }
                }
            }
        }
    }

    /// Renders a single expandable dated diagnostic log entry loading tail content on demand.
    private func logDateRow(_ file: DiagnosticLogFile) -> some View {
        let isExpanded = expandedLogPaths.contains(file.path)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                toggleLogExpansion(file)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                    Text(file.date)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text("\(file.entryCount) \(L10n.t("条", "entries", lang: lang))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                    Spacer()
                    Text(ByteFormatting.formatBytes(file.size))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                if let loaded = loadedLogContents[file.path] {
                    ScrollView {
                        Text(loaded.content.isEmpty ? L10n.t("（空日志文件）", "(Empty log file)", lang: lang) : loaded.content)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.9))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(maxHeight: 160)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                    )
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .padding(10)
                }
            }
        }
    }

    // MARK: - Shared Subviews & Helpers

    /// Reusable toggle row with title, descriptive subtitle, and macOS switch control.
    private func settingsToggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    /// Renders preset buttons and custom numeric input + unit selector for one transfer direction.
    private func rateLimitBlock(
        title: String,
        icon: String,
        tint: Color,
        currentBytesPerSec: Int64,
        customText: Binding<String>,
        unit: Binding<RateLimitUnit>,
        onApply: @escaping (Int64) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                Spacer()
                Text(ByteFormatting.formatSpeed(currentBytesPerSec, zeroLabel: L10n.t("不限速", "Unlimited", lang: lang)))
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(currentBytesPerSec > 0 ? .primary : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule().fill(currentBytesPerSec > 0 ? tint.opacity(0.14) : Color.primary.opacity(0.06))
                    )
            }

            HStack(spacing: 6) {
                ForEach(RateLimitConfig.presets, id: \.bytesPerSec) { preset in
                    let isSelected = currentBytesPerSec == preset.bytesPerSec
                    Button(preset.bytesPerSec == 0 ? L10n.t("不限速", "Unlimited", lang: lang) : preset.label) {
                        onApply(preset.bytesPerSec)
                        syncRateLimitFields()
                    }
                    .buttonStyle(.bordered)
                    .tint(isSelected ? tint : nil)
                    .controlSize(.small)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                LabeledInputField(
                    "",
                    placeholder: L10n.t("自定义数值（0 或留空表示不限速）", "Custom value (0 or empty = Unlimited)", lang: lang),
                    text: customText,
                    isMonospaced: true
                ) {
                    onApply(parseCustomSpeed(text: customText.wrappedValue, unit: unit.wrappedValue))
                }

                BorderedMenuSelector(title: unit.wrappedValue.rawValue) {
                    ForEach(RateLimitUnit.allCases) { option in
                        Button(option.rawValue) {
                            unit.wrappedValue = option
                        }
                    }
                }
                .frame(width: 88)

                FormAccessoryButton(L10n.t("应用", "Apply", lang: lang)) {
                    onApply(parseCustomSpeed(text: customText.wrappedValue, unit: unit.wrappedValue))
                }
            }
        }
    }

    /// Presents an `NSOpenPanel` configured to choose a single directory.
    private func pickFolder(initialPath: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        if !initialPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: (initialPath as NSString).expandingTildeInPath)
        }
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    /// Presents an `NSOpenPanel` filtered to `/Applications` for picking a `.app` bundle.
    private func pickApplicationBundle() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            newAssocAppPath = url.path
            newAssocAppName = url.deletingPathExtension().lastPathComponent
        }
    }

    /// Appends or replaces a normalized `FileAssociation` in `AppStore.fileAssociations`.
    private func addFileAssociation() {
        let ext = FileAssociation.normalizeExtension(newAssocExtension)
        guard !ext.isEmpty, !newAssocAppPath.isEmpty else { return }
        let appName = newAssocAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = appName.isEmpty ? URL(fileURLWithPath: newAssocAppPath).deletingPathExtension().lastPathComponent : appName
        store.fileAssociations.removeAll { $0.fileExtension == ext }
        store.fileAssociations.append(FileAssociation(fileExtension: ext, appPath: newAssocAppPath, appName: resolvedName))
        store.persistState()
        newAssocExtension = ""
        newAssocAppPath = ""
        newAssocAppName = ""
    }

    /// Synchronizes custom rate-limit text inputs with `TransferStore.rateLimit`.
    private func syncRateLimitFields() {
        configureField(bytesPerSec: store.transferStore.rateLimit.uploadBytesPerSec, text: &uploadValueText, unit: &uploadUnit)
        configureField(bytesPerSec: store.transferStore.rateLimit.downloadBytesPerSec, text: &downloadValueText, unit: &downloadUnit)
    }

    /// Formats a byte-per-second limit into a text value and unit.
    private func configureField(bytesPerSec: Int64, text: inout String, unit: inout RateLimitUnit) {
        if bytesPerSec <= 0 {
            text = ""
            unit = .mbps
        } else if bytesPerSec >= 1024 * 1024 && bytesPerSec % (1024 * 1024) == 0 {
            text = "\(bytesPerSec / (1024 * 1024))"
            unit = .mbps
        } else {
            text = "\(max(1, bytesPerSec / 1024))"
            unit = .kbps
        }
    }

    /// Parses user-entered custom speed text and unit into bytes per second.
    private func parseCustomSpeed(text: String, unit: RateLimitUnit) -> Int64 {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let value = Double(cleaned), value > 0 else {
            return 0
        }
        return Int64((value * Double(unit.multiplier)).rounded())
    }

    /// Applies updated rate limits immediately to the core engine and persists preferences.
    private func applyRateLimits(upload: Int64, download: Int64) {
        Task {
            await store.transferStore.updateRateLimit(
                uploadBytesPerSec: upload,
                downloadBytesPerSec: download,
                using: store.coreClient
            )
            store.persistState()
        }
    }

    /// Adds a trimmed ignore pattern to `AppStore.diffIgnorePatterns` and persists preferences.
    private func addIgnorePattern() {
        let trimmed = newIgnorePattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !store.diffIgnorePatterns.contains(trimmed) {
            store.diffIgnorePatterns.append(trimmed)
            store.persistState()
        }
        newIgnorePattern = ""
    }

    /// Reloads the list of dated diagnostic log files from `coreClient`.
    private func reloadDiagnosticLogs() async {
        isLoadingLogs = true
        logFiles = await store.listDiagnosticLogs()
        isLoadingLogs = false
    }

    /// Expands or collapses a dated diagnostic log row, loading its contents lazily via `system.readLog`.
    private func toggleLogExpansion(_ file: DiagnosticLogFile) {
        if expandedLogPaths.contains(file.path) {
            expandedLogPaths.remove(file.path)
        } else {
            expandedLogPaths.insert(file.path)
            if loadedLogContents[file.path] == nil {
                Task {
                    if let result = await store.readDiagnosticLog(path: file.path) {
                        loadedLogContents[file.path] = result
                    }
                }
            }
        }
    }
}
