import AppKit
import Carbon.HIToolbox

/// Global hotkeys through Carbon `RegisterEventHotKey`.
///
/// Carbon hotkeys need no Accessibility permission, and they report both the
/// press and the release of the key. The events arrive on the main thread.
/// Main thread only.
@MainActor
final class HotkeyCenter {
    /// A key with its modifiers.
    struct Combo: Equatable, Sendable {
        /// A virtual key code, such as `kVK_ANSI_A`.
        var keyCode: UInt32
        /// Carbon modifier flags, such as `controlKey | optionKey`.
        var modifiers: UInt32
        /// What the menu shows, such as "⌃⌥A".
        var display: String
    }

    /// Control-Option-A.
    nonisolated static let defaultCombo = Combo(
        keyCode: UInt32(kVK_ANSI_A),
        modifiers: UInt32(controlKey | optionKey),
        display: "⌃⌥A"
    )

    /// The id of the main combo. The counters count it only.
    nonisolated static let mainID: UInt32 = 1

    /// Four-character code of the app's hotkeys: 'ANNO'.
    private static let signature: OSType = 0x414E_4E4F

    private struct Entry {
        let ref: EventHotKeyRef
        let onPress: @MainActor () -> Void
        let onRelease: @MainActor () -> Void
    }

    private var entries: [UInt32: Entry] = [:]
    private var handlerRef: EventHandlerRef?

    // MARK: Counters for spike 6

    /// Presses of the main combo.
    private(set) var presses = 0
    /// Releases of the main combo.
    private(set) var releases = 0
    /// Milliseconds from the key event to its handler, for the last press.
    private(set) var lastPressToHandlerMs: Double?

    init() {}

    // MARK: Registration

    /// Registers a combo under `id`. A combo already under `id` is replaced.
    /// Returns false when the system refuses it, for example when another
    /// app holds the same combo.
    @discardableResult
    func register(_ combo: Combo, id: UInt32,
                  onPress: @escaping @MainActor () -> Void,
                  onRelease: @escaping @MainActor () -> Void) -> Bool {
        guard installHandler() else { return false }
        unregister(id: id)
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, hotKeyID,
                                         GetEventDispatcherTarget(), 0, &ref)
        guard status == OSStatus(noErr), let ref else { return false }
        entries[id] = Entry(ref: ref, onPress: onPress, onRelease: onRelease)
        return true
    }

    func unregister(id: UInt32) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(entry.ref)
    }

    func isRegistered(id: UInt32) -> Bool { entries[id] != nil }

    // MARK: Events

    /// Installs the one event handler for presses and releases, once.
    private func installHandler() -> Bool {
        if handlerRef != nil { return true }
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        // The center lives as long as the app, so an unretained pointer is safe.
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var ref: EventHandlerRef?
        let status = InstallEventHandler(GetEventDispatcherTarget(), hotkeyEventHandler,
                                         specs.count, &specs, userData, &ref)
        guard status == OSStatus(noErr) else { return false }
        handlerRef = ref
        return true
    }

    /// Called by the C handler on the main thread.
    fileprivate func handle(id: UInt32, pressed: Bool, eventTime: Double) -> Bool {
        guard let entry = entries[id] else { return false }
        if id == Self.mainID {
            if pressed {
                presses += 1
                // Event time and system uptime share one time base, in seconds.
                lastPressToHandlerMs = (ProcessInfo.processInfo.systemUptime - eventTime) * 1000
            } else {
                releases += 1
            }
        }
        if pressed { entry.onPress() } else { entry.onRelease() }
        return true
    }
}

/// The Carbon event handler. It captures nothing: the center comes through
/// `userData`. Carbon delivers hotkey events on the main thread.
private func hotkeyEventHandler(_ call: EventHandlerCallRef?, _ event: EventRef?,
                                _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                   EventParamType(typeEventHotKeyID), nil,
                                   MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
    guard status == OSStatus(noErr) else { return status }
    let kind = GetEventKind(event)
    guard kind == UInt32(kEventHotKeyPressed) || kind == UInt32(kEventHotKeyReleased) else {
        return OSStatus(eventNotHandledErr)
    }
    let pressed = kind == UInt32(kEventHotKeyPressed)
    let id = hotKeyID.id
    let time = GetEventTime(event)
    // A plain address is Sendable. The raw pointer is not.
    let address = UInt(bitPattern: userData)
    let handled = MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return false }
        let center = Unmanaged<HotkeyCenter>.fromOpaque(pointer).takeUnretainedValue()
        return center.handle(id: id, pressed: pressed, eventTime: time)
    }
    return handled ? OSStatus(noErr) : OSStatus(eventNotHandledErr)
}
