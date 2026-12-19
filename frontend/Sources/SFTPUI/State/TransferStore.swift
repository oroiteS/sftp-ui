import Foundation
import Observation

/// Observable MainActor store managing transfer queue items, bandwidth rate limits, and conflict prompts.
@Observable
@MainActor
public final class TransferStore {
    public var items: [TransferItemViewModel] = [] {
        didSet { onQueueChanged?() }
    }
    @ObservationIgnored var onQueueChanged: (() -> Void)?

    /// Paused and conflict-blocked transfers must allow idle sleep.
    public var hasInFlightTransfers: Bool {
        items.contains { $0.state == .running || $0.state == .queued }
    }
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
        direction: TransferDirection,
        hostKey: String? = nil,
        hostDisplayName: String? = nil,
        policy: ConflictPolicy = .ask,
        replacing restored: TransferItemViewModel? = nil
    ) {
        var rows = items
        for item in result.items {
            let key = "\(result.batchId)::\(item.itemId)"
            // A notification may have reached the MainActor before the enqueue reply.
            let early = rows.firstIndex { $0.id == key }
            var row = early.map { rows.remove(at: $0) } ?? TransferItemViewModel(
                batchId: result.batchId, itemId: item.itemId, direction: direction,
                localPath: item.localPath, remotePath: item.remotePath, state: item.state
            )
            row.connectionId = connectionId
            row.hostKey = hostKey
            row.hostDisplayName = hostDisplayName
            row.defaultConflictPolicy = policy
            row.isDir = item.isDir
            if let restored, let index = rows.firstIndex(where: { $0.id == restored.id }) {
                row.createdAt = restored.createdAt
                if row.totalBytes == 0 && !row.state.isTerminal {
                    row.totalBytes = restored.totalBytes
                    row.transferredBytes = restored.transferredBytes
                }
                rows[index] = row
            } else {
                rows.insert(row, at: early ?? 0)
            }
        }
        items = rows
        isDrawerExpanded = true
    }

    /// Applies a `transfer.stateChanged` event from the backend core.
    public func handleStateChanged(_ event: TransferStateChangedEvent) {
        let key = "\(event.batchId)::\(event.itemId)"
        if let idx = items.firstIndex(where: { $0.id == key }) {
            var row = items[idx]
            row.state = event.state
            row.localPath = event.localPath
            row.remotePath = event.remotePath
            if event.totalBytes > 0 || event.transferredBytes > 0 || event.state.isTerminal {
                row.totalBytes = event.totalBytes
                row.transferredBytes = event.transferredBytes
            }
            row.error = event.error?.isEmpty == true ? nil : event.error
            row.errorKey = event.errorKey?.isEmpty == true ? nil : event.errorKey
            if event.state != .running { row.speedBytesPerSec = 0 }
            items[idx] = row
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

        if event.state != .waitingConflict {
            pendingConflicts.removeAll { $0.batchId == event.batchId && $0.itemId == event.itemId }
        }
        if event.state == .completed {
            onTransferCompleted?(event)
        }
    }

    /// Applies a `transfer.progress` event from the backend core.
    public func handleProgress(_ event: TransferProgressEvent) {
        let key = "\(event.batchId)::\(event.itemId)"
        guard let idx = items.firstIndex(where: { $0.id == key }) else { return }
        var row = items[idx]
        row.transferredBytes = event.transferredBytes
        row.totalBytes = row.isDir ? max(row.totalBytes, event.totalBytes) : event.totalBytes
        row.speedBytesPerSec = event.speedBytesPerSec
        if row.state == .queued { row.state = .running }
        items[idx] = row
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
