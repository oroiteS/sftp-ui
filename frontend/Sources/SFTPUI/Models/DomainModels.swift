import AppKit
import Carbon.HIToolbox
import Foundation
import SwiftUI

/// User-configured SSH host persisted without sensitive credentials (secrets live in Keychain).
public struct SavedHost: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var sshConfigAlias: String
    public var hostName: String
    public var port: Int
    public var user: String
    public var authType: SSHAuthType
    public var keyPath: String
    public var proxyJump: String
    public var defaultLocalPath: String
    public var defaultRemotePath: String
    public var notes: String

    /// Creates a `SavedHost` configuration.
    public init(
        id: UUID = UUID(),
        name: String,
        sshConfigAlias: String = "",
        hostName: String = "",
        port: Int = 22,
        user: String = NSUserName(),
        authType: SSHAuthType = .auto,
        keyPath: String = "",
        proxyJump: String = "",
        defaultLocalPath: String = "",
        defaultRemotePath: String = "",
        notes: String = ""
    ) {
        self.id = id
        self.name = name
        self.sshConfigAlias = sshConfigAlias
        self.hostName = hostName
        self.port = port
        self.user = user
        self.authType = authType
        self.keyPath = keyPath
        self.proxyJump = proxyJump
        self.defaultLocalPath = defaultLocalPath
        self.defaultRemotePath = defaultRemotePath
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, sshConfigAlias, hostName, port, user, authType, keyPath, proxyJump, defaultLocalPath, defaultRemotePath, notes
    }

    /// Decodes a `SavedHost` while remaining backward-compatible with persisted files lacking `sshConfigAlias`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.sshConfigAlias = try container.decodeIfPresent(String.self, forKey: .sshConfigAlias) ?? ""
        self.hostName = try container.decodeIfPresent(String.self, forKey: .hostName) ?? ""
        self.port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 22
        self.user = try container.decodeIfPresent(String.self, forKey: .user) ?? ""
        self.authType = try container.decodeIfPresent(SSHAuthType.self, forKey: .authType) ?? .auto
        self.keyPath = try container.decodeIfPresent(String.self, forKey: .keyPath) ?? ""
        self.proxyJump = try container.decodeIfPresent(String.self, forKey: .proxyJump) ?? ""
        self.defaultLocalPath = try container.decodeIfPresent(String.self, forKey: .defaultLocalPath) ?? ""
        self.defaultRemotePath = try container.decodeIfPresent(String.self, forKey: .defaultRemotePath) ?? ""
        self.notes = try container.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    /// Stable host key used in `ssh.connect`, Keychain storage, and remote bookmarks.
    public var hostKey: String {
        "saved:\(id.uuidString)"
    }

    /// Formatted endpoint summary without locale thousands separators on port numbers.
    public var formattedEndpoint: String {
        if !sshConfigAlias.isEmpty && hostName.isEmpty {
            return "~/.ssh/config alias: \(sshConfigAlias)"
        }
        let userPrefix = user.isEmpty ? "" : "\(user)@"
        let endpoint = "\(userPrefix)\(hostName):\(String(port))"
        if !sshConfigAlias.isEmpty {
            return "\(sshConfigAlias) · \(endpoint)"
        }
        return endpoint
    }
}

/// Kind of favorite bookmark supported by the sidebar.
public enum BookmarkKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case local = "local"
    case remote = "remote"
    case workspacePair = "workspace_pair"

    /// Identifiable conformance.
    public var id: String { rawValue }

    /// Display label for UI pickers.
    public var displayName: String {
        switch self {
        case .local: return "Local Path"
        case .remote: return "Remote Path"
        case .workspacePair: return "Workspace Pair"
        }
    }
}

/// Saved favorite path or paired local+remote workspace shortcut.
public struct Bookmark: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var kind: BookmarkKind
    public var localPath: String?
    public var hostKey: String?
    public var hostDisplayName: String?
    public var remotePath: String?
    public var sortOrder: Int

    /// Creates a `Bookmark`.
    public init(
        id: UUID = UUID(),
        name: String,
        kind: BookmarkKind,
        localPath: String? = nil,
        hostKey: String? = nil,
        hostDisplayName: String? = nil,
        remotePath: String? = nil,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.localPath = localPath
        self.hostKey = hostKey
        self.hostDisplayName = hostDisplayName
        self.remotePath = remotePath
        self.sortOrder = sortOrder
    }
}

