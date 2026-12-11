import SwiftUI

/// Collapsible bottom transfer queue drawer with live speeds, progress bars, controls, and rate limits.
public struct TransferDrawerView: View {
    @Bindable public var store: AppStore
    @State private var showRateLimitPopover: Bool = false

    /// Creates a `TransferDrawerView`.
    public init(store: AppStore) {
        self.store = store
    }

    /// Renders the collapsible header and scrollable transfer item list.
    public var body: some View {
        let transfers = store.transferStore
        return VStack(spacing: 0) {
            Divider()
            drawerHeader(transfers)

            if transfers.isDrawerExpanded {
                Divider()
                if let error = transfers.lastTransferError {
                    InlineErrorBanner(message: error, onDismiss: { transfers.lastTransferError = nil })
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                }

                if transfers.items.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up.arrow.down.circle")
                            .foregroundStyle(.tertiary)
                        Text(L10n.t("在本机与远程栏之间拖拽文件，或从访达拖入以加入传输队列。", "Drag files between Local and Remote panes, or drop from Finder, to queue transfers.", lang: store.appLanguage))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 72)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(transfers.items) { item in
                                transferRow(item)
                                Divider().opacity(0.35)
                            }
                        }
                    }
                    .frame(minHeight: 110, maxHeight: 200)
                }
            }
        }
        .background(.bar)
        .zIndex(25)
    }

    /// Header bar showing queue summary, live throughput, rate-limit control, clear completed, and collapse toggle.
    private func drawerHeader(_ transfers: TransferStore) -> some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    transfers.isDrawerExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: transfers.isDrawerExpanded ? "chevron.down" : "chevron.up")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(.secondary)
                    Text(L10n.t("传输队列", "Transfers", lang: store.appLanguage))
                        .font(.system(size: 13.5, weight: .semibold))
                    if transfers.activeCount > 0 {
                        Text("\(transfers.activeCount) active")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.accentColor, in: Capsule())
                    } else if !transfers.items.isEmpty {
                        Text("\(transfers.items.count)")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 12) {
                Label(ByteFormatting.formatSpeed(transfers.totalUploadSpeed), systemImage: "arrow.up")
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(.blue)
                Label(ByteFormatting.formatSpeed(transfers.totalDownloadSpeed), systemImage: "arrow.down")
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(.green)
            }

            Spacer()

            // Inline Rate Limit Button
            Button {
                showRateLimitPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "speedometer")
                        .font(.system(size: 12.5))
                    Text(rateLimitPillText(transfers.rateLimit))
                        .font(.system(size: 12.5).monospacedDigit())
                }
            }
            .buttonStyle(.bordered)
            .tint(transfers.rateLimit.isLimited ? .orange : nil)
            .controlSize(.small)
            .popover(isPresented: $showRateLimitPopover, arrowEdge: .top) {
                RateLimitPopoverView(store: store)
            }

            Button(L10n.t("清空已完成", "Clear Completed", lang: store.appLanguage)) {
                transfers.clearCompleted()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!transfers.items.contains(where: { $0.state == .completed || $0.state == .skipped || $0.state == .cancelled }))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// Renders an individual transfer item row with progress, speed, ETA, and item control actions.
    private func transferRow(_ item: TransferItemViewModel) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(item.direction == .upload ? Color.blue : Color.green)
                .font(.subheadline)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.fileName)
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(1)
                    TransferStateBadge(state: item.state)
                }
                Text(item.direction == .upload ? "-> \(item.remotePath)" : "-> \(item.localPath)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let error = item.error {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                ProgressView(value: item.progress)
                    .progressViewStyle(.linear)
                    .frame(width: 165)
                HStack(spacing: 8) {
                    Text("\(ByteFormatting.formatBytes(item.transferredBytes)) / \(ByteFormatting.formatBytes(item.totalBytes))")
                    if item.state == .running {
                        Text(ByteFormatting.formatSpeed(item.speedBytesPerSec))
                            .foregroundStyle(.primary)
                        Text("ETA \(ByteFormatting.formatETA(item.estimatedRemainingSeconds))")
                    }
                }
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 4) {
                if item.state == .running || item.state == .queued {
                    Button {
                        Task { await store.transferStore.controlItem(item, action: .pause, using: store.coreClient) }
                    } label: {
                        Image(systemName: "pause.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .quickTooltip("Pause", edge: .top, alignTrailing: true)
                } else if item.state == .paused {
                    Button {
                        Task { await store.transferStore.controlItem(item, action: .resume, using: store.coreClient) }
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .quickTooltip("Resume", edge: .top, alignTrailing: true)
                } else if item.state == .failed || item.state == .cancelled {
                    Button {
                        Task { await store.transferStore.controlItem(item, action: .retry, using: store.coreClient) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .quickTooltip("Retry", edge: .top, alignTrailing: true)
                }

                if !item.state.isTerminal {
                    Button {
                        Task { await store.transferStore.controlItem(item, action: .cancel, using: store.coreClient) }
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .quickTooltip("Cancel", edge: .top, alignTrailing: true)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    /// Formats the compact rate limit indicator label in the drawer header.
    private func rateLimitPillText(_ config: RateLimitConfig) -> String {
        guard config.isLimited else { return "Rate Limit: Unlimited" }
        let up = config.uploadBytesPerSec > 0 ? ByteFormatting.formatSpeed(config.uploadBytesPerSec) : "∞"
        let down = config.downloadBytesPerSec > 0 ? ByteFormatting.formatSpeed(config.downloadBytesPerSec) : "∞"
        return "↑ \(up) · ↓ \(down)"
    }
}
