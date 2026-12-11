import Carbon.HIToolbox

/// Scorciatoia globale ⌥⌘J (API Carbon: funziona senza permessi di Accessibilità).
final class HotKey {
    private let action: () -> Void
    private var ref: EventHotKeyRef?

    init(action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, data in
            if let data { Unmanaged<HotKey>.fromOpaque(data).takeUnretainedValue().action() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let id = EventHotKeyID(signature: OSType(0x4A525653), id: 1)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_J), UInt32(cmdKey | optionKey), id, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { Log.write("scorciatoia ⌥⌘J non disponibile (\(status))") }
    }
}
