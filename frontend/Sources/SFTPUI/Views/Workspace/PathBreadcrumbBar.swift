import AppKit
import SwiftUI

/// Lightweight `@MainActor` controller anchoring an address bar's `NSView` and monitoring outside mouse clicks.
@MainActor
private final class AddressBarInteractionController {
    weak var anchorView: NSView?
    private var monitor: Any?

    /// Installs a local AppKit mouse-down monitor that triggers `onOutsideClick` when clicking outside `anchorView`.
    func startMonitoringOutsideClicks(onOutsideClick: @escaping @MainActor () -> Void) {
        stopMonitoringOutsideClicks()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            if !self.isEventInsideAnchorView(event) {
                onOutsideClick()
            }
            return event
        }
    }

    /// Removes any active outside-click AppKit event monitor.
    func stopMonitoringOutsideClicks() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    /// Resigns window first responder only when focus currently belongs to this address bar's field editor.
    func resignFirstResponderIfOwned() {
        guard let anchorView, let window = anchorView.window, let responder = window.firstResponder else {
            return
        }
        if let responderView = responder as? NSView, responderView.isDescendant(of: anchorView) {
            window.makeFirstResponder(nil)
            return
        }
        if let textView = responder as? NSTextView,
           let delegateView = textView.delegate as? NSView,
           delegateView.isDescendant(of: anchorView) {
            window.makeFirstResponder(nil)
        }
    }

    /// Checks whether a mouse event's window coordinates fall inside the anchored address bar bounds.
    private func isEventInsideAnchorView(_ event: NSEvent) -> Bool {
        guard let anchorView, let anchorWindow = anchorView.window else {
            return false
        }
        guard event.window === anchorWindow else {
            return false
        }
        let barFrameInWindow = anchorView.convert(anchorView.bounds, to: nil)
        return barFrameInWindow.contains(event.locationInWindow)
    }
}

/// Non-interactive AppKit view capturing the address bar's live window-space frame.
private struct AddressBarAnchorRepresentable: NSViewRepresentable {
    let controller: AddressBarInteractionController

    /// Creates a transparent anchor `NSView` bound to `controller`.
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        controller.anchorView = view
        return view
    }

    /// Keeps the controller's weak anchor view reference synchronized.
    func updateNSView(_ nsView: NSView, context: Context) {
        controller.anchorView = nsView
    }
}

/// Interactive path bar where only trailing blank space (or edit button / `Cmd+L`) enters edit mode,
/// and any click or focus shift outside the bar exits edit mode immediately.
public struct PathBreadcrumbBar: View {
    public let path: String
    public var editTrigger: Int
    public var fontSize: Double
    public let onNavigate: (String) -> Void

    @State private var isEditing: Bool = false
    @State private var hasSettledFocus: Bool = false
    @State private var draftPath: String = ""
    @State private var interactionController = AddressBarInteractionController()
    @FocusState private var isTextFieldFocused: Bool

    /// Creates a `PathBreadcrumbBar`.
    public init(path: String, editTrigger: Int = 0, fontSize: Double = 14, onNavigate: @escaping (String) -> Void) {
        self.path = path
        self.editTrigger = editTrigger
        self.fontSize = fontSize
        self.onNavigate = onNavigate
    }