/// Global upload and download bandwidth limits (`0` means unlimited).
public struct RateLimitConfig: Codable, Sendable, Equatable {
    public var uploadBytesPerSec: Int64
    public var downloadBytesPerSec: Int64

    /// Creates a `RateLimitConfig`.
    public init(uploadBytesPerSec: Int64 = 0, downloadBytesPerSec: Int64 = 0) {
        self.uploadBytesPerSec = max(0, uploadBytesPerSec)
        self.downloadBytesPerSec = max(0, downloadBytesPerSec)
    }

    /// Returns whether either upload or download rate limiting is active.
    public var isLimited: Bool {
        uploadBytesPerSec > 0 || downloadBytesPerSec > 0
    }

    /// Converts to the protocol payload for `transfer.setRateLimit`.
    public var protocolPayload: TransferRateLimitPayload {
        TransferRateLimitPayload(
            uploadBytesPerSec: uploadBytesPerSec,
            downloadBytesPerSec: downloadBytesPerSec
        )
    }

    /// Common speed presets in bytes per second.
    public static let presets: [(label: String, bytesPerSec: Int64)] = [
        ("Unlimited", 0),
        ("256 KB/s", 256 * 1024),
        ("1 MB/s", 1024 * 1024),
        ("5 MB/s", 5 * 1024 * 1024),
        ("20 MB/s", 20 * 1024 * 1024),
        ("50 MB/s", 50 * 1024 * 1024)
    ]
}

/// Immutable descriptor for a workspace tab snapshot.
public struct WorkspaceTab: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var localPath: String
    public var hostKey: String?
    public var hostDisplayName: String?
    public var remotePath: String

    /// Creates a `WorkspaceTab` metadata descriptor.
    public init(
        id: UUID = UUID(),
        title: String = "Local",
        localPath: String = NSHomeDirectory(),
        hostKey: String? = nil,
        hostDisplayName: String? = nil,
        remotePath: String = "/"
    ) {
        self.id = id
        self.title = title
        self.localPath = localPath
        self.hostKey = hostKey
        self.hostDisplayName = hostDisplayName
        self.remotePath = remotePath
    }
}

/// Active mode inside a workspace tab.
public enum WorkspaceViewMode: String, Sendable, Equatable {
    case browser
    case diff
}

/// Side identifier for dual-pane operations.
public enum PaneSide: String, Codable, Sendable {
    case local
    case remote
}

/// Sort column choices for file panes.
public enum FileSortColumn: String, Sendable, CaseIterable {
    case name
    case size
    case modTime
    case permissions
}

// MARK: - Settings Domain Models

/// Supported interface display languages.
public enum AppLanguage: String, Codable, Sendable, CaseIterable, Identifiable {
    case zhHans = "zh-Hans"
    case en = "en"

    /// Identifiable conformance.
    public var id: String { rawValue }

    /// Native display name shown in the language selector.
    public var displayName: String {
        switch self {
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }
}

/// Application color theme preference.
public enum AppTheme: String, Codable, Sendable, CaseIterable, Identifiable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    /// Identifiable conformance.
    public var id: String { rawValue }

    /// Converts to SwiftUI's optional `ColorScheme` (`nil` follows macOS system setting).
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Action performed when double-clicking a remote file (folders always open).
public enum RemoteDoubleClickAction: String, Codable, Sendable, CaseIterable, Identifiable {
    case open = "open"
    case download = "download"
    case ask = "ask"

    /// Identifiable conformance.
    public var id: String { rawValue }
}

/// Record of a recently connected host displayed optionally at the top of the sidebar (max 5).
public struct RecentHostEntry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var hostKey: String
    public var displayName: String
    public var endpoint: String
    public var lastConnectedAt: Int64

    /// Identifiable conformance using `hostKey`.
    public var id: String { hostKey }

    /// Creates a `RecentHostEntry`.
    public init(hostKey: String, displayName: String, endpoint: String, lastConnectedAt: Int64 = Int64(Date().timeIntervalSince1970)) {
        self.hostKey = hostKey
        self.displayName = displayName
        self.endpoint = endpoint
        self.lastConnectedAt = lastConnectedAt
    }
}

