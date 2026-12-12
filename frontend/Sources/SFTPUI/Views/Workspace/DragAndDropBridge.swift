import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Snapshot of the selection at the start of a pane drag.
public struct PaneDragPayload: Sendable {
    public var sourceTabId: UUID
    public var sourceSide: PaneSide
    public var entries: [FileEntry]

    /// Creates a `PaneDragPayload`.
    public init(sourceTabId: UUID, sourceSide: PaneSide, entries: [FileEntry]) {
        self.sourceTabId = sourceTabId
        self.sourceSide = sourceSide
        self.entries = entries
    }

    /// Only AppKit reads this private type; no exported document type or plain text is needed.
    public static let tokenPrefix = "sftpui-drag:"
    public static let pasteboardType = NSPasteboard.PasteboardType("com.sftpui.pane-drag")
}

/// Thread-safe in-memory registry mapping lightweight drag tokens to full `PaneDragPayload` objects.
@MainActor
public final class InAppDragRegistry {
    public static let shared = InAppDragRegistry()
    private var payloads: [String: PaneDragPayload] = [:]

    /// Creates the drag registry.
    private init() {}

    /// Registers a drag payload and returns a `sftpui-drag:<uuid>` token string.
    public func register(_ payload: PaneDragPayload) -> String {
        let token = "\(PaneDragPayload.tokenPrefix)\(UUID().uuidString)"
        payloads[token] = payload
        return token
    }

    /// Resolves a token string back to its `PaneDragPayload`.
    public func resolve(_ token: String) -> PaneDragPayload? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return payloads[trimmed]
    }

    /// Invalidates the snapshot even when the user cancels the drag.
    func unregister(_ token: String) {
        payloads.removeValue(forKey: token)
    }
}

/// Sendable wrapper bridging AppKit's Objective-C `NSFilePromiseProvider` completion closure into Swift concurrency.
private struct FilePromiseCompletionBox: @unchecked Sendable {
    private let handler: (Error?) -> Void

    /// Wraps an `NSFilePromiseProvider` completion callback.
    init(handler: @escaping (Error?) -> Void) {
        self.handler = handler
    }

    /// Invokes the wrapped completion handler with an optional error.
    func complete(_ error: Error?) {
        handler(error)
    }
}

/// AppKit `NSFilePromiseProviderDelegate` enabling async remote-to-Finder drag-out downloads.
public final class RemoteFilePromiseDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private let entry: FileEntry
    private let connectionId: String
    private let downloadHandler: @Sendable (FileEntry, URL, String) async throws -> Void
    private let workQueue = OperationQueue()

    /// Creates a file promise delegate bound to a remote entry and async download closure.
    public init(
        entry: FileEntry,
        connectionId: String,
        downloadHandler: @escaping @Sendable (FileEntry, URL, String) async throws -> Void
    ) {
        self.entry = entry
        self.connectionId = connectionId
        self.downloadHandler = downloadHandler
        self.workQueue.name = "com.sftpui.filepromise"
        super.init()
    }

    /// Supplies the suggested file name to Finder before drop completion.
    public func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        fileNameForType fileType: String
    ) -> String {
        entry.name
    }

    /// Executes the asynchronous SFTP download to the Finder-provided destination URL.
    public func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let targetEntry = entry
        let connId = connectionId
        let handler = downloadHandler
        let completion = FilePromiseCompletionBox(handler: completionHandler)
        Task.detached {
            do {
                try await handler(targetEntry, url, connId)
                completion.complete(nil)
            } catch {
                completion.complete(error)
            }
        }
    }

    /// Returns the background `OperationQueue` used by AppKit to invoke file promise writing.
    public func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        workQueue
    }
}

