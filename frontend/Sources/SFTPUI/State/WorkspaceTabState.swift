import Foundation
import Observation

/// Observable MainActor state for an independent dual-pane workspace tab.
@Observable
@MainActor
public final class WorkspaceTabState: Identifiable {
    public let id: UUID

    // MARK: - Active Pane & Selection Anchors
    public var activePaneSide: PaneSide = .local
    public var localSelectionAnchor: String?
    public var remoteSelectionAnchor: String?

    // MARK: - Local Pane State
    public var localPath: String
    public var localEntries: [FileEntry] = []
    public var localSelection: Set<String> = []
    public var localFilterText: String = ""
    public var localSortColumn: FileSortColumn = .name
    public var localSortAscending: Bool = true
    public var isLoadingLocal: Bool = false
    public var localError: String?

    // MARK: - Remote Connection & Pane State
    public var hostKey: String?
    public var hostDisplayName: String?
    public var resolvedEndpoint: String?
    public var connectionId: String?
    public var connectionState: ConnectionLifecycleState = .disconnected
    public var isConnecting: Bool = false
    public var remotePath: String = "/"
    public var remoteEntries: [FileEntry] = []
    public var remoteSelection: Set<String> = []
    public var remoteFilterText: String = ""
    public var remoteSortColumn: FileSortColumn = .name
    public var remoteSortAscending: Bool = true
    public var isLoadingRemote: Bool = false
    public var remoteError: String?
    public var lastConnectParams: SSHConnectParams?

    // MARK: - Workspace Mode & Diff State
    public var viewMode: WorkspaceViewMode = .browser
    public var diffResult: DiffCompareResult?
    public var diffProgress: DiffProgressEvent?
    public var isScanningDiff: Bool = false
    public var diffSelectedPaths: Set<String> = []
    public var diffActiveFilters: Set<DiffStatus> = [.localOnly, .remoteOnly, .localNewer, .remoteNewer, .sizeMismatch]
    public var diffIncludeSame: Bool = false
    public var diffError: String?
    public var diffScanTask: Task<Void, Never>?

    private let localBrowser = LocalFileBrowser()

    /// Creates a new independent `WorkspaceTabState`.
    public init(
        id: UUID = UUID(),
        localPath: String = NSHomeDirectory(),
        hostKey: String? = nil,
        hostDisplayName: String? = nil,
        remotePath: String = "/"
    ) {
        self.id = id
        self.localPath = localPath
        self.hostKey = hostKey
        self.hostDisplayName = hostDisplayName
        self.remotePath = remotePath
    }

    /// Short title displayed on the tab strip.
    public var tabTitle: String {
        if let hostDisplayName, !hostDisplayName.isEmpty {
            return hostDisplayName
        }
        return URL(fileURLWithPath: localPath).lastPathComponent.isEmpty ? "Local" : URL(fileURLWithPath: localPath).lastPathComponent
    }

    /// Compact subtitle showing local <-> remote folder pairing.
    public var tabSubtitle: String {
        let localLeaf = URL(fileURLWithPath: localPath).lastPathComponent
        let localName = localLeaf.isEmpty ? "/" : localLeaf
        guard connectionId != nil else {
            return "\(localName)  ·  Not connected"
        }
        let remoteLeaf = URL(fileURLWithPath: remotePath).lastPathComponent
        let remoteName = remoteLeaf.isEmpty ? "/" : remoteLeaf
        return "\(localName) <-> \(remoteName)"
    }

    /// Indicates whether this tab currently holds an active remote connection.
    public var isConnected: Bool {
        connectionId != nil && connectionState == .connected
    }

    /// Returns filtered and sorted entries for the local pane.
    public var displayedLocalEntries: [FileEntry] {
        Self.filterAndSort(
            entries: localEntries,
            filter: localFilterText,
            sortColumn: localSortColumn,
            ascending: localSortAscending
        )
    }

    /// Returns filtered and sorted entries for the remote pane.
    public var displayedRemoteEntries: [FileEntry] {
        Self.filterAndSort(
            entries: remoteEntries,
            filter: remoteFilterText,
            sortColumn: remoteSortColumn,
            ascending: remoteSortAscending
        )
    }

    /// Returns diff items filtered by active status chips.
    public var displayedDiffItems: [DiffItem] {
        guard let result = diffResult else { return [] }
        return result.items.filter { diffActiveFilters.contains($0.status) }
    }

    /// Reloads the local pane entries from macOS `FileManager`.
    public func refreshLocal(showHidden: Bool) {
        isLoadingLocal = true
        localError = nil
        do {
            let expanded = localBrowser.expandTilde(localPath)
            localPath = expanded
            localEntries = try localBrowser.listDirectory(at: expanded, showHidden: showHidden)
            let validPaths = Set(localEntries.map(\.path))
            localSelection = localSelection.intersection(validPaths)
        } catch {
            localError = error.localizedDescription
        }
        isLoadingLocal = false
    }

    /// Navigates the local pane to a new directory path.
    public func navigateLocal(to path: String, showHidden: Bool) {
        localPath = localBrowser.expandTilde(path)
        localSelection.removeAll()
        localSelectionAnchor = nil
        refreshLocal(showHidden: showHidden)
    }

    /// Navigates the local pane to its parent directory.
    public func navigateLocalUp(showHidden: Bool) {
        let parent = URL(fileURLWithPath: localPath).deletingLastPathComponent().path
        navigateLocal(to: parent.isEmpty ? "/" : parent, showHidden: showHidden)
    }