/// Custom mapping from a lowercase file extension (e.g. `.yaml`) to a local macOS `.app` bundle.
public struct FileAssociation: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var fileExtension: String
    public var appPath: String
    public var appName: String

    /// Creates a `FileAssociation` with a normalized leading-dot lowercase extension.
    public init(id: UUID = UUID(), fileExtension: String, appPath: String, appName: String) {
        self.id = id
        self.fileExtension = Self.normalizeExtension(fileExtension)
        self.appPath = appPath
        self.appName = appName
    }

    /// Normalizes a user-supplied extension string to lowercase with a single leading dot (e.g. `YAML` -> `.yaml`).
    public static func normalizeExtension(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stripped = trimmed.drop(while: { $0 == "." })
        guard !stripped.isEmpty else { return "" }
        return ".\(stripped)"
    }

    /// Returns whether this association matches a given file name or path.
    public func matches(fileNameOrPath: String) -> Bool {
        let normalized = Self.normalizeExtension(fileExtension)
        guard !normalized.isEmpty else { return false }
        let lower = URL(fileURLWithPath: fileNameOrPath).lastPathComponent.lowercased()
        return lower.hasSuffix(normalized)
    }
}

/// Persistable keyboard shortcut binding (key code, display string, and modifier flags).
public struct ShortcutBinding: Codable, Sendable, Equatable, Hashable {
    public var keyCode: UInt16
    public var keyDisplay: String
    public var command: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool

    /// Creates a `ShortcutBinding`.
    public init(
        keyCode: UInt16,
        keyDisplay: String,
        command: Bool = false,
        shift: Bool = false,
        option: Bool = false,
        control: Bool = false
    ) {
        self.keyCode = keyCode
        self.keyDisplay = keyDisplay
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    /// Renders a standard macOS glyph representation such as `⌘T`, `⌘⇧N`, or `⌃\``.
    public var displayString: String {
        var parts: [String] = []
        if control { parts.append("⌃") }
        if option { parts.append("⌥") }
        if shift { parts.append("⇧") }
        if command { parts.append("⌘") }
        parts.append(keyDisplay)
        return parts.joined()
    }

    /// Converts modifier booleans to Carbon `RegisterEventHotKey` modifier bitmask.
    public var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if command { mask |= UInt32(cmdKey) }
        if shift { mask |= UInt32(shiftKey) }
        if option { mask |= UInt32(optionKey) }
        if control { mask |= UInt32(controlKey) }
        return mask
    }

    /// Checks whether a live `NSEvent` matches this shortcut's key code and modifiers.
    @MainActor
    public func matches(event: NSEvent) -> Bool {
        guard event.keyCode == keyCode else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        return flags.contains(.command) == command
            && flags.contains(.shift) == shift
            && flags.contains(.option) == option
            && flags.contains(.control) == control
    }

    /// Builds a `ShortcutBinding` from a live `NSEvent` key press (requires at least one modifier).
    @MainActor
    public static func from(event: NSEvent) -> ShortcutBinding? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !flags.isEmpty else { return nil }
        let display = Self.keyDisplayName(for: event.keyCode, characters: event.charactersIgnoringModifiers)
        guard !display.isEmpty else { return nil }
        return ShortcutBinding(
            keyCode: event.keyCode,
            keyDisplay: display,
            command: flags.contains(.command),
            shift: flags.contains(.shift),
            option: flags.contains(.option),
            control: flags.contains(.control)
        )
    }

    /// Maps hardware macOS virtual key codes to readable key cap labels.
    public static func keyDisplayName(for keyCode: UInt16, characters: String?) -> String {
        switch Int(keyCode) {
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "Space"
        case kVK_Escape: return "⎋"
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Comma: return ","
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        default:
            let cleaned = (characters ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? "" : cleaned.uppercased()
        }
    }

    /// Default system-wide toggle hotkey (`Ctrl+\``).
    public static let defaultGlobalHotkey = ShortcutBinding(
        keyCode: UInt16(kVK_ANSI_Grave),
        keyDisplay: "`",
        control: true
    )
}

/// Customizable in-app shortcut actions listed in `docs/settings.md` Section 2.2.
public enum ShortcutActionID: String, Codable, Sendable, CaseIterable, Identifiable {
    case newTab
    case closeTab
    case prevTab
    case nextTab
    case refresh
    case focusAddress
    case newFolder
    case openFile
    case toggleHidden
    case selectAll
    case deleteSelected
    case openSettings

    /// Identifiable conformance.
    public var id: String { rawValue }

