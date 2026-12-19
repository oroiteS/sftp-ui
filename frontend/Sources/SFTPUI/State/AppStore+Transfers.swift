import Foundation

extension AppStore {
    /// Keep the display free to sleep, even while explicitly preventing system idle sleep.
    public func updateSleepAssertion() {
        sleepAssertionController.update(
            shouldPreventSleep: !hasCompletedShutdown && preventSleepDuringTransfer
                && (transferStore.hasInFlightTransfers || inFlightPreviewCount > 0)
        )
    }

    /// Coalesce bursts of events without starving saves during continuous progress.
    func scheduleQueueSave() {
        guard !hasCompletedShutdown, pendingQueueSave == nil else { return }
        pendingQueueSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.saveTransferQueue()
        }
    }

    /// Flush before terminating the process or releasing its event stream.
    func saveTransferQueue() {
        pendingQueueSave?.cancel()
        pendingQueueSave = nil
        do {
            try queueStorage.save(transferStore.items)
        } catch {
            transferStore.lastTransferError = error.localizedDescription
        }
    }

    /// Match only the original host, never the currently selected unrelated tab.
    private func connectedTab(for item: TransferItemViewModel) -> WorkspaceTabState? {
        tabs.first { tab in
            guard tab.isConnected else { return false }
            if let key = item.hostKey { return tab.hostKey == key }
            return !item.isRestoredFromDisk && tab.connectionId == item.connectionId
        }
    }

    /// Reuse a live session or reconnect through the normal config and Keychain flow.
    private func transferConnection(for item: TransferItemViewModel) async throws -> String {
        if let id = connectedTab(for: item)?.connectionId { return id }
        guard let key = item.hostKey else {
            throw CoreError.internalError(L10n.t("找不到传输所属主机。", "The transfer host is missing.", lang: appLanguage))
        }
        let tab = tabs.first { $0.hostKey == key && !$0.isConnecting } ?? createNewTab()
        await connectByHostKey(key, inTab: tab, initialRemotePath: tab.remotePath.isEmpty ? nil : tab.remotePath)
        guard tab.hostKey == key, tab.isConnected, let id = tab.connectionId else {
            throw CoreError.internalError(tab.remoteError ?? L10n.t("无法连接到 \(key)", "Unable to connect to \(key)", lang: appLanguage))
        }
        return id
    }

    /// Bind a previously registered job or enqueue a recovered row with its original policy.
    public func resumeTransferItem(_ item: TransferItemViewModel) async {
        guard !hasCompletedShutdown, [.paused, .failed, .cancelled].contains(item.state),
              transferStore.items.contains(where: { $0.id == item.id && $0.state == item.state }),
              controllingItems.insert(item.id).inserted else { return }
        defer { controllingItems.remove(item.id) }
        do {
            let connection = try await transferConnection(for: item)
            guard !hasCompletedShutdown else { return }
            if !item.isRestoredFromDisk {
                do {
                    _ = try await coreClient.controlTransfer(TransferControlParams(
                        batchId: item.batchId, itemId: item.itemId,
                        action: item.state == .cancelled ? .retry : .resume, connectionId: connection
                    ))
                    if let index = transferStore.items.firstIndex(where: { $0.id == item.id }) {
                        transferStore.items[index].connectionId = connection
                    }
                    return
                } catch let error as CoreError where error.message.localizedCaseInsensitiveContains("unknown batchId") {
                    // The backend restarted while this window was still open.
                }
            }
            let result = try await coreClient.enqueueTransfer(TransferEnqueueParams(
                connectionId: connection, direction: item.direction,
                items: [.init(localPath: item.localPath, remotePath: item.remotePath, isDir: item.isDir)],
                defaultConflictPolicy: item.defaultConflictPolicy, resume: item.state != .cancelled
            ))
            transferStore.recordEnqueuedBatch(
                result: result, connectionId: connection, direction: item.direction,
                hostKey: item.hostKey, hostDisplayName: item.hostDisplayName,
                policy: item.defaultConflictPolicy, replacing: item
            )
        } catch {
            transferStore.lastTransferError = error.localizedDescription
        }
    }

    /// Resume sequentially so rows from the same host share a single connection prompt.
    public func resumeAllTransfers() async {
        for item in transferStore.items where item.state == .paused || item.state == .failed {
            await resumeTransferItem(item)
        }
    }

    /// Pause only a currently scheduled item, leaving pending conflict decisions alone.
    public func pauseTransferItem(_ item: TransferItemViewModel) async {
        guard item.state == .queued || item.state == .running else { return }
        do {
            _ = try await coreClient.controlTransfer(.init(batchId: item.batchId, itemId: item.itemId, action: .pause))
        } catch {
            transferStore.lastTransferError = error.localizedDescription
        }
    }

    /// Dispatch pauses together so a slow remote close cannot delay other hosts.
    public func pauseAllTransfers() async {
        let pauses = transferStore.items.filter { $0.state == .running || $0.state == .queued }
            .map { item in Task { await pauseTransferItem(item) } }
        for pause in pauses { await pause.value }
    }

    /// Cancel local downloads offline and reconnect for remote cleanup when necessary.
    public func cancelTransferItem(_ item: TransferItemViewModel) async {
        guard controllingItems.insert(item.id).inserted else { return }
        defer { controllingItems.remove(item.id) }
        do {
            var connection: String?
            if item.direction == .upload && (item.isRestoredFromDisk || item.state == .paused || item.state == .failed) {
                connection = try await transferConnection(for: item)
            }
            if item.isRestoredFromDisk {
                _ = try await coreClient.cleanupPartial(.init(
                    connectionId: connection, hostKey: item.hostKey, direction: item.direction,
                    localPath: item.localPath, remotePath: item.remotePath, isDir: item.isDir
                ))
                if let index = transferStore.items.firstIndex(where: { $0.id == item.id }) {
                    transferStore.items[index].state = .cancelled
                }
            } else {
                _ = try await coreClient.controlTransfer(.init(
                    batchId: item.batchId, itemId: item.itemId, action: .cancel, connectionId: connection
                ))
            }
        } catch {
            transferStore.lastTransferError = error.localizedDescription
        }
    }
}
