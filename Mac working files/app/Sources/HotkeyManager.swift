import AppKit
import Carbon.HIToolbox

/// Registers ⌥⌘S as a global hotkey to summon the floating panel.
final class HotkeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var handler: () -> Void = {}
    private static var sharedInstance: HotkeyManager?

    init(onTrigger: @escaping () -> Void) {
        self.handler = onTrigger
        Self.sharedInstance = self
        register()
    }

    deinit {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
        }
    }

    private func register() {
        let hotKeyID = EventHotKeyID(signature: OSType(0x53414343), id: 1) // 'SACC'
        let modifiers: UInt32 = UInt32(optionKey | cmdKey)
        let keyCode: UInt32 = UInt32(kVK_ANSI_S)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            self.hotKeyRef = ref
        }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { (_, event, _) -> OSStatus in
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            DispatchQueue.main.async {
                HotkeyManager.sharedInstance?.handler()
            }
            return noErr
        }, 1, &eventType, nil, nil)
    }
}