    /// Built-in default key binding for each action.
    public var defaultBinding: ShortcutBinding {
        switch self {
        case .newTab:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_T), keyDisplay: "T", command: true)
        case .closeTab:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_W), keyDisplay: "W", command: true)
        case .prevTab:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_LeftBracket), keyDisplay: "[", command: true, shift: true)
        case .nextTab:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_RightBracket), keyDisplay: "]", command: true, shift: true)
        case .refresh:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_R), keyDisplay: "R", command: true)
        case .focusAddress:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_L), keyDisplay: "L", command: true)
        case .newFolder:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_N), keyDisplay: "N", command: true, shift: true)
        case .openFile:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_O), keyDisplay: "O", command: true)
        case .toggleHidden:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_Period), keyDisplay: ".", command: true, shift: true)
        case .selectAll:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_A), keyDisplay: "A", command: true)
        case .deleteSelected:
            return ShortcutBinding(keyCode: UInt16(kVK_Delete), keyDisplay: "⌫", command: true)
        case .openSettings:
            return ShortcutBinding(keyCode: UInt16(kVK_ANSI_Comma), keyDisplay: ",", command: true)
        }
    }
}

/// Persisted snapshot of an open tab for automatic session restoration across restarts.
public struct SavedTabSnapshot: Codable, Sendable, Equatable, Hashable {
    public var localPath: String
    public var hostKey: String?
    public var hostDisplayName: String?
    public var remotePath: String

    /// Creates a `SavedTabSnapshot`.
    public init(localPath: String, hostKey: String? = nil, hostDisplayName: String? = nil, remotePath: String = "/") {
        self.localPath = localPath
        self.hostKey = hostKey
        self.hostDisplayName = hostDisplayName
        self.remotePath = remotePath
    }
}

/// Root persisted application state written to `~/Library/Application Support/SFTPUI/state.json`.
public struct PersistedAppState: Codable, Sendable, Equatable {
    // Existing core state
    public var savedHosts: [SavedHost]
    public var bookmarks: [Bookmark]
    public var diffIgnorePatterns: [String]
    public var diffMtimeToleranceSec: Int
    public var rateLimit: RateLimitConfig
    public var showHiddenFiles: Bool

    // Appearance settings
    public var appLanguage: AppLanguage
    public var appTheme: AppTheme
    public var uiFontFamily: String
    public var uiFontSize: Double
    public var windowOpacity: Double
    public var useGlassBackground: Bool
    public var showRecentHosts: Bool
    public var selectBeforeConnect: Bool
    public var recentHosts: [RecentHostEntry]

    // Shortcut settings
    public var showTabNumberBadges: Bool
    public var customShortcuts: [String: ShortcutBinding]
    public var globalHotkeyEnabled: Bool
    public var globalHotkey: ShortcutBinding

    // SFTP & Transfer settings
    public var remoteDoubleClickAction: RemoteDoubleClickAction
    public var defaultDownloadDir: String
    public var fileAssociations: [FileAssociation]
    public var compressFolderUpload: Bool
    public var archiveFolderDownload: Bool
    public var maxConcurrentFiles: Int
    public var preventSleepDuringTransfer: Bool
    public var skipUnchangedFiles: Bool
    public var sshKeepAliveIdleSec: Int

    // System & Diagnostics settings
    public var restoreLastSession: Bool
    public var savedSessionTabs: [SavedTabSnapshot]
    public var keepRunningInBackground: Bool
    public var showMenuBarIcon: Bool
    public var customPreviewCacheDir: String
    public var diagnosticsEnabled: Bool
    public var diagnosticsLogDir: String

    /// Default ignore patterns aligned with PRD FR-07.4 and common Python/build environments.
    public static let defaultIgnorePatterns: [String] = [
        ".git",
        "node_modules",
        ".DS_Store",
        "__pycache__",
        ".build",
        ".venv",
        "venv",
        ".pytest_cache",
        ".mypy_cache"
    ]

