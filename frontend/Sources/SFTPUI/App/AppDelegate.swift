import AppKit
import Foundation

/// AppKit lifecycle delegate ensuring clean shutdown, Dock reopen restoration, background-running policy, and hotkey/menu-bar cleanup.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public weak var store: AppStore?
    private var isTerminating = false
    private var hasCompletedGracefulShutdown = false

    /// Activates the app window cleanly when launched from SwiftPM or Finder.
    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Prevents termination when the last window is hidden/closed while `keepRunningInBackground` is enabled.
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(store?.keepRunningInBackground ?? false)
    }

    /// Restores the hidden main window when the user clicks the Dock icon while running in the background.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        if let store, store.resolveMainWindow() != nil {
            store.showMainWindow()
            return false
        }
        return true
    }

    /// Coordinates deadlock-free asynchronous shutdown (saving session, removing menu bar/hotkeys, stopping `sftp-core`) before exiting.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store, !hasCompletedGracefulShutdown, !store.hasCompletedShutdown else {
            return .terminateNow
        }
        guard !isTerminating else {
            return .terminateLater
        }
        isTerminating = true

        Task { @MainActor in
            store.activeSheet = nil
            store.activeAlert = nil
            store.teardownSystemIntegrations()
            await store.shutdown()
            self.hasCompletedGracefulShutdown = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Synchronous safety net ensuring session and system integrations are torn down if the app terminates abruptly.
    public func applicationWillTerminate(_ notification: Notification) {
        guard let store, !hasCompletedGracefulShutdown else { return }
        store.saveTransferQueue()
        store.saveCurrentSessionSnapshot()
        store.teardownSystemIntegrations()
    }
}
