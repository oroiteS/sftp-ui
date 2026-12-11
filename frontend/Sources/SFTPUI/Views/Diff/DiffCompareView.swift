import SwiftUI

/// Inline directory comparison and Push/Pull sync view for a workspace tab.
public struct DiffCompareView: View {
    @Bindable public var store: AppStore
    @Bindable public var tab: WorkspaceTabState

    @State private var newIgnorePattern: String = ""

    /// Creates a `DiffCompareView`.
    public init(store: AppStore, tab: WorkspaceTabState) {
        self.store = store
        self.tab = tab
    }

    /// Renders the diff header, filter pills, ignore rule editor, item checklist, and sync action bar.
    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            filterAndIgnoreBar
            Divider()

            if let diffError = tab.diffError {
                InlineErrorBanner(message: diffError, onDismiss: { tab.diffError = nil })
                    .padding(10)
            }

            if tab.isScanningDiff {
                scanningProgressView
            } else if tab.diffResult == nil {
                emptyDiffState
            } else {
                diffItemsList
            }

            Divider()
            syncFooterBar
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    // MARK: - Header

    /// Top bar displaying compared local/remote paths and Scan/Cancel button.
    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Directory Diff & Sync")
                    .font(.headline)
                HStack(spacing: 6) {
                    Label(tab.localPath, systemImage: "laptopcomputer")
                    Image(systemName: "arrow.left.arrow.right")
                        .foregroundStyle(.tertiary)
                    Label("\(tab.hostDisplayName ?? "Remote"):\(tab.remotePath)", systemImage: "network")
                }
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer()

            Stepper(value: $store.diffMtimeToleranceSec, in: 0...60) {
                Text("Clock Tolerance: \(store.diffMtimeToleranceSec)s")
                    .font(.caption.monospacedDigit())
            }
            .onChange(of: store.diffMtimeToleranceSec) { _, _ in
                store.persistState()
            }

            Toggle("Include Identical", isOn: $tab.diffIncludeSame)
                .toggleStyle(.checkbox)
                .font(.caption)

            if tab.isScanningDiff {
                Button("Cancel Scan", role: .destructive) {
                    tab.cancelDiffScan()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button {
                    store.startDiffScan(for: tab)
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar.opacity(0.6))
    }

    // MARK: - Filters & Ignore Patterns

    /// Summary filter chips and editable ignore-pattern strip.
    private var filterAndIgnoreBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Status Filter Chips
            HStack(spacing: 6) {
                Text("Filter:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(DiffStatus.allCases) { status in
                    let isSelected = tab.diffActiveFilters.contains(status)
                    let count = countForStatus(status)
                    Button {
                        if isSelected {
                            tab.diffActiveFilters.remove(status)
                        } else {
                            tab.diffActiveFilters.insert(status)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: DesignSystem.diffSymbol(for: status))
                                .font(.caption2)
                            Text(status.displayLabel)
                                .font(.caption2.weight(.medium))
                            Text("\(count)")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .padding(.horizontal, 4)
                                .background(.white.opacity(0.22), in: Capsule())
                        }
                        .foregroundStyle(isSelected ? .white : DesignSystem.diffColor(for: status))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule().fill(
                                isSelected
                                    ? DesignSystem.diffColor(for: status)
                                    : DesignSystem.diffColor(for: status).opacity(0.12)
                            )
                        )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()
            }

            // Editable Ignore Patterns
            HStack(spacing: 6) {
                Text("Ignore:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(store.diffIgnorePatterns, id: \.self) { pattern in
                            HStack(spacing: 4) {
                                Text(pattern)
                                    .font(.system(.caption2, design: .monospaced))
                                Button {
                                    store.diffIgnorePatterns.removeAll { $0 == pattern }
                                    store.persistState()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .bold))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(.quaternary, in: Capsule())
                        }
                    }
                }