/// Transparent AppKit row interaction overlay providing reliable Control/Command/Shift multi-select,
/// zero-delay double-click, full-row in-app drag-and-drop, and remote-to-Finder `NSFilePromiseProvider` drag-out
/// while leaving right-click context menus untouched.
public struct FileRowInteractionOverlay: NSViewRepresentable {
    public let tabId: UUID
    public let side: PaneSide
    public let connectionId: String?
    public let entry: FileEntry
    public let dragEntriesProvider: () -> [FileEntry]
    public let onSelect: (_ toggle: Bool, _ extendRange: Bool) -> Void
    public let onDoubleClick: () -> Void
    public let remoteFinderDownloadHandler: (@Sendable (FileEntry, URL, String) async throws -> Void)?

    /// Creates a `FileRowInteractionOverlay`.
    public init(
        tabId: UUID,
        side: PaneSide,
        connectionId: String?,
        entry: FileEntry,
        dragEntriesProvider: @escaping () -> [FileEntry],
        onSelect: @escaping (_ toggle: Bool, _ extendRange: Bool) -> Void,
        onDoubleClick: @escaping () -> Void,
        remoteFinderDownloadHandler: (@Sendable (FileEntry, URL, String) async throws -> Void)? = nil
    ) {
        self.tabId = tabId
        self.side = side
        self.connectionId = connectionId
        self.entry = entry
        self.dragEntriesProvider = dragEntriesProvider
        self.onSelect = onSelect
        self.onDoubleClick = onDoubleClick
        self.remoteFinderDownloadHandler = remoteFinderDownloadHandler
    }

    /// Instantiates the AppKit row interaction view.
    public func makeNSView(context: Context) -> FileRowInteractionNSView {
        let view = FileRowInteractionNSView()
        applyConfig(to: view)
        return view
    }

    /// Keeps callbacks and entry state synchronized on SwiftUI re-renders.
    public func updateNSView(_ nsView: FileRowInteractionNSView, context: Context) {
        applyConfig(to: nsView)
    }

    /// Copies current parameters into the underlying `NSView`.
    private func applyConfig(to view: FileRowInteractionNSView) {
        view.tabId = tabId
        view.side = side
        view.connectionId = connectionId
        view.entry = entry
        view.dragEntriesProvider = dragEntriesProvider
        view.onSelect = onSelect
        view.onDoubleClick = onDoubleClick
        view.remoteFinderDownloadHandler = remoteFinderDownloadHandler
    }
}

/// Custom `NSView` handling mouse clicks (including Control/Command/Shift multi-select) and drag initiation.
public final class FileRowInteractionNSView: NSView, NSDraggingSource {
    public var tabId: UUID = UUID()
    public var side: PaneSide = .local
    public var connectionId: String?
    public var entry: FileEntry?
    public var dragEntriesProvider: (() -> [FileEntry])?
    public var onSelect: ((_ toggle: Bool, _ extendRange: Bool) -> Void)?
    public var onDoubleClick: (() -> Void)?
    public var remoteFinderDownloadHandler: (@Sendable (FileEntry, URL, String) async throws -> Void)?

    private var mouseDownLocation: NSPoint?
    private var deferSelection = false
    private var dragToken: String?
    private var activeDelegates: [RemoteFilePromiseDelegate] = []

    /// Prevents AppKit from converting Control+Left-Click into a context menu so Control multi-select works cleanly.
    public override func menu(for event: NSEvent) -> NSMenu? {
        if event.type == .leftMouseDown && event.modifierFlags.contains(.control) {
            return nil
        }
        return super.menu(for: event)
    }

    /// Handles left-click selection with Command, Control, and Shift modifiers plus native zero-delay double-click.
    public override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        deferSelection = false

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isToggle = flags.contains(.command) || flags.contains(.control)
        let isShift = flags.contains(.shift)

        if event.clickCount == 2 && !isToggle && !isShift {
            mouseDownLocation = nil
            onSelect?(false, false)
            onDoubleClick?()
            return
        }