    /// Creates a persisted application state value with sensible defaults for every setting.
    public init(
        savedHosts: [SavedHost] = [],
        bookmarks: [Bookmark] = [],
        diffIgnorePatterns: [String] = PersistedAppState.defaultIgnorePatterns,
        diffMtimeToleranceSec: Int = 2,
        rateLimit: RateLimitConfig = RateLimitConfig(),
        showHiddenFiles: Bool = false,
        appLanguage: AppLanguage = .zhHans,
        appTheme: AppTheme = .system,
        uiFontFamily: String = "System",
        uiFontSize: Double = 14,
        windowOpacity: Double = 1.0,
        useGlassBackground: Bool = false,
        showRecentHosts: Bool = true,
        selectBeforeConnect: Bool = false,
        recentHosts: [RecentHostEntry] = [],
        showTabNumberBadges: Bool = true,
        customShortcuts: [String: ShortcutBinding] = [:],
        globalHotkeyEnabled: Bool = false,
        globalHotkey: ShortcutBinding = .defaultGlobalHotkey,
        remoteDoubleClickAction: RemoteDoubleClickAction = .open,
        defaultDownloadDir: String = "",
        fileAssociations: [FileAssociation] = [],
        compressFolderUpload: Bool = false,
        archiveFolderDownload: Bool = false,
        maxConcurrentFiles: Int = 4,
        preventSleepDuringTransfer: Bool = false,
        skipUnchangedFiles: Bool = false,
        sshKeepAliveIdleSec: Int = 300,
        restoreLastSession: Bool = true,
        savedSessionTabs: [SavedTabSnapshot] = [],
        keepRunningInBackground: Bool = false,
        showMenuBarIcon: Bool = false,
        customPreviewCacheDir: String = "",
        diagnosticsEnabled: Bool = false,
        diagnosticsLogDir: String = ""
    ) {
        self.savedHosts = savedHosts
        self.bookmarks = bookmarks
        self.diffIgnorePatterns = diffIgnorePatterns
        self.diffMtimeToleranceSec = diffMtimeToleranceSec
        self.rateLimit = rateLimit
        self.showHiddenFiles = showHiddenFiles
        self.appLanguage = appLanguage
        self.appTheme = appTheme
        self.uiFontFamily = uiFontFamily
        self.uiFontSize = uiFontSize
        self.windowOpacity = windowOpacity
        self.useGlassBackground = useGlassBackground
        self.showRecentHosts = showRecentHosts
        self.selectBeforeConnect = selectBeforeConnect
        self.recentHosts = recentHosts
        self.showTabNumberBadges = showTabNumberBadges
        self.customShortcuts = customShortcuts
        self.globalHotkeyEnabled = globalHotkeyEnabled
        self.globalHotkey = globalHotkey
        self.remoteDoubleClickAction = remoteDoubleClickAction
        self.defaultDownloadDir = defaultDownloadDir
        self.fileAssociations = fileAssociations
        self.compressFolderUpload = compressFolderUpload
        self.archiveFolderDownload = archiveFolderDownload
        self.maxConcurrentFiles = maxConcurrentFiles
        self.preventSleepDuringTransfer = preventSleepDuringTransfer
        self.skipUnchangedFiles = skipUnchangedFiles
        self.sshKeepAliveIdleSec = sshKeepAliveIdleSec
        self.restoreLastSession = restoreLastSession
        self.savedSessionTabs = savedSessionTabs
        self.keepRunningInBackground = keepRunningInBackground
        self.showMenuBarIcon = showMenuBarIcon
        self.customPreviewCacheDir = customPreviewCacheDir
        self.diagnosticsEnabled = diagnosticsEnabled
        self.diagnosticsLogDir = diagnosticsLogDir
    }

    private enum CodingKeys: String, CodingKey {
        case savedHosts, bookmarks, diffIgnorePatterns, diffMtimeToleranceSec, rateLimit, showHiddenFiles
        case appLanguage, appTheme, uiFontFamily, uiFontSize, windowOpacity, useGlassBackground
        case showRecentHosts, selectBeforeConnect, recentHosts
        case showTabNumberBadges, customShortcuts, globalHotkeyEnabled, globalHotkey
        case remoteDoubleClickAction, defaultDownloadDir, fileAssociations
        case compressFolderUpload, archiveFolderDownload, maxConcurrentFiles, skipUnchangedFiles, preventSleepDuringTransfer, sshKeepAliveIdleSec
        case restoreLastSession, savedSessionTabs, keepRunningInBackground, showMenuBarIcon
        case customPreviewCacheDir, diagnosticsEnabled, diagnosticsLogDir
    }

