import AppKit
import Carbon.HIToolbox

/// System-wide shortcuts via Carbon hot keys (no extra permission needed).
@MainActor
final class HotKeys {
    private var actions: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var nextID: UInt32 = 1
    private var installed = false
    private(set) var failures = 0

    func register(_ keyCode: Int, modifiers: UInt32, action: @escaping () -> Void) {
        installIfNeeded()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D574D54), id: id) // "MWMT"
        if RegisterEventHotKey(UInt32(keyCode), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
            refs.append(ref)
            actions[id] = action
        } else {
            failures += 1
        }
    }

    fileprivate func fire(_ id: UInt32) {
        actions[id]?()
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyCallback, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    }
}

private func hotKeyCallback(_ next: EventHandlerCallRef?, _ event: EventRef?, _ refcon: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let refcon else { return noErr }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else { return status }
    let hotKeys = Unmanaged<HotKeys>.fromOpaque(refcon).takeUnretainedValue()
    let id = hotKeyID.id
    MainActor.assumeIsolated { hotKeys.fire(id) }
    return noErr
}
