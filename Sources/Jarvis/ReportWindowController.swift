import SwiftUI
import AppKit

// MARK: finestra

/// Finestra del resoconto: vetro scuro sopra la Scrivania, lavori in tempo reale, sintesi e lavori espandibili sotto.
final class ReportWindowController: NSObject, NSWindowDelegate {
    private static var open: [ReportWindowController] = []
    /// Squadra di agenti da seguire in tempo reale (impostata da AppController).
    static weak var crew: AgentManager?
    private let window: ControlCenterWindow

    /// Ingrandisce o ripristina il centro di controllo, aprendolo se serve (menu ○ e comando a voce).
    static func setMaximized(_ on: Bool?) {
        if open.isEmpty { show(BatchReport.latest()) }
        guard let w = open.last?.window else { return }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.setMaximized(on ?? !w.isMaximized)
    }

    static var isMaximized: Bool { open.last?.window.isMaximized ?? false }

    /// Mostra il resoconto (se c'è) con, sopra, gli agenti al lavoro. Riusa la finestra già aperta.
    static func show(_ report: BatchReport?) {
        let c = open.last ?? {
            let n = ReportWindowController()
            open.append(n)
            return n
        }()
        c.window.contentView = NSHostingView(rootView: ZStack {
            GlassBackground()
            DashboardRoot(initial: report, crew: crew)
        })
        NSApp.activate(ignoringOtherApps: true)
        c.window.makeKeyAndOrderFront(nil)
    }

    private override init() {
        window = ControlCenterWindow(contentRect: NSRect(origin: .zero, size: ControlCenterWindow.defaultSize),
                                     styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Jarvis · Centro di controllo"
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 820, height: 560)
        window.isReleasedWhenClosed = false
        if !window.restoreFrame() { window.center() }
        window.delegate = self // dopo il ripristino: da qui ogni spostamento si salva
    }

    /// Zoom di sistema (se mai richiesto): l'area visibile dello schermo, sotto la barra dei menu e fuori dal Dock.
    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        (window.screen ?? NSScreen.main)?.visibleFrame ?? newFrame
    }

    func windowDidMove(_ notification: Notification) { window.rememberFrame() }
    func windowDidResize(_ notification: Notification) { window.rememberFrame() }

    func windowWillClose(_ notification: Notification) {
        Self.open.removeAll { $0 === self }
    }
}
