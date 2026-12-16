import SwiftUI
import AppKit

// MARK: finestra

/// Finestra del resoconto: vetro scuro sopra la Scrivania, lavori in tempo reale, sintesi e lavori espandibili sotto.
final class ReportWindowController: NSObject, NSWindowDelegate {
    private static var open: [ReportWindowController] = []
    /// Squadra di agenti da seguire in tempo reale (impostata da AppController).
    static weak var crew: AgentManager?
    private let window: NSWindow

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
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1220, height: 820),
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
        window.delegate = self
        window.center()
    }

    func windowWillClose(_ notification: Notification) {
        Self.open.removeAll { $0 === self }
    }
}
