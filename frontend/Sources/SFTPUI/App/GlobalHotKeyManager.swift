import AppKit
import Carbon.HIToolbox
import Foundation

/// C-callable Carbon event handler forwarding system hotkey presses to `GlobalHotKeyManager.shared` on `@MainActor`.
private func sftpuiGlobalHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    Task { @MainActor in
        GlobalHotKeyManager.shared.handleTriggeredHotKey()
    }
    return noErr
}

/// Manages a macOS Carbon system-wide global hotkey (`RegisterEventHotKey`) without requiring Accessibility permissions.
@MainActor
public final class GlobalHotKeyManager {
    public static let shared = GlobalHotKeyManager()

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var triggerAction: (@MainActor () -> Void)?
    private let hotKeySignature: OSType = 0x53465450 // 'SFTP'
    private let hotKeyId: UInt32 = 1

    /// Creates the singleton manager.
    private init() {}

    /// Registers or unregisters the global toggle hotkey based on `enabled` and `binding`.
    public func configure(
        enabled: Bool,
        binding: ShortcutBinding,
        onTrigger: @escaping @MainActor () -> Void
    ) {
        triggerAction = onTrigger
        unregister()
        guard enabled else { return }

        installEventHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(signature: hotKeySignature, id: hotKeyId)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(binding.keyCode),
            binding.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            hotKeyRef = ref
        }
    }

    /// Unregisters any currently active Carbon global hotkey.
    public func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    /// Removes both the active hotkey and the Carbon event handler during app shutdown.
    public func shutdown() {
        unregister()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        triggerAction = nil
    }

    /// Dispatches the registered hotkey action on `@MainActor`.
    fileprivate func handleTriggeredHotKey() {
        triggerAction?()
    }

    /// Installs the application-level Carbon `kEventHotKeyPressed` handler once.
    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var ref: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            sftpuiGlobalHotKeyHandler,
            1,
            &eventSpec,
            nil,
            &ref
        )
        if status == noErr {
            eventHandlerRef = ref
        }
    }
}
