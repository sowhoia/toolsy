import AppKit
import Carbon.HIToolbox

protocol ShortcutRegistry: AnyObject {
    func register(_ key: KeyCombination, pressed: @escaping () -> Void) -> Bool
    func remove(_ key: KeyCombination)
    func stop()
}

/// Created only at application launch. Neither a test constructing a model nor a scripted app installs an event handler.
final class CarbonShortcuts: ShortcutRegistry {
    private var handler: EventHandlerRef?
    private var registrations: [KeyCombination: (id: UInt32, ref: EventHotKeyRef)] = [:]
    private var callbacks: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 0

    func register(_ key: KeyCombination, pressed: @escaping () -> Void) -> Bool {
        guard key.isValid, registrations[key] == nil else { return false }
        let target = GetApplicationEventTarget()
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(target, { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
                guard status == noErr, key.signature == 0x546c7379 else { return OSStatus(eventNotHandledErr) }
                let registry = Unmanaged<CarbonShortcuts>.fromOpaque(context).takeUnretainedValue()
                let id = key.id
                MainActor.assumeIsolated { registry.callbacks[id]?() }
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { return false }
        }
        var flags = 0
        if key.flags.contains(.command) { flags |= cmdKey }
        if key.flags.contains(.control) { flags |= controlKey }
        if key.flags.contains(.option) { flags |= optionKey }
        if key.flags.contains(.shift) { flags |= shiftKey }
        nextID &+= 1
        let id = EventHotKeyID(signature: 0x546c7379, id: nextID)
        var ref: EventHotKeyRef?
        guard RegisterEventHotKey(UInt32(key.code), UInt32(flags), id, target, OptionBits(kEventHotKeyExclusive), &ref) == noErr,
              let ref else { return false }
        registrations[key] = (id.id, ref)
        callbacks[id.id] = pressed
        return true
    }

    func remove(_ key: KeyCombination) {
        guard let registration = registrations.removeValue(forKey: key) else { return }
        callbacks.removeValue(forKey: registration.id)
        UnregisterEventHotKey(registration.ref)
    }

    func stop() {
        for key in registrations.keys { remove(key) }
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    isolated deinit { stop() }
}