    /// Decodes `PersistedAppState` with backward-compatible `decodeIfPresent` defaults for seamless upgrades.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.savedHosts = try c.decodeIfPresent([SavedHost].self, forKey: .savedHosts) ?? []
        self.bookmarks = try c.decodeIfPresent([Bookmark].self, forKey: .bookmarks) ?? []
        self.diffIgnorePatterns = try c.decodeIfPresent([String].self, forKey: .diffIgnorePatterns) ?? PersistedAppState.defaultIgnorePatterns
        self.diffMtimeToleranceSec = try c.decodeIfPresent(Int.self, forKey: .diffMtimeToleranceSec) ?? 2
        self.rateLimit = try c.decodeIfPresent(RateLimitConfig.self, forKey: .rateLimit) ?? RateLimitConfig()
        self.showHiddenFiles = try c.decodeIfPresent(Bool.self, forKey: .showHiddenFiles) ?? false

        self.appLanguage = try c.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .zhHans
        self.appTheme = try c.decodeIfPresent(AppTheme.self, forKey: .appTheme) ?? .system
        self.uiFontFamily = try c.decodeIfPresent(String.self, forKey: .uiFontFamily) ?? "System"
        self.uiFontSize = max(12, min(18, try c.decodeIfPresent(Double.self, forKey: .uiFontSize) ?? 14))
        self.windowOpacity = max(0.70, min(1.0, try c.decodeIfPresent(Double.self, forKey: .windowOpacity) ?? 1.0))
        self.useGlassBackground = try c.decodeIfPresent(Bool.self, forKey: .useGlassBackground) ?? false
        self.showRecentHosts = try c.decodeIfPresent(Bool.self, forKey: .showRecentHosts) ?? true
        self.selectBeforeConnect = try c.decodeIfPresent(Bool.self, forKey: .selectBeforeConnect) ?? false
        self.recentHosts = try c.decodeIfPresent([RecentHostEntry].self, forKey: .recentHosts) ?? []

        self.showTabNumberBadges = try c.decodeIfPresent(Bool.self, forKey: .showTabNumberBadges) ?? true
        self.customShortcuts = try c.decodeIfPresent([String: ShortcutBinding].self, forKey: .customShortcuts) ?? [:]
        self.globalHotkeyEnabled = try c.decodeIfPresent(Bool.self, forKey: .globalHotkeyEnabled) ?? false
        self.globalHotkey = try c.decodeIfPresent(ShortcutBinding.self, forKey: .globalHotkey) ?? .defaultGlobalHotkey

        self.remoteDoubleClickAction = try c.decodeIfPresent(RemoteDoubleClickAction.self, forKey: .remoteDoubleClickAction) ?? .open
        self.defaultDownloadDir = try c.decodeIfPresent(String.self, forKey: .defaultDownloadDir) ?? ""
        self.fileAssociations = try c.decodeIfPresent([FileAssociation].self, forKey: .fileAssociations) ?? []
        self.compressFolderUpload = try c.decodeIfPresent(Bool.self, forKey: .compressFolderUpload) ?? false
        self.archiveFolderDownload = try c.decodeIfPresent(Bool.self, forKey: .archiveFolderDownload) ?? false
        self.maxConcurrentFiles = max(1, min(12, try c.decodeIfPresent(Int.self, forKey: .maxConcurrentFiles) ?? 4))
        self.preventSleepDuringTransfer = try c.decodeIfPresent(Bool.self, forKey: .preventSleepDuringTransfer) ?? false
        self.skipUnchangedFiles = try c.decodeIfPresent(Bool.self, forKey: .skipUnchangedFiles) ?? false
        self.sshKeepAliveIdleSec = max(0, min(3600, try c.decodeIfPresent(Int.self, forKey: .sshKeepAliveIdleSec) ?? 300))

        self.restoreLastSession = try c.decodeIfPresent(Bool.self, forKey: .restoreLastSession) ?? true
        self.savedSessionTabs = try c.decodeIfPresent([SavedTabSnapshot].self, forKey: .savedSessionTabs) ?? []
        self.keepRunningInBackground = try c.decodeIfPresent(Bool.self, forKey: .keepRunningInBackground) ?? false
        self.showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? false
        self.customPreviewCacheDir = try c.decodeIfPresent(String.self, forKey: .customPreviewCacheDir) ?? ""
        self.diagnosticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .diagnosticsEnabled) ?? false
        self.diagnosticsLogDir = try c.decodeIfPresent(String.self, forKey: .diagnosticsLogDir) ?? ""
    }
}
