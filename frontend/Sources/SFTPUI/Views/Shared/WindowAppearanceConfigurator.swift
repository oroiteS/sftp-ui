import AppKit
import SwiftUI

/// Standalone SwiftUI-managed `NSVisualEffectView` background layer for optional translucent glass mode.
public struct VisualEffectBackgroundView: NSViewRepresentable {
    /// Creates a `VisualEffectBackgroundView`.
    public init() {}

    /// Instantiates a behind-window `NSVisualEffectView` managed safely inside SwiftUI's view hierarchy.
    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    /// Keeps the behind-window visual effect active across SwiftUI updates.
    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .hudWindow
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}

/// Target-action proxy attached strictly to the window's red close button when background running is enabled,
/// leaving SwiftUI's internal `NSWindowDelegate` completely untouched.
@MainActor
private final class CloseButtonBackgroundProxy: NSObject {
    weak var window: NSWindow?
    weak var originalTarget: AnyObject?
    var originalAction: Selector?
    var keepRunningInBackground: Bool = false

    /// Handles clicks on the window's red close button: hides the window when background mode is active, otherwise closes normally.
    @objc func handleCloseButtonClick(_ sender: Any?) {
        guard let window else { return }
        if keepRunningInBackground {
            window.orderOut(nil)
        } else if let target = originalTarget, let action = originalAction {
            _ = NSApp.sendAction(action, to: target, from: sender)
        } else {
            window.performClose(sender)
        }
    }
}

/// Safe AppKit window configurator adjusting opacity, window transparency flags, and close-button background hiding
/// without ever replacing `window.delegate` or mutating `window.contentView.subviews`.
public struct WindowAppearanceConfigurator: NSViewRepresentable {
    public let windowOpacity: Double
    public let useGlassBackground: Bool
    public let keepRunningInBackground: Bool
    public let onWindowResolved: ((NSWindow) -> Void)?

    /// Creates a `WindowAppearanceConfigurator`.
    public init(
        windowOpacity: Double,
        useGlassBackground: Bool,
        keepRunningInBackground: Bool,
        onWindowResolved: ((NSWindow) -> Void)? = nil
    ) {
        self.windowOpacity = windowOpacity
        self.useGlassBackground = useGlassBackground
        self.keepRunningInBackground = keepRunningInBackground
        self.onWindowResolved = onWindowResolved
    }

    /// Creates the Coordinator managing the close-button target/action proxy.
    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    /// Instantiates a non-interactive observer `NSView` that configures its host `NSWindow`.
    public func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let onResolved = onWindowResolved
        DispatchQueue.main.async {
            context.coordinator.apply(
                to: view.window,
                opacity: windowOpacity,
                useGlass: useGlassBackground,
                keepInBackground: keepRunningInBackground,
                onWindowResolved: onResolved
            )
        }
        return view
    }

    /// Reapplies opacity, glass window flags, and close-button interception whenever settings change.
    public func updateNSView(_ nsView: NSView, context: Context) {
        let onResolved = onWindowResolved
        DispatchQueue.main.async {
            context.coordinator.apply(
                to: nsView.window,
                opacity: windowOpacity,
                useGlass: useGlassBackground,
                keepInBackground: keepRunningInBackground,
                onWindowResolved: onResolved
            )
        }
    }

    /// Coordinator safely managing window opacity and close-button interception without touching `window.delegate`.
    @MainActor
    public final class Coordinator {
        private let closeProxy = CloseButtonBackgroundProxy()
        private weak var hookedCloseButton: NSButton?

        /// Creates a `Coordinator`.
        public init() {}

        /// Applies opacity, window opaque/background flags, and close-button background behavior to `window`.
        func apply(
            to window: NSWindow?,
            opacity: Double,
            useGlass: Bool,
            keepInBackground: Bool,
            onWindowResolved: ((NSWindow) -> Void)?
        ) {
            guard let window, !window.isSheet else { return }
            onWindowResolved?(window)

            let clampedOpacity = max(0.70, min(1.0, opacity))
            if abs(window.alphaValue - clampedOpacity) > 0.001 {
                window.alphaValue = clampedOpacity
            }

            let targetOpaque = !useGlass
            if window.isOpaque != targetOpaque {
                window.isOpaque = targetOpaque
            }
            let targetBackground: NSColor = useGlass ? .clear : .windowBackgroundColor
            if window.backgroundColor != targetBackground {
                window.backgroundColor = targetBackground
            }

            updateCloseButtonInterception(on: window, keepInBackground: keepInBackground)
        }

        /// Hooks or restores `window.standardWindowButton(.closeButton)` without touching `window.delegate`.
        private func updateCloseButtonInterception(on window: NSWindow, keepInBackground: Bool) {
            guard let closeButton = window.standardWindowButton(.closeButton) else { return }
            closeProxy.window = window
            closeProxy.keepRunningInBackground = keepInBackground

            if keepInBackground {
                if hookedCloseButton !== closeButton {
                    closeProxy.originalTarget = closeButton.target
                    closeProxy.originalAction = closeButton.action
                    closeButton.target = closeProxy
                    closeButton.action = #selector(CloseButtonBackgroundProxy.handleCloseButtonClick(_:))
                    hookedCloseButton = closeButton
                }
            } else if hookedCloseButton === closeButton {
                closeButton.target = closeProxy.originalTarget
                closeButton.action = closeProxy.originalAction
                hookedCloseButton = nil
            }
        }
    }
}