    /// Reloads the remote pane listing via `sftp.list`.
    public func refreshRemote(using client: any CoreClientProtocol, showHidden: Bool) async {
        guard let connectionId else {
            remoteEntries = []
            return
        }
        isLoadingRemote = true
        remoteError = nil
        do {
            let result = try await client.listRemote(
                connectionId: connectionId,
                path: remotePath,
                showHidden: showHidden
            )
            remotePath = result.path
            remoteEntries = result.entries
            let validPaths = Set(remoteEntries.map(\.path))
            remoteSelection = remoteSelection.intersection(validPaths)
        } catch {
            remoteError = error.localizedDescription
        }
        isLoadingRemote = false
    }

    /// Navigates the remote pane to a new POSIX directory path.
    public func navigateRemote(to path: String, using client: any CoreClientProtocol, showHidden: Bool) async {
        remotePath = Self.normalizeRemotePath(path)
        remoteSelection.removeAll()
        remoteSelectionAnchor = nil
        await refreshRemote(using: client, showHidden: showHidden)
    }

    /// Navigates the remote pane to its parent POSIX directory.
    public func navigateRemoteUp(using client: any CoreClientProtocol, showHidden: Bool) async {
        let normalized = Self.normalizeRemotePath(remotePath)
        guard normalized != "/" else { return }
        let parent = (normalized as NSString).deletingLastPathComponent
        await navigateRemote(to: parent.isEmpty ? "/" : parent, using: client, showHidden: showHidden)
    }

    /// Applies single-click, Command/Control toggle, or Shift range selection on a pane.
    public func selectEntry(
        _ entry: FileEntry,
        side: PaneSide,
        toggle: Bool,
        extendRange: Bool
    ) {
        activePaneSide = side
        let ordered = side == .local ? displayedLocalEntries : displayedRemoteEntries
        var selection = side == .local ? localSelection : remoteSelection
        var anchor = side == .local ? localSelectionAnchor : remoteSelectionAnchor

        if extendRange, let targetIdx = ordered.firstIndex(where: { $0.path == entry.path }) {
            let anchorPath = anchor ?? selection.first
            let startIdx = anchorPath.flatMap { path in ordered.firstIndex(where: { $0.path == path }) } ?? targetIdx
            let lower = min(startIdx, targetIdx)
            let upper = max(startIdx, targetIdx)
            let rangePaths = Set(ordered[lower...upper].map(\.path))
            if toggle {
                selection.formUnion(rangePaths)
            } else {
                selection = rangePaths
            }
            if anchor == nil {
                anchor = ordered[startIdx].path
            }
        } else if toggle {
            if selection.contains(entry.path) {
                selection.remove(entry.path)
            } else {
                selection.insert(entry.path)
            }
            anchor = entry.path
        } else {
            selection = [entry.path]
            anchor = entry.path
        }

        if side == .local {
            localSelection = selection
            localSelectionAnchor = anchor
        } else {
            remoteSelection = selection
            remoteSelectionAnchor = anchor
        }
    }

    /// Selects all currently displayed entries on the specified pane side.
    public func selectAll(side: PaneSide) {
        activePaneSide = side
        if side == .local {
            localSelection = Set(displayedLocalEntries.map(\.path))
            localSelectionAnchor = displayedLocalEntries.first?.path
        } else {
            remoteSelection = Set(displayedRemoteEntries.map(\.path))
            remoteSelectionAnchor = displayedRemoteEntries.first?.path
        }
    }

    /// Cancels any active diff scan task for this tab.
    public func cancelDiffScan() {
        diffScanTask?.cancel()
        diffScanTask = nil
        isScanningDiff = false
    }

    /// Toggles sort direction or changes the active sort column for a pane.
    public func toggleSort(column: FileSortColumn, side: PaneSide) {
        switch side {
        case .local:
            if localSortColumn == column {
                localSortAscending.toggle()
            } else {
                localSortColumn = column
                localSortAscending = true
            }
        case .remote:
            if remoteSortColumn == column {
                remoteSortAscending.toggle()
            } else {
                remoteSortColumn = column
                remoteSortAscending = true
            }
        }
    }

    /// Normalizes a POSIX remote path string.
    public static func normalizeRemotePath(_ path: String) -> String {
        var cleaned = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { return "/" }
        if !cleaned.hasPrefix("/") { cleaned = "/\(cleaned)" }
        while cleaned.contains("//") {
            cleaned = cleaned.replacingOccurrences(of: "//", with: "/")
        }
        if cleaned.count > 1 && cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }
        return cleaned
    }

    /// Filters and sorts file entries with directories always grouped before files.
    public static func filterAndSort(
        entries: [FileEntry],
        filter: String,
        sortColumn: FileSortColumn,
        ascending: Bool
    ) -> [FileEntry] {
        let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty
            ? entries
            : entries.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }

        return filtered.sorted { lhs, rhs in
            if lhs.isDir != rhs.isDir {
                return lhs.isDir && !rhs.isDir
            }
            let ordered: ComparisonResult
            switch sortColumn {
            case .name:
                ordered = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                if lhs.size == rhs.size {
                    ordered = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    ordered = lhs.size < rhs.size ? .orderedAscending : .orderedDescending
                }
            case .modTime:
                if lhs.modTime == rhs.modTime {
                    ordered = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    ordered = lhs.modTime < rhs.modTime ? .orderedAscending : .orderedDescending
                }
            case .permissions:
                if lhs.modeString == rhs.modeString {
                    ordered = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    ordered = lhs.modeString.compare(rhs.modeString)
                }
            }
            return ascending ? (ordered == .orderedAscending) : (ordered == .orderedDescending)
        }
    }
}
