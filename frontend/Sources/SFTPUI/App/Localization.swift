import Foundation

/// Live bilingual localization helper supporting instant `zh-Hans` and `en` UI switching without restart.
public enum L10n {
    /// Returns the localized string for `language`, picking Simplified Chinese or English.
    public static func t(_ zh: String, _ en: String, lang: AppLanguage) -> String {
        switch lang {
        case .zhHans: return zh
        case .en: return en
        }
    }

    /// Returns a localized display title for an `AppTheme`.
    public static func themeName(_ theme: AppTheme, lang: AppLanguage) -> String {
        switch theme {
        case .system: return t("跟随系统", "System", lang: lang)
        case .light: return t("浅色", "Light", lang: lang)
        case .dark: return t("深色", "Dark", lang: lang)
        }
    }

    /// Returns a localized display title for a `RemoteDoubleClickAction`.
    public static func doubleClickActionName(_ action: RemoteDoubleClickAction, lang: AppLanguage) -> String {
        switch action {
        case .open: return t("本机打开", "Open Locally", lang: lang)
        case .download: return t("下载到本地栏", "Download to Local", lang: lang)
        case .ask: return t("每次询问", "Ask Each Time", lang: lang)
        }
    }

    /// Returns a localized title and description for each customizable `ShortcutActionID`.
    public static func shortcutTitle(_ action: ShortcutActionID, lang: AppLanguage) -> String {
        switch action {
        case .newTab: return t("新建工作区标签页", "New Workspace Tab", lang: lang)
        case .closeTab: return t("关闭当前标签页", "Close Active Tab", lang: lang)
        case .prevTab: return t("切换到上一个标签页", "Previous Tab", lang: lang)
        case .nextTab: return t("切换到下一个标签页", "Next Tab", lang: lang)
        case .refresh: return t("刷新当前双栏", "Refresh Active Panes", lang: lang)
        case .focusAddress: return t("编辑当前栏地址栏", "Focus Address Bar", lang: lang)
        case .newFolder: return t("新建文件夹", "New Folder", lang: lang)
        case .openFile: return t("本机应用打开选中文件", "Open Selected File", lang: lang)
        case .toggleHidden: return t("切换显示/隐藏文件", "Toggle Hidden Files", lang: lang)
        case .selectAll: return t("全选当前栏文件", "Select All Items", lang: lang)
        case .deleteSelected: return t("删除选中项", "Delete Selected Items", lang: lang)
        case .openSettings: return t("打开设置", "Open Settings", lang: lang)
        }
    }

    /// Returns a localized keep-alive interval label for SSH pool idle duration.
    public static func keepAliveLabel(_ seconds: Int, lang: AppLanguage) -> String {
        switch seconds {
        case 0: return t("不保留（关闭即断开）", "Disabled (Disconnect Immediately)", lang: lang)
        case 60: return t("1 分钟", "1 minute", lang: lang)
        case 300: return t("5 分钟", "5 minutes", lang: lang)
        case 900: return t("15 分钟", "15 minutes", lang: lang)
        case 1800: return t("30 分钟", "30 minutes", lang: lang)
        default: return t("\(seconds) 秒", "\(seconds)s", lang: lang)
        }
    }
}