    /// Renders either the focused path text field or breadcrumb segments with a strictly trailing click-to-edit area.
    public var body: some View {
        HStack(spacing: 6) {
            if isEditing {
                TextField("Enter path and press Return…", text: $draftPath)
                    .textFieldStyle(.plain)
                    .font(.system(size: max(11, CGFloat(fontSize) - 0.5), design: .monospaced))
                    .focused($isTextFieldFocused)
                    .onSubmit {
                        commitEdit()
                    }
                    .onExitCommand {
                        cancelEdit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 26)

                Button("Go") {
                    commitEdit()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    cancelEdit()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .quickTooltip("Cancel (Esc)", edge: .bottom, alignTrailing: true)
            } else {
                GeometryReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            HStack(spacing: 2) {
                                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                                    if index > 0 {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                            .padding(.horizontal, 1)
                                            .frame(height: 26)
                                            .contentShape(Rectangle())
                                    }
                                    Button {
                                        onNavigate(segment.fullPath)
                                    } label: {
                                        Text(segment.title)
                                            .font(.system(size: max(11, CGFloat(fontSize) - 0.5), weight: index == segments.count - 1 ? .semibold : .regular))
                                            .foregroundStyle(index == segments.count - 1 ? .primary : .secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                            .background(
                                                RoundedRectangle(cornerRadius: 4)
                                                    .fill(index == segments.count - 1 ? Color.primary.opacity(0.08) : Color.clear)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .frame(height: 26)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                // Absorb clicks on `>` separators or gaps between segments so they never trigger edit mode.
                            }

                            // Strictly trailing blank area to the right of the last segment enters edit mode on single click.
                            Color.clear
                                .frame(minWidth: 44, maxWidth: .infinity)
                                .frame(height: 26)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    beginEditing()
                                }
                        }
                        .frame(minWidth: proxy.size.width, alignment: .leading)
                        .frame(height: 26)
                    }
                    .frame(width: proxy.size.width, height: 26, alignment: .leading)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 26)

                Button {
                    beginEditing()
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 26)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .quickTooltip("Edit Path (⌘L)", edge: .bottom, alignTrailing: true)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            ZStack {
                AddressBarAnchorRepresentable(controller: interactionController)
                    .allowsHitTesting(false)
                RoundedRectangle(cornerRadius: 7)
                    .fill(isEditing ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(0.055))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(
                    isEditing ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.10),
                    lineWidth: isEditing ? 1.5 : 0.75
                )
        )
        .task(id: isEditing) {
            guard isEditing else { return }
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, isEditing else { return }
            isTextFieldFocused = true
        }
        .onChange(of: isTextFieldFocused) { _, focused in
            if focused {
                hasSettledFocus = true
            } else if isEditing && hasSettledFocus {
                cancelEdit()
            }
        }
        .onChange(of: editTrigger) { _, newValue in
            if newValue > 0 {
                beginEditing()
            }
        }
        .onDisappear {
            interactionController.stopMonitoringOutsideClicks()
        }
    }

    /// Breadcrumb segment descriptor.
    private struct BreadcrumbSegment {
        let title: String
        let fullPath: String
    }

    /// Splits the current POSIX path into clickable cumulative segments.
    private var segments: [BreadcrumbSegment] {
        let cleaned = path.isEmpty ? "/" : path
        let parts = cleaned.split(separator: "/").map(String.init)
        var result: [BreadcrumbSegment] = [BreadcrumbSegment(title: "/", fullPath: "/")]
        var running = ""
        for part in parts {
            running += "/\(part)"
            result.append(BreadcrumbSegment(title: part, fullPath: running))
        }
        return result
    }

    /// Enters direct path-editing mode, requests focus, and installs the outside-click dismissal monitor.
    private func beginEditing() {
        draftPath = path
        hasSettledFocus = false
        isEditing = true
        isTextFieldFocused = true
        interactionController.startMonitoringOutsideClicks {
            cancelEdit()
        }
    }

    /// Exits editing mode without changing the active directory and cleans up monitors and owned focus.
    private func cancelEdit() {
        interactionController.stopMonitoringOutsideClicks()
        interactionController.resignFirstResponderIfOwned()
        isEditing = false
        hasSettledFocus = false
        isTextFieldFocused = false
    }

    /// Submits the edited path, cleans up edit state, and navigates if non-empty.
    private func commitEdit() {
        let trimmed = draftPath.trimmingCharacters(in: .whitespacesAndNewlines)
        interactionController.stopMonitoringOutsideClicks()
        interactionController.resignFirstResponderIfOwned()
        isEditing = false
        hasSettledFocus = false
        isTextFieldFocused = false
        guard !trimmed.isEmpty else { return }
        onNavigate(trimmed)
    }
}
