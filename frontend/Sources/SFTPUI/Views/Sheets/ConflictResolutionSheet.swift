import SwiftUI

/// Modal sheet presented when `transfer.conflict` pauses a transfer item on a destination name clash.
public struct ConflictResolutionSheet: View {
    @Bindable public var store: AppStore
    public let conflict: TransferConflictEvent

    @State private var applyToAll: Bool = false

    /// Creates a `ConflictResolutionSheet`.
    public init(store: AppStore, conflict: TransferConflictEvent) {
        self.store = store
        self.conflict = conflict
    }

    /// Renders source and target comparison cards, apply-to-all toggle, and resolution action buttons.
    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "doc.on.doc.fill")
                    .font(.title)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Destination File Already Exists")
                        .font(.headline)
                    Text(conflict.direction == .upload
                         ? "An item with the same name already exists on the remote host."
                         : "An item with the same name already exists in the local destination.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                metaCard(
                    title: conflict.direction == .upload ? "Source (Local)" : "Source (Remote)",
                    icon: conflict.direction == .upload ? "laptopcomputer" : "network",
                    meta: conflict.source
                )
                metaCard(
                    title: conflict.direction == .upload ? "Existing Target (Remote)" : "Existing Target (Local)",
                    icon: conflict.direction == .upload ? "network" : "laptopcomputer",
                    meta: conflict.target
                )
            }

            Toggle("Apply to all remaining conflicts in this batch", isOn: $applyToAll)
                .toggleStyle(.checkbox)
                .font(.callout)

            Divider()

            HStack(spacing: 8) {
                Button("Cancel Task", role: .destructive) {
                    submit(.cancel)
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Skip") {
                    submit(.skip)
                }
                .buttonStyle(.bordered)

                Button("Keep Both") {
                    submit(.keepBoth)
                }
                .buttonStyle(.bordered)

                Button("Overwrite") {
                    submit(.overwrite)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    /// Renders a metadata comparison card showing path, size, and modification timestamp.
    private func metaCard(title: String, icon: String, meta: TransferFileMeta) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(meta.path)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(2)
                .truncationMode(.middle)
            Divider()
            HStack {
                Text("Size:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(meta.isDir ? "Directory" : ByteFormatting.formatBytes(meta.size))
                    .font(.caption2.monospacedDigit().weight(.medium))
            }
            HStack {
                Text("Modified:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(ByteFormatting.formatTimestamp(meta.modTime))
                    .font(.caption2.monospacedDigit().weight(.medium))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    /// Sends the chosen conflict action to `TransferStore`.
    private func submit(_ action: ConflictAction) {
        let applyAll = applyToAll
        Task {
            await store.transferStore.resolveConflict(
                conflict,
                action: action,
                applyToAll: applyAll,
                using: store.coreClient
            )
        }
    }
}