                HStack(spacing: 4) {
                    TextField("Add ignore pattern…", text: $newIgnorePattern)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 145)
                        .onSubmit { addIgnorePattern() }
                    Button("Add") { addIgnorePattern() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(newIgnorePattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.25))
    }

    // MARK: - Progress & Table

    /// Async scanning state displaying live `diff.progress` counters.
    private var scanningProgressView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("Scanning shared directories (one-side folders pruned automatically)…")
                .font(.headline)
            if let progress = tab.diffProgress {
                Text("Local: \(progress.scannedLocal)  ·  Remote: \(progress.scannedRemote)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(progress.currentPath)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Empty state before first scan.
    private var emptyDiffState: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.left.arrow.right.square")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.secondary)
            Text("Click Rescan to compare local and remote files.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Checkable diff table listing relative paths, status badges, and local vs remote metadata.
    private var diffItemsList: some View {
        let items = tab.displayedDiffItems
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    toggleSelectAll(items)
                } label: {
                    Image(systemName: allSelected(items) ? "checkmark.square.fill" : "square")
                        .foregroundStyle(allSelected(items) ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .frame(width: 22)

                Text("Relative Path")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Status")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 128, alignment: .leading)
                Text("Local (Size / Time)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 190, alignment: .trailing)
                Text("Remote (Size / Time)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 190, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.4))
            Divider()

            if items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                    Text("No differences match the active filters.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            diffRow(item)
                            Divider().opacity(0.35)
                        }
                    }
                }
            }
        }
    }

    /// Renders a single checkable diff row.
    private func diffRow(_ item: DiffItem) -> some View {
        let checked = tab.diffSelectedPaths.contains(item.relativePath)
        return HStack(spacing: 10) {
            Button {
                if checked {
                    tab.diffSelectedPaths.remove(item.relativePath)
                } else {
                    tab.diffSelectedPaths.insert(item.relativePath)
                }
            } label: {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .foregroundStyle(checked ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 22)

            HStack(spacing: 6) {
                Image(systemName: item.isDir ? "folder.fill" : "doc")
                    .foregroundStyle(item.isDir ? Color.accentColor : .secondary)
                    .font(.system(size: 14))
                Text(displayPath(for: item))
                    .font(.system(size: 13.5, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.isDir {
                    Text("Whole folder")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            DiffStatusBadge(status: item.status)
                .frame(width: 128, alignment: .leading)

            Text(formatMeta(item.localMeta))
                .font(.system(size: 12.5).monospacedDigit())
                .foregroundStyle(item.localMeta == nil ? .tertiary : .secondary)
                .frame(width: 190, alignment: .trailing)

            Text(formatMeta(item.remoteMeta))
                .font(.system(size: 12.5).monospacedDigit())
                .foregroundStyle(item.remoteMeta == nil ? .tertiary : .secondary)
                .frame(width: 190, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(checked ? Color.accentColor.opacity(0.08) : Color.clear)
    }

    // MARK: - Footer Sync Bar

    /// Bottom action bar providing selection summary and one-click Push / Pull sync buttons.
    private var syncFooterBar: some View {
        HStack(spacing: 12) {
            if let summary = tab.diffResult?.summary {
                Text("Total scanned: \(summary.totalCount)  ·  Selected: \(tab.diffSelectedPaths.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("Ready to compare")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task { await store.syncDiffItems(in: tab, direction: .download) }
            } label: {
                Label("Pull to Local", systemImage: "arrow.down.to.line.circle.fill")
            }
            .buttonStyle(.bordered)
            .disabled(tab.diffSelectedPaths.isEmpty || tab.isScanningDiff)

            Button {
                Task { await store.syncDiffItems(in: tab, direction: .upload) }
            } label: {
                Label("Push to Remote", systemImage: "arrow.up.to.line.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(tab.diffSelectedPaths.isEmpty || tab.isScanningDiff)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.bar.opacity(0.75))
    }

    // MARK: - Helpers

    /// Adds a trimmed ignore pattern to `AppStore.diffIgnorePatterns` and persists it.
    private func addIgnorePattern() {
        let trimmed = newIgnorePattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !store.diffIgnorePatterns.contains(trimmed) {
            store.diffIgnorePatterns.append(trimmed)
            store.persistState()
        }
        newIgnorePattern = ""
    }

    /// Returns the summary counter matching a given `DiffStatus`.
    private func countForStatus(_ status: DiffStatus) -> Int {
        guard let summary = tab.diffResult?.summary else { return 0 }
        switch status {
        case .localOnly: return summary.localOnlyCount
        case .remoteOnly: return summary.remoteOnlyCount
        case .localNewer: return summary.localNewerCount
        case .remoteNewer: return summary.remoteNewerCount
        case .sizeMismatch: return summary.sizeMismatchCount
        case .same: return summary.sameCount
        }
    }

    /// Formats a diff item's relative path, appending a trailing `/` for directory entries.
    private func displayPath(for item: DiffItem) -> String {
        guard item.isDir else { return item.relativePath }
        return item.relativePath.hasSuffix("/") ? item.relativePath : "\(item.relativePath)/"
    }

    /// Formats optional `TransferFileMeta` into size/folder label and timestamp text.
    private func formatMeta(_ meta: TransferFileMeta?) -> String {
        guard let meta else { return "—" }
        let sizeText = meta.isDir ? "Folder" : ByteFormatting.formatBytes(meta.size)
        return "\(sizeText) · \(ByteFormatting.formatTimestamp(meta.modTime))"
    }

    /// Checks whether all displayed diff items are currently selected.
    private func allSelected(_ items: [DiffItem]) -> Bool {
        !items.isEmpty && items.allSatisfy { tab.diffSelectedPaths.contains($0.relativePath) }
    }

    /// Toggles selection for all currently displayed diff items.
    private func toggleSelectAll(_ items: [DiffItem]) {
        if allSelected(items) {
            for item in items {
                tab.diffSelectedPaths.remove(item.relativePath)
            }
        } else {
            for item in items {
                tab.diffSelectedPaths.insert(item.relativePath)
            }
        }
    }
}
