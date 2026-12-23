import AppKit

/// Finestra del centro di controllo: si ingrandisce fino a riempire la Scrivania corrente
/// (area visibile dello schermo, quindi sotto la barra dei menu e fuori dal Dock) e torna alla
/// dimensione precedente. Il tutto schermo nativo di macOS, che apre un secondo Space, è escluso.
///
/// Tre modi per ingrandire e ripristinare: pulsante verde, doppio clic sulla fascia del titolo, ⌃⌘F.
final class ControlCenterWindow: NSWindow {
    /// Dimensione usata quando manca una misura precedente a cui tornare.
    static let defaultSize = NSSize(width: 1220, height: 820)
    /// Cornice da ripristinare dopo l'ingrandimento.
    private(set) var frameBeforeMaximize: NSRect?

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                  backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        // Resta una finestra normale della Scrivania corrente: nessun passaggio a uno Space dedicato.
        collectionBehavior = [.managed, .fullScreenNone]
        wireZoomButton()
    }

    /// Il pulsante verde ingrandisce sulla Scrivania corrente.
    private func wireZoomButton() {
        guard let button = standardWindowButton(.zoomButton) else { return }
        button.target = self
        button.action = #selector(toggleMaximize(_:))
        button.isEnabled = true
    }

    // MARK: ingrandimento

    /// Area da riempire: quella visibile dello schermo su cui si trova la finestra.
    var maximizedFrame: NSRect? {
        (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
    }

    var isMaximized: Bool {
        guard let target = maximizedFrame else { return false }
        return Self.sameFrame(frame, target)
    }

    static func sameFrame(_ a: NSRect, _ b: NSRect, tolerance: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    /// Cornice di ripiego, centrata nell'area visibile, per quando la misura precedente manca
    /// (ad esempio se la finestra è stata portata a tutta area trascinandone i bordi).
    static func fallbackFrame(in visible: NSRect, minSize: NSSize) -> NSRect {
        let w = min(max(defaultSize.width, minSize.width), visible.width)
        let h = min(max(defaultSize.height, minSize.height), visible.height)
        return NSRect(x: visible.midX - w / 2, y: visible.midY - h / 2, width: w, height: h)
    }

    @objc func toggleMaximize(_ sender: Any?) {
        setMaximized(!isMaximized, animate: sender != nil)
    }

    func setMaximized(_ on: Bool, animate: Bool = true) {
        guard let target = maximizedFrame else { return }
        if on {
            guard !isMaximized else { return }
            frameBeforeMaximize = frame
            setFrame(target, display: true, animate: animate)
        } else {
            guard isMaximized else { return }
            var back = frameBeforeMaximize ?? Self.fallbackFrame(in: target, minSize: minSize)
            if Self.sameFrame(back, target) { back = Self.fallbackFrame(in: target, minSize: minSize) }
            frameBeforeMaximize = nil
            setFrame(back, display: true, animate: animate)
        }
    }

    // MARK: memoria tra un'apertura e l'altra

    private static let frameKey = "centroDiControllo.cornice"
    private static let previousKey = "centroDiControllo.cornicePrecedente"

    /// Salva posizione, misura e (se ingrandita) la cornice a cui tornare.
    func rememberFrame(in store: UserDefaults = .standard) {
        store.set(NSStringFromRect(frame), forKey: Self.frameKey)
        if isMaximized, let back = frameBeforeMaximize { store.set(NSStringFromRect(back), forKey: Self.previousKey) }
        else { store.removeObject(forKey: Self.previousKey) }
    }

    /// Rimette la finestra dov'era. False se non c'è nulla di salvato o se quello schermo non è più collegato.
    func restoreFrame(from store: UserDefaults = .standard, screens: [NSRect] = NSScreen.screens.map(\.visibleFrame)) -> Bool {
        guard let s = store.string(forKey: Self.frameKey),
              let f = Self.usableFrame(NSRectFromString(s), minSize: minSize, screens: screens) else { return false }
        setFrame(f, display: false)
        if let p = store.string(forKey: Self.previousKey) { frameBeforeMaximize = NSRectFromString(p) }
        return true
    }

    /// La cornice salvata, riportata dentro lo schermo che ne contiene la parte più grande.
    static func usableFrame(_ f: NSRect, minSize: NSSize, screens: [NSRect]) -> NSRect? {
        func area(_ s: NSRect) -> CGFloat { let i = s.intersection(f); return i.isNull ? 0 : i.width * i.height }
        guard f.width > 0, f.height > 0, let s = screens.max(by: { area($0) < area($1) }), area(s) > 0 else { return nil }
        let w = min(max(f.width, minSize.width), s.width), h = min(max(f.height, minSize.height), s.height)
        return NSRect(x: min(max(f.minX, s.minX), s.maxX - w), y: min(max(f.minY, s.minY), s.maxY - h), width: w, height: h)
    }

    // Ogni richiesta di zoom o di tutto schermo (menu, AppleScript, gesti di sistema) porta
    // allo stesso ingrandimento sulla Scrivania corrente.
    override func zoom(_ sender: Any?) { toggleMaximize(sender) }
    override func performZoom(_ sender: Any?) { toggleMaximize(sender) }
    override func toggleFullScreen(_ sender: Any?) { toggleMaximize(sender) }
    override var isZoomed: Bool { isMaximized }

    // MARK: scorciatoia e doppio clic

    /// ⌃⌘F: la scorciatoia che macOS usa per il tutto schermo, qui ingrandisce e ripristina.
    static func isMaximizeShortcut(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        return mods == [.command, .control] && event.charactersIgnoringModifiers?.lowercased() == "f"
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, Self.isMaximizeShortcut(event) {
            toggleMaximize(self)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Altezza della fascia del titolo (trasparente, sopra il contenuto).
    var titlebarHeight: CGFloat {
        max(frame.height - contentLayoutRect.maxY, 28)
    }

    /// Vero se il punto (coordinate della finestra) cade nella fascia del titolo, fuori dai tre pulsanti.
    func isInTitlebarStrip(_ point: NSPoint) -> Bool {
        guard point.y >= frame.height - titlebarHeight, point.y <= frame.height,
              point.x >= 0, point.x <= frame.width else { return false }
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let b = standardWindowButton(kind), b.convert(b.bounds, to: nil).insetBy(dx: -4, dy: -4).contains(point) {
                return false
            }
        }
        return true
    }

    /// Bordo da cui si ridimensiona la finestra: resta a macOS.
    func isResizeEdge(_ point: NSPoint) -> Bool {
        point.y > frame.height - 5 || point.x < 5 || point.x > frame.width - 5
    }

    override func sendEvent(_ event: NSEvent) {
        // Doppio clic sulla fascia del titolo: ingrandisce o ripristina, a prescindere
        // dall'azione scelta in Impostazioni di Sistema.
        if event.type == .leftMouseDown, event.clickCount == 2, isInTitlebarStrip(event.locationInWindow) {
            toggleMaximize(self)
            return
        }
        // Clic singolo nella stessa fascia: trascina la finestra. Il contenuto scorre sotto la barra trasparente e, senza
        // questo, un pulsante finito lì sotto riceverebbe il primo clic del doppio clic (provato il 22/12 con hitTest).
        if event.type == .leftMouseDown, isInTitlebarStrip(event.locationInWindow), !isResizeEdge(event.locationInWindow) {
            performDrag(with: event)
            return
        }
        super.sendEvent(event)
    }
}
