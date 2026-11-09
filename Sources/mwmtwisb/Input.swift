import AppKit
import Carbon.HIToolbox

/// Global mouse and trackpad-gesture tap. The handler runs synchronously on
/// the main thread and returns false to swallow the event.
@MainActor
final class EventTap {
    static let gestureType: UInt32 = 29
    static let magnifyType: UInt32 = 30

    var handler: ((CGEventType, CGEvent) -> Bool)?
    private var port: CFMachPort?

    @discardableResult
    func start() -> Bool {
        guard port == nil else { return true }
        let mouse: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged]
        var mask = mouse.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        mask |= 1 << CGEventMask(Self.gestureType)
        mask |= 1 << CGEventMask(Self.magnifyType)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: tapCallback,
            userInfo: refcon
        ) else { return false }
        self.port = port
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    fileprivate func reenable() {
        if let port { CGEvent.tapEnable(tap: port, enable: true) }
    }
}

private func tapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<EventTap>.fromOpaque(refcon).takeUnretainedValue()
    let pass = MainActor.assumeIsolated { () -> Bool in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tap.reenable()
            return true
        }
        return tap.handler?(type, event) ?? true
    }
    return pass ? Unmanaged.passUnretained(event) : nil
}

/// System-wide shortcuts via Carbon hot keys (no extra permission needed).
@MainActor
final class HotKeys {
    private var actions: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var nextID: UInt32 = 1
    private var installed = false

    nonisolated static let modifiers = UInt32(controlKey | optionKey)

    func register(_ keyCode: Int, modifiers: UInt32 = HotKeys.modifiers, action: @escaping () -> Void) {
        installIfNeeded()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D574D54), id: id) // "MWMT"
        if RegisterEventHotKey(UInt32(keyCode), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
            refs.append(ref)
            actions[id] = action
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
