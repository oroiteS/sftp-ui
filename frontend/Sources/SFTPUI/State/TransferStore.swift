import Foundation
import Observation

/// Observable MainActor store managing transfer queue items, bandwidth rate limits, and conflict prompts.
@Observable
@MainActor
public final class TransferStore {
    public var items: [TransferItemViewModel] = []
    public var rateLimit: RateLimitConfig = RateLimitConfig()
    public var pendingConflicts: [TransferConflictEvent] = []
    public var isDrawerExpanded: Bool = true
    public var lastTransferError: String?

    /// Invoked whenever a transfer finishes so active panes can refresh their listings.
    public var onTransferCompleted: ((TransferStateChangedEvent) -> Void)?

    /// Creates a `TransferStore` initialized with persisted rate limit preferences.
    public init(rateLimit: RateLimitConfig = RateLimitConfig()) {
        self.rateLimit = rateLimit
    }

    /// Currently active conflict prompt presented to the user, if any.
    public var currentConflict: TransferConflictEvent? {
        pendingConflicts.first
    }

    /// Count of queued, running, paused, or conflict-blocked items.
    public var activeCount: Int {
        items.filter { !$0.state.isTerminal }.count
    }

    /// Aggregate live upload speed in bytes per second across running upload items.
    public var totalUploadSpeed: Int64 {
        items
            .filter { $0.direction == .upload && $0.state == .running }
            .reduce(0) { $0 + $1.speedBytesPerSec }
    }

    /// Aggregate live download speed in bytes per second across running download items.
    public var totalDownloadSpeed: Int64 {
        items
            .filter { $0.direction == .download && $0.state == .running }
            .reduce(0) { $0 + $1.speedBytesPerSec }
    }

    /// Records newly enqueued transfer items returned by `transfer.enqueue`.
    public func recordEnqueuedBatch(
        result: TransferEnqueueResult,
        connectionId: String,
        direction: TransferDirection
    ) {
        for item in result.items {
            let key = "\(result.batchId)::\(item.itemId)"
            if !items.contains(where: { $0.id == key }) {
                items.insert(
                    TransferItemViewModel(
                        batchId: result.batchId,
                        itemId: item.itemId,
                        connectionId: connectionId,
                        direction: direction,
                        localPath: item.localPath,
                        remotePath: item.remotePath,
                        isDir: item.isDir,
                        state: item.state
                    ),
                    at: 0
                )
            }
        }
        isDrawerExpanded = true
    }

    /// Applies a `transfer.stateChanged` event from the backend core.
    public func handleStateChanged(_ event: TransferStateChangedEvent) {
        let key = "\(event.batchId)::\(event.itemId)"
        if let idx = items.firstIndex(where: { $0.id == key }) {
            items[idx].state = event.state
            items[idx].localPath = event.localPath
            items[idx].remotePath = event.remotePath
            items[idx].totalBytes = max(items[idx].totalBytes, event.totalBytes)
            items[idx].transferredBytes = event.transferredBytes
            items[idx].error = event.error?.isEmpty == true ? nil : event.error
            items[idx].errorKey = event.errorKey?.isEmpty == true ? nil : event.errorKey
            if event.state != .running {
                items[idx].speedBytesPerSec = 0
            }
        } else {
            items.insert(
                TransferItemViewModel(
                    batchId: event.batchId,
                    itemId: event.itemId,
                    direction: event.direction,
                    localPath: event.localPath,
                    remotePath: event.remotePath,
                    state: event.state,
                    transferredBytes: event.transferredBytes,
                    totalBytes: event.totalBytes,
                    error: event.error?.isEmpty == true ? nil : event.error,
                    errorKey: event.errorKey?.isEmpty == true ? nil : event.errorKey
                ),
                at: 0
            )
        }

        if event.state == .completed {
            onTransferCompleted?(event)
        }
    }

    /// Applies a `transfer.progress` event from the backend core.
    public func handleProgress(_ event: TransferProgressEvent) {
        let key = "\(event.batchId)::\(event.itemId)"
        guard let idx = items.firstIndex(where: { $0.id == key }) else { return }
        items[idx].transferredBytes = event.transferredBytes
        items[idx].totalBytes = max(items[idx].totalBytes, event.totalBytes)
        items[idx].speedBytesPerSec = event.speedBytesPerSec
        if items[idx].state == .queued {
            items[idx].state = .running
        }
    }

    /// Appends a `transfer.conflict` prompt to the FIFO resolution queue.
    public func handleConflict(_ event: TransferConflictEvent) {
        if !pendingConflicts.contains(where: { $0.conflictId == event.conflictId }) {
            pendingConflicts.append(event)
        }
    }

    /// Submits a user conflict resolution decision via `transfer.resolveConflict`.
    public func resolveConflict(
        _ conflict: TransferConflictEvent,
        action: ConflictAction,
        applyToAll: Bool,
        using client: any CoreClientProtocol
    ) async {
        pendingConflicts.removeAll { $0.conflictId == conflict.conflictId }
        do {
            _ = try await client.resolveConflict(
                TransferResolveConflictParams(
                    conflictId: conflict.conflictId,
                    action: action,
                    applyToAll: applyToAll
                )
            )
        } catch {
            lastTransferError = error.localizedDescription
        }
    }

    /// Sends a pause, resume, cancel, or retry control command for an item.
    public func controlItem(
        _ item: TransferItemViewModel,
        action: TransferControlAction,
        using client: any CoreClientProtocol
    ) async {
        do {
            _ = try await client.controlTransfer(
                TransferControlParams(batchId: item.batchId, itemId: item.itemId, action: action)
            )
        } catch {
            lastTransferError = error.localizedDescription
        }
    }

    /// Updates the global bandwidth rate limit on the backend immediately.
    public func updateRateLimit(
        uploadBytesPerSec: Int64,
        downloadBytesPerSec: Int64,
        using client: any CoreClientProtocol
    ) async {
        let next = RateLimitConfig(
            uploadBytesPerSec: max(0, uploadBytesPerSec),
            downloadBytesPerSec: max(0, downloadBytesPerSec)
        )
        rateLimit = next
        do {
            let applied = try await client.setRateLimit(next.protocolPayload)
            rateLimit = RateLimitConfig(
                uploadBytesPerSec: applied.uploadBytesPerSec,
                downloadBytesPerSec: applied.downloadBytesPerSec
            )
        } catch {
            lastTransferError = error.localizedDescription
        }
    }

    /// Removes all completed, skipped, and cancelled records from the transfer drawer.
    public func clearCompleted() {
        items.removeAll { item in
            item.state == .completed || item.state == .skipped || item.state == .cancelled
        }
    }
}