        // A click collapses a multi-selection, but a drag must keep the entire selection.
        deferSelection = !isToggle && !isShift && (dragEntriesProvider?().count ?? 0) > 1
        if !deferSelection { onSelect?(isToggle, isShift) }
    }

    /// Starts an AppKit dragging session once the pointer moves past the drag threshold.
    public override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let current = convert(event.locationInWindow, from: nil)
        let distance = hypot(current.x - start.x, current.y - start.y)
        guard distance >= 4 else { return }

        mouseDownLocation = nil
        deferSelection = false
        beginRowDragSession(with: event)
    }

    /// Clears transient pointer state on mouse release.
    public override func mouseUp(with event: NSEvent) {
        mouseDownLocation = nil
        if deferSelection { onSelect?(false, false) }
        deferSelection = false
    }

    /// Releases the internal selection after AppKit has delivered or cancelled the drop.
    public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if let dragToken { InAppDragRegistry.shared.unregister(dragToken) }
        dragToken = nil
    }

    /// Initiates an `NSDraggingSession` carrying an in-app drag token (and `NSFilePromiseProvider` for remote drag-out to Finder).
    private func beginRowDragSession(with event: NSEvent) {
        let entries = dragEntriesProvider?() ?? (entry.map { [$0] } ?? [])
        guard !entries.isEmpty else { return }

        let payload = PaneDragPayload(sourceTabId: tabId, sourceSide: side, entries: entries)
        let token = InAppDragRegistry.shared.register(payload)
        dragToken = token

        var draggingItems: [NSDraggingItem] = []
        activeDelegates.removeAll()

        let tokenPasteboardItem = NSPasteboardItem()
        tokenPasteboardItem.setString(token, forType: PaneDragPayload.pasteboardType)
        let primaryItem = NSDraggingItem(pasteboardWriter: tokenPasteboardItem)
        let badgeImage = makeDragBadgeImage(entries: entries)
        let localPoint = convert(event.locationInWindow, from: nil)
        let dragRect = NSRect(
            x: localPoint.x - badgeImage.size.width / 2,
            y: localPoint.y - badgeImage.size.height / 2,
            width: badgeImage.size.width,
            height: badgeImage.size.height
        )
        primaryItem.setDraggingFrame(dragRect, contents: badgeImage)
        draggingItems.append(primaryItem)

        // Attach Finder file promises when dragging from a connected remote pane.
        if side == .remote, let connId = connectionId, !connId.isEmpty, let handler = remoteFinderDownloadHandler {
            for target in entries {
                let fileType = target.isDir ? UTType.folder.identifier : UTType.data.identifier
                let delegate = RemoteFilePromiseDelegate(
                    entry: target,
                    connectionId: connId,
                    downloadHandler: handler
                )
                activeDelegates.append(delegate)
                let promise = NSFilePromiseProvider(fileType: fileType, delegate: delegate)
                let item = NSDraggingItem(pasteboardWriter: promise)
                let icon = NSWorkspace.shared.icon(for: target.isDir ? .folder : .data)
                icon.size = NSSize(width: 24, height: 24)
                item.setDraggingFrame(NSRect(x: localPoint.x - 12, y: localPoint.y - 12, width: 24, height: 24), contents: icon)
                draggingItems.append(item)
            }
        }

        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    /// Renders a crisp pill preview image showing the dragged item name or multi-item count.
    private func makeDragBadgeImage(entries: [FileEntry]) -> NSImage {
        let label = entries.count == 1 ? entries[0].name : "\(entries.count) items"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = (label as NSString).size(withAttributes: attributes)
        let width = min(260, max(90, ceil(textSize.width) + 28))
        let height: CGFloat = 28
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        NSColor.controlAccentColor.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
        let drawRect = NSRect(x: 12, y: (height - textSize.height) / 2, width: width - 24, height: textSize.height)
        (label as NSString).draw(in: drawRect, withAttributes: attributes)
        image.unlockFocus()
        return image
    }

    /// Declares copy operation support for both intra-app and Finder drags.
    public func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }
}

/// A validated transfer independent of the lifetime of the AppKit dragging session.
enum PaneDrop: Equatable {
    case upload([URL])
    case download([FileEntry])

