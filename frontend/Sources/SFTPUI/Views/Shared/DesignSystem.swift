import SwiftUI

/// Visual styling helpers, SF Symbol mappings, and reusable status badges adhering to macOS HIG.
public enum DesignSystem {
    /// Returns an appropriate SF Symbol name for a `FileEntry`.
    public static func iconName(for entry: FileEntry) -> String {
        if entry.isDir {
            return entry.isSymlink ? "folder.badge.gearshape" : "folder.fill"
        }
        let ext = URL(fileURLWithPath: entry.name).pathExtension.lowercased()
        switch ext {
        case "zip", "gz", "tgz", "tar", "bz2", "xz", "7z":
            return "doc.zipper"
        case "swift", "go", "rs", "py", "ts", "tsx", "js", "jsx", "c", "cpp", "h", "sh", "zsh":
            return "chevron.left.forwardslash.chevron.right"
        case "json", "yaml", "yml", "toml", "xml", "conf", "ini", "env":
            return "doc.badge.gearshape"
        case "md", "txt", "log", "csv":
            return "doc.text"
        case "pdf":
            return "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "svg", "webp", "heic":
            return "photo"
        default:
            return entry.isSymlink ? "link" : "doc"
        }
    }

    /// Returns a semantic foreground color for a `FileEntry` icon.
    public static func iconColor(for entry: FileEntry) -> Color {
        if entry.isDir {
            return .accentColor
        }
        let ext = URL(fileURLWithPath: entry.name).pathExtension.lowercased()
        switch ext {
        case "zip", "gz", "tgz", "tar":
            return .orange
        case "swift", "go", "rs", "py", "sh":
            return .indigo
        case "json", "yaml", "yml", "conf", "env":
            return .teal
        case "png", "jpg", "jpeg", "gif", "svg", "webp":
            return .pink
        default:
            return .secondary
        }
    }

    /// Determines whether a file name has an archive extension supported by `archive.extract`.
    public static func isSupportedArchive(_ fileName: String) -> Bool {
        let lower = fileName.lowercased()
        return lower.hasSuffix(".zip")
            || lower.hasSuffix(".tar.gz")
            || lower.hasSuffix(".tgz")
            || lower.hasSuffix(".tar")
    }

    /// Returns a subtle semantic color for a `DiffStatus`.
    public static func diffColor(for status: DiffStatus) -> Color {
        switch status {
        case .localOnly: return .blue
        case .remoteOnly: return .purple
        case .localNewer: return .green
        case .remoteNewer: return .orange
        case .sizeMismatch: return .red
        case .same: return .secondary
        }
    }

    /// Returns an SF Symbol representing a `DiffStatus`.
    public static func diffSymbol(for status: DiffStatus) -> String {
        switch status {
        case .localOnly: return "arrow.up.circle.fill"
        case .remoteOnly: return "arrow.down.circle.fill"
        case .localNewer: return "clock.arrow.circlepath"
        case .remoteNewer: return "cloud.fill"
        case .sizeMismatch: return "exclamationmark.triangle.fill"
        case .same: return "checkmark.circle"
        }
    }
}

/// Compact indicator dot communicating SSH connection status.
public struct ConnectionStatusDot: View {
    public let state: ConnectionLifecycleState
    public let isConnecting: Bool

    /// Creates a `ConnectionStatusDot`.
    public init(state: ConnectionLifecycleState, isConnecting: Bool = false) {
        self.state = state
        self.isConnecting = isConnecting
    }

    /// Renders the connection status dot.
    public var body: some View {
        Circle()
            .fill(dotColor)
            .frame(width: 8, height: 8)
            .overlay(
                Circle()
                    .strokeBorder(.white.opacity(0.35), lineWidth: 0.5)
            )
    }

    /// Computes the semantic status color.
    private var dotColor: Color {
        if isConnecting || state == .reconnecting {
            return .orange
        }
        switch state {
        case .connected: return .green
        case .disconnected: return .secondary.opacity(0.45)
        case .reconnecting: return .orange
        }
    }
}

/// Capsule badge displaying a diff classification with both icon and text.
public struct DiffStatusBadge: View {
    public let status: DiffStatus

    /// Creates a `DiffStatusBadge`.
    public init(status: DiffStatus) {
        self.status = status
    }

    /// Renders the diff status badge.
    public var body: some View {
        let color = DesignSystem.diffColor(for: status)
        HStack(spacing: 4) {
            Image(systemName: DesignSystem.diffSymbol(for: status))
                .font(.system(size: 11.5))
            Text(status.displayLabel)
                .font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
    }
}

/// Capsule badge representing a transfer item's lifecycle state.
public struct TransferStateBadge: View {
    public let state: TransferItemState

