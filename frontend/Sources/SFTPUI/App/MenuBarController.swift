import AppKit
import Foundation

/// Manages the optional macOS menu bar `NSStatusItem` displaying transfer activity and quick window controls.
@MainActor
public final class MenuBarController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private weak var store: AppStore?

    /// Creates a `MenuBarController`.
    public override init() {
        super.init()
    }

    /// Attaches the controller to `store` and creates or removes the `NSStatusItem` based on `enabled`.
    public func configure(store: AppStore, enabled: Bool) {
        self.store = store
        if enabled {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                if let button = item.button {
                    button.image = NSImage(
                        systemSymbolName: "externaldrive.connected.to.line.below",
                        accessibilityDescription: "SFTP UI"
                    )
                    button.image?.isTemplate = true
                }
                let menu = NSMenu()
                menu.delegate = self
                item.menu = menu
                statusItem = item
            }
            updateStatusBadge()
        } else {
            removeStatusItem()
        }
    }

    /// Updates the menu bar button title badge with the count of active transfers when non-zero.
    public func updateStatusBadge() {
        guard let button = statusItem?.button, let store else { return }
        let active = store.transferStore.activeCount
        button.title = active > 0 ? " \(active)" : ""
    }

    /// Removes the status item cleanly from the macOS menu bar.
    public func removeStatusItem() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    /// Rebuilds menu items dynamically whenever the user opens the status bar menu.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let store else { return }
        let lang = store.appLanguage
        let activeTransfers = store.transferStore.activeCount

        let statusTitle = activeTransfers > 0
            ? L10n.t("活跃传输：\(activeTransfers) 项", "Active Transfers: \(activeTransfers)", lang: lang)
            : L10n.t("当前无活跃传输", "No Active Transfers", lang: lang)
        let statusItemEntry = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusItemEntry.isEnabled = false
        menu.addItem(statusItemEntry)

        menu.addItem(.separator())

        let isFrontmost = store.isMainWindowFrontmost
        let toggleWindow = NSMenuItem(
            title: isFrontmost
                ? L10n.t("隐藏主窗口", "Hide Window", lang: lang)
                : L10n.t("显示主窗口", "Show Window", lang: lang),
            action: isFrontmost ? #selector(handleHideWindow) : #selector(handleShowWindow),
            keyEquivalent: ""
        )
        toggleWindow.target = self
        menu.addItem(toggleWindow)

        let openSettings = NSMenuItem(
            title: L10n.t("设置…", "Settings…", lang: lang),
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        openSettings.target = self
        menu.addItem(openSettings)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: L10n.t("退出 SFTP UI", "Quit SFTP UI", lang: lang),
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    /// Brings the main SFTP UI window to the foreground.
    @objc private func handleShowWindow() {
        store?.showMainWindow()
    }

    /// Hides the main SFTP UI window into the background.
    @objc private func handleHideWindow() {
        store?.hideMainWindow()
    }

    /// Activates the app window and opens the native Settings sheet.
    @objc private func handleOpenSettings() {
        store?.showMainWindow(openSettings: true)
    }

    /// Terminates the application cleanly (even when hidden in the background or with sheets open).
    @objc private func handleQuit() {
        if let store {
            store.requestQuitApplication()
        } else {
            NSApp.terminate(nil)
        }
    }
}