    /// Check the selection without rebuilding all file URLs on every mouse movement.
    @MainActor
    static func selection(_ board: NSPasteboard, tabId: UUID, side: PaneSide) -> [FileEntry]? {
        guard let token = board.string(forType: PaneDragPayload.pasteboardType),
              let payload = InAppDragRegistry.shared.resolve(token),
              payload.sourceTabId == tabId, payload.sourceSide != side, !payload.entries.isEmpty
        else { return nil }
        return payload.entries
    }

    /// Resolve internal drags before looking for Finder URLs, never reading file promises as uploads.
    @MainActor
    static func read(_ board: NSPasteboard, tabId: UUID, side: PaneSide) -> PaneDrop? {
        if board.availableType(from: [PaneDragPayload.pasteboardType]) != nil {
            guard let entries = selection(board, tabId: tabId, side: side) else { return nil }
            return side == .local ? .download(entries) : .upload(entries.map { URL(fileURLWithPath: $0.path, isDirectory: $0.isDir) })
        }
        guard side == .remote,
              let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return nil }
        return .upload(urls)
    }
}

/// One native destination per pane covers both scroll views, their rows and the empty background.
struct PaneDropTarget: NSViewRepresentable {
    let pane: FilePaneView

    /// Register the destination on an ancestor so normal row interaction stays intact.
    func makeNSView(context: Context) -> PaneDropHost {
        let host = PaneDropHost(rootView: pane)
        host.sizingOptions = []
        host.registerForDraggedTypes([PaneDragPayload.pasteboardType, .fileURL])
        return host
    }

    /// Keep the hosted pane in sync when the active tab changes.
    func updateNSView(_ host: PaneDropHost, context: Context) {
        guard host.rootView.tab !== pane.tab || host.rootView.store !== pane.store || host.rootView.side != pane.side else { return }
        host.rootView = pane
    }
}

/// Receives AppKit drops synchronously before the source releases its pasteboard data.
final class PaneDropHost: NSHostingView<FilePaneView> {
    /// Use a folder only if the pointer hits its actual visible row, including after scrolling.
    private func folder(at point: NSPoint) -> String? {
        guard let parent = superview,
              let row = hitTest(parent.convert(point, from: nil)) as? FileRowInteractionNSView,
              let entry = row.entry, entry.isDir else { return nil }
        return entry.path
    }

    /// Check only type availability for Finder drags; load URLs once on release.
    private func accepts(_ sender: any NSDraggingInfo) -> Bool {
        guard rootView.tab.isConnected, sender.draggingSourceOperationMask.contains(.copy) else { return false }
        let board = sender.draggingPasteboard
        if board.availableType(from: [PaneDragPayload.pasteboardType]) != nil {
            return PaneDrop.selection(board, tabId: rootView.tab.id, side: rootView.side) != nil
        }
        return rootView.side == .remote && board.availableType(from: [.fileURL]) != nil
    }

    /// Highlight the initial target even before the pointer moves.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    /// Restrict hover feedback to supported transfers in the connected workspace.
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let valid = accepts(sender)
        rootView.hover.isTargeted = valid
        rootView.hover.folder = valid ? folder(at: sender.draggingLocation) : nil
        return valid ? .copy : []
    }

    /// Clear highlights when moving to another pane or cancelling the drag.
    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        rootView.hover.isTargeted = false
        rootView.hover.folder = nil
    }

    /// AppKit asks for final acceptance before handing over the pasteboard.
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        accepts(sender)
    }

    /// Capture both the destination and the selection while the drag is still live.
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { draggingExited(sender) }
        guard rootView.tab.isConnected, sender.draggingSourceOperationMask.contains(.copy),
              let drop = PaneDrop.read(sender.draggingPasteboard, tabId: rootView.tab.id, side: rootView.side)
        else { return false }
        rootView.handleDrop(drop, folder: folder(at: sender.draggingLocation))
        return true
    }
}
