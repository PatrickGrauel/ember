import Carbon.HIToolbox
import Foundation

/// System-wide keyboard shortcuts. Carbon hot keys need no Accessibility permission.
@MainActor
final class Shortcuts {
    private var hotKeys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    func enable() {
        guard hotKeys.isEmpty else { return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let pressed = id.id
                MainActor.assumeIsolated {
                    if pressed == 1 { Engine.shared.enabled.toggle() } else { Engine.shared.togglePause() }
                }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        for (id, key) in [(UInt32(1), kVK_ANSI_E), (UInt32(2), kVK_ANSI_P)] {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(key), modifiers, EventHotKeyID(signature: 0x454D4252, id: id),
                                GetApplicationEventTarget(), 0, &ref)
            if let ref { hotKeys.append(ref) }
        }
    }

    func disable() {
        hotKeys.forEach { UnregisterEventHotKey($0) }
        hotKeys = []
    }
}
