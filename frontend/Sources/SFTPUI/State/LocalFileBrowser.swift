import AppKit
import Foundation

/// Helper encapsulating macOS local filesystem operations via `FileManager` and `NSWorkspace`.
public struct LocalFileBrowser: Sendable {
    /// Creates a `LocalFileBrowser` instance.
    public init() {}

    /// Lists entries inside a local macOS directory, optionally including hidden dot-files.
    public func listDirectory(at path: String, showHidden: Bool) throws -> [FileEntry] {
        let fm = FileManager.default
        let expanded = expandTilde(path)
        let dirURL = URL(fileURLWithPath: expanded, isDirectory: true)
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        let urls = try fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: keys, options: options)

        var entries: [FileEntry] = []
        entries.reserveCapacity(urls.count)
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let isSymlink = values?.isSymbolicLink ?? false
            var isDir = values?.isDirectory ?? false
            var linkTarget: String?
            if isSymlink {
                linkTarget = try? fm.destinationOfSymbolicLink(atPath: url.path)
                var targetIsDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &targetIsDir) {
                    isDir = targetIsDir.boolValue
                }
            }
            let size = Int64(values?.fileSize ?? (attrs?[.size] as? Int ?? 0))
            let modDate = values?.contentModificationDate ?? (attrs?[.modificationDate] as? Date ?? Date.distantPast)
            let rawPosix = (attrs?[.posixPermissions] as? NSNumber)?.uint32Value ?? (isDir ? 0o755 : 0o644)
            let mode = rawPosix & 0o7777

            entries.append(
                FileEntry(
                    name: url.lastPathComponent,
                    path: url.path,
                    isDir: isDir,
                    isSymlink: isSymlink,
                    linkTarget: linkTarget,
                    size: isDir ? 0 : size,
                    modTime: Int64(modDate.timeIntervalSince1970),
                    mode: mode,
                    modeString: Self.formatModeString(mode: mode, isDir: isDir, isSymlink: isSymlink)
                )
            )
        }
        return entries
    }

    /// Creates a new local directory at `path`.
    public func createDirectory(at path: String) throws {
        try FileManager.default.createDirectory(atPath: expandTilde(path), withIntermediateDirectories: true)
    }

    /// Creates a new empty local file at `path`.
    public func createEmptyFile(at path: String) throws {
        let expanded = expandTilde(path)
        if FileManager.default.fileExists(atPath: expanded) {
            throw CoreError(
                code: -32008,
                message: "File already exists at \(expanded)",
                data: CoreErrorData(errorKey: CoreErrorKey.alreadyExists.rawValue, path: expanded)
            )
        }
        let created = FileManager.default.createFile(atPath: expanded, contents: Data())
        if !created {
            throw CoreError.internalError("Could not create local file at \(expanded)")
        }
    }

    /// Renames or moves a local file or directory.
    public func renameItem(from oldPath: String, to newPath: String) throws {
        try FileManager.default.moveItem(atPath: expandTilde(oldPath), toPath: expandTilde(newPath))
    }

    /// Deletes one or more local files or directories recursively.
    public func deleteItems(at paths: [String]) throws {
        let fm = FileManager.default
        for path in paths {
            try fm.removeItem(atPath: expandTilde(path))
        }
    }

    /// Reveals a local file or directory in macOS Finder.
    @MainActor
    public func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: expandTilde(path))
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Opens a local file with its default macOS application.
    @MainActor
    public func openWithDefaultApp(path: String) {
        let url = URL(fileURLWithPath: expandTilde(path))
        NSWorkspace.shared.open(url)
    }

    /// Expands a leading `~` into the user's home directory path.
    public func expandTilde(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return NSHomeDirectory() }
        return (trimmed as NSString).expandingTildeInPath
    }

    /// Formats a POSIX permission bitmask into a 10-character display string.
    public static func formatModeString(mode: UInt32, isDir: Bool, isSymlink: Bool) -> String {
        let prefix: String
        if isSymlink {
            prefix = "l"
        } else if isDir {
            prefix = "d"
        } else {
            prefix = "-"
        }
        let bits: [(UInt32, String)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x")
        ]
        return prefix + bits.map { (mode & $0.0) != 0 ? $0.1 : "-" }.joined()
    }
}
