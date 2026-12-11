import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Serialized payload for in-app bidirectional drag-and-drop between Local and Remote panes.
public struct PaneDragPayload: Codable, Sendable {
    public var sourceTabId: UUID
    public var sourceSide: PaneSide
    public var entries: [FileEntry]

    /// Creates a `PaneDragPayload`.
    public init(sourceTabId: UUID, sourceSide: PaneSide, entries: [FileEntry]) {
        self.sourceTabId = sourceTabId
        self.sourceSide = sourceSide
        self.entries = entries
    }

    /// Token prefix embedded in standard `UTType.utf8PlainText` drag items so macOS never rejects unregistered custom UTIs.
    public static let tokenPrefix = "sftpui-drag:"
    public static let utType = UTType.utf8PlainText
    public static let pasteboardType = NSPasteboard.PasteboardType.string

    /// Encodes the payload as JSON data for fallback or tests.
    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// Decodes a `PaneDragPayload` from JSON data.
    public static func decode(from data: Data) -> PaneDragPayload? {
        try? JSONDecoder().decode(PaneDragPayload.self, from: data)
    }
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
        if payloads.count > 32 {
            payloads.removeAll()
        }
        let token = "\(PaneDragPayload.tokenPrefix)\(UUID().uuidString)"
        payloads[token] = payload
        return token
    }

    /// Resolves a token string back to its `PaneDragPayload`.
    public func resolve(_ token: String) -> PaneDragPayload? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return payloads[trimmed]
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
    private var didStartDrag: Bool = false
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
        didStartDrag = false

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isToggle = flags.contains(.command) || flags.contains(.control)
        let isShift = flags.contains(.shift)

        if event.clickCount == 2 && !isToggle && !isShift {
            onSelect?(false, false)
            onDoubleClick?()
            return
        }

        onSelect?(isToggle, isShift)
    }

    /// Starts an AppKit dragging session once the pointer moves past the drag threshold.
    public override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownLocation else { return }
        let current = convert(event.locationInWindow, from: nil)
        let distance = hypot(current.x - start.x, current.y - start.y)
        guard distance >= 4 else { return }

        didStartDrag = true
        beginRowDragSession(with: event)
    }

    /// Clears transient pointer state on mouse release.
    public override func mouseUp(with event: NSEvent) {
        mouseDownLocation = nil
        didStartDrag = false
    }

    /// Initiates an `NSDraggingSession` carrying an in-app drag token (and `NSFilePromiseProvider` for remote drag-out to Finder).
    private func beginRowDragSession(with event: NSEvent) {
        let entries = dragEntriesProvider?() ?? (entry.map { [$0] } ?? [])
        guard !entries.isEmpty else { return }

        let payload = PaneDragPayload(sourceTabId: tabId, sourceSide: side, entries: entries)
        let token = InAppDragRegistry.shared.register(payload)

        var draggingItems: [NSDraggingItem] = []
        activeDelegates.removeAll()

        let tokenPasteboardItem = NSPasteboardItem()
        tokenPasteboardItem.setString(token, forType: .string)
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

/// Helper for decoding drop `NSItemProvider`s into either in-app pane payloads or local Finder URLs.
@MainActor
public enum DropPayloadExtractor {
    /// Extracts an in-app `PaneDragPayload` or local Finder `URL` list from dropped providers.
    public static func extract(
        providers: [NSItemProvider]
    ) async -> (panePayload: PaneDragPayload?, finderURLs: [URL]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                if let text = await loadString(provider: provider, typeIdentifier: UTType.utf8PlainText.identifier) {
                    if let payload = InAppDragRegistry.shared.resolve(text) {
                        return (payload, [])
                    }
                    if let data = text.data(using: .utf8), let payload = PaneDragPayload.decode(from: data) {
                        return (payload, [])
                    }
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                if let text = await loadString(provider: provider, typeIdentifier: UTType.plainText.identifier) {
                    if let payload = InAppDragRegistry.shared.resolve(text) {
                        return (payload, [])
                    }
                }
            }
        }

        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let data = await loadData(provider: provider, typeIdentifier: UTType.fileURL.identifier),
               let url = URL(dataRepresentation: data, relativeTo: nil) {
                urls.append(url)
            }
        }
        return (nil, urls)
    }

    /// Loads UTF-8 text asynchronously from an `NSItemProvider`.
    private static func loadString(provider: NSItemProvider, typeIdentifier: String) async -> String? {
        guard let data = await loadData(provider: provider, typeIdentifier: typeIdentifier) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Loads raw `Data` asynchronously from an `NSItemProvider`.
    private static func loadData(provider: NSItemProvider, typeIdentifier: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}
