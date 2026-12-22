import Carbon.HIToolbox

/// Scorciatoie globali (API Carbon: funzionano senza permessi di Accessibilità).
/// ⌥⌘J: interrompe, sveglia o mette a riposo. ⇧⌥Spazio: parla a Jarvis (in modalità musica è l'unico modo).
final class HotKey {
    struct Combo {
        let key: Int
        let mods: Int
        let label: String
    }

    static let toggle = [Combo(key: kVK_ANSI_J, mods: cmdKey | optionKey, label: "⌥⌘J")]
    /// ⌥Spazio è del launcher di ChatGPT, ⌃Spazio, ⌃⌥Spazio, ⌘Spazio e ⌘⌥Spazio di macOS: la prima libera è ⇧⌥Spazio.
    static let talk = [Combo(key: kVK_Space, mods: shiftKey | optionKey, label: "⇧⌥Spazio"),
                       Combo(key: kVK_Space, mods: controlKey | shiftKey, label: "⌃⇧Spazio")]

    private var actions: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let event, let data else { return noErr }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            Unmanaged<HotKey>.fromOpaque(data).takeUnretainedValue().actions[id.id]?()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    /// Registra la prima combinazione disponibile; nil se nessuna lo è.
    @discardableResult
    func register(_ combos: [Combo], id: UInt32, action: @escaping () -> Void) -> Combo? {
        actions[id] = action
        for c in combos {
            var ref: EventHotKeyRef?
            let hk = EventHotKeyID(signature: OSType(0x4A525653), id: id)
            let status = RegisterEventHotKey(UInt32(c.key), UInt32(c.mods), hk, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref); return c }
            Log.write("scorciatoia \(c.label) non disponibile (\(status))")
        }
        return nil
    }
}