    /// Creates a `TransferStateBadge`.
    public init(state: TransferItemState) {
        self.state = state
    }

    /// Renders the transfer state badge.
    public var body: some View {
        Text(label)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(tint.opacity(0.14), in: Capsule())
    }

    /// Readable state label.
    private var label: String {
        switch state {
        case .queued: return "Queued"
        case .running: return "Transferring"
        case .paused: return "Paused"
        case .waitingConflict: return "Conflict"
        case .completed: return "Done"
        case .skipped: return "Skipped"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }

    /// Semantic badge tint color.
    private var tint: Color {
        switch state {
        case .queued: return .secondary
        case .running: return .accentColor
        case .paused: return .orange
        case .waitingConflict: return .yellow
        case .completed: return .green
        case .skipped: return .secondary
        case .failed: return .red
        case .cancelled: return .secondary
        }
    }
}

/// Dismissible inline error banner used across panes and workspaces.
public struct InlineErrorBanner: View {
    public let message: String
    public var actionTitle: String?
    public var onAction: (() -> Void)?
    public var onDismiss: (() -> Void)?

    /// Creates an `InlineErrorBanner`.
    public init(
        message: String,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.message = message
        self.actionTitle = actionTitle
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    /// Renders the subtle macOS-styled inline error banner.
    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.system(size: 15))
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let actionTitle, let onAction {
                Button(actionTitle, action: onAction)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
            if let onDismiss {
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.red.opacity(0.22), lineWidth: 0.75)
        )
    }
}

/// Fast non-interactive floating hover tooltip modifier (~180ms delay) paired with native accessibility `.help`.
public struct QuickTooltipModifier: ViewModifier {
    public let text: String
    public let edge: Edge
    public let alignTrailing: Bool

    @State private var showTooltip: Bool = false
    @State private var hoverTask: Task<Void, Never>?

    /// Creates a `QuickTooltipModifier`.
    public init(text: String, edge: Edge = .bottom, alignTrailing: Bool = false) {
        self.text = text
        self.edge = edge
        self.alignTrailing = alignTrailing
    }

    /// Attaches fast hover tooltip behavior and accessibility help text to the modified view.
    public func body(content: Content) -> some View {
        content
            .help(text)
            .onHover { hovering in
                handleHoverChange(hovering)
            }
            .onDisappear {
                hoverTask?.cancel()
                hoverTask = nil
                showTooltip = false
            }
            .overlay(alignment: overlayAlignment) {
                if showTooltip && !text.isEmpty {
                    tooltipPill
                        .fixedSize()
                        .alignmentGuide(.top) { d in edge == .top ? d[.bottom] + 6 : d[.top] }
                        .alignmentGuide(.bottom) { d in edge == .bottom ? d[.top] - 6 : d[.bottom] }
                        .alignmentGuide(.leading) { d in edge == .leading ? d[.trailing] + 6 : d[.leading] }
                        .alignmentGuide(.trailing) { d in edge == .trailing ? d[.leading] - 6 : d[.trailing] }
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .zIndex(1000)
                }
            }
    }

    /// Schedules showing the tooltip after a short hover delay or hides it immediately on exit.
    private func handleHoverChange(_ hovering: Bool) {
        hoverTask?.cancel()
        hoverTask = nil
        if hovering {
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    showTooltip = true
                }
            }
        } else {
            withAnimation(.easeOut(duration: 0.08)) {
                showTooltip = false
            }
        }
    }

    /// Floating macOS-styled tooltip pill view.
    private var tooltipPill: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.24), radius: 5, y: 2)
    }

    /// Resolves the overlay anchor alignment from the requested edge and trailing preference.
    private var overlayAlignment: Alignment {
        switch edge {
        case .top:
            return alignTrailing ? .topTrailing : .top
        case .bottom:
            return alignTrailing ? .bottomTrailing : .bottom
        case .leading:
            return .leading
        case .trailing:
            return .trailing
        }
    }
}

public extension View {
    /// Attaches a fast (~180ms) floating hover tooltip alongside native `.help(...)` accessibility support.
    func quickTooltip(_ text: String, edge: Edge = .bottom, alignTrailing: Bool = false) -> some View {
        modifier(QuickTooltipModifier(text: text, edge: edge, alignTrailing: alignTrailing))
    }
}
