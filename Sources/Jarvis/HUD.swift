import SwiftUI
import AppKit

enum JarvisState: Equatable {
    case booting, listening, hearing, thinking, speaking, approval, error
}

final class HUDModel: ObservableObject {
    @Published var state: JarvisState = .booting
    @Published var caption: String = ""
    @Published var detail: String = ""
    @Published var level: CGFloat = 0
    /// A riposo ma visibile perché ci sono agenti al lavoro.
    @Published var asleep = false
    /// Una conferma in attesa: compaiono i pulsanti Sì / No.
    @Published var conferma = false
    /// Clic su Sì (true) o No (false).
    var onRisposta: ((Bool) -> Void)?
    /// Riquadro dei pulsanti nelle coordinate della vista (origine in alto a sinistra): lì i clic vanno ai pulsanti.
    var rettangoloPulsanti: CGRect = .zero
}

private struct RettangoloPulsanti: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

struct HUDView: View {
    @ObservedObject var model: HUDModel
    @ObservedObject var crew: AgentManager
    /// Raggio dell'orbita degli agenti: fuori dal reattore anche quando si espande col volume.
    private let orbit: CGFloat = 88

    private var tint: Color {
        switch model.state {
        case .approval: return Color(red: 1.0, green: 0.72, blue: 0.25)
        case .error: return Color(red: 1.0, green: 0.35, blue: 0.3)
        case .booting: return Color(red: 0.45, green: 0.65, blue: 0.85)
        default: return Color(red: 0.35, green: 0.85, blue: 1.0)
        }
    }

    private var stateLabel: String {
        switch model.state {
        case .booting: return "AVVIO"
        case .listening: return model.asleep ? "A RIPOSO · «SVEGLIA JARVIS»" : "IN ASCOLTO"
        case .hearing: return "TI SENTO"
        case .thinking: return model.detail.isEmpty ? "ELABORAZIONE" : model.detail.uppercased()
        case .speaking: return "J.A.R.V.I.S."
        case .approval: return "CONFERMA: SÌ O NO"
        case .error: return "ATTENZIONE"
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                ZStack {
                    reactor(time: t)
                    orbits(time: t)
                }
            }
            .frame(width: 210, height: 210)
            .help("Clic: interrompi · trascina per spostare")

            VStack(spacing: 4) {
                Text(stateLabel)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(2)
                    .foregroundStyle(tint)
                if !crew.agents.isEmpty {
                    Text(crew.hudSummary)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .tracking(1.5)
                        .foregroundStyle(.white.opacity(0.55))
                }
                if !model.caption.isEmpty {
                    Text(model.caption)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(.white.opacity(0.92))
                        .multilineTextAlignment(.center)
                        .lineLimit(6)
                        .truncationMode(.head)
                }
                if model.conferma { pulsanti }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: 320)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black.opacity(0.62))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(tint.opacity(0.35), lineWidth: 1))
            )
        }
        .padding(10)
        .frame(width: 360, height: 400, alignment: .bottom)
    }

    /// Sì / No per le conferme: valgono quanto la risposta a voce.
    private var pulsanti: some View {
        HStack(spacing: 10) {
            pulsante("No", colore: Color(red: 1.0, green: 0.35, blue: 0.3), risposta: false)
            pulsante("Sì", colore: Color(red: 0.3, green: 0.85, blue: 0.5), risposta: true)
        }
        .padding(.top, 6)
        .background(GeometryReader { g in Color.clear.preference(key: RettangoloPulsanti.self, value: g.frame(in: .global)) })
        .onPreferenceChange(RettangoloPulsanti.self) { model.rettangoloPulsanti = $0 }
        .onDisappear { model.rettangoloPulsanti = .zero }
    }

    private func pulsante(_ titolo: String, colore: Color, risposta: Bool) -> some View {
        Button { model.onRisposta?(risposta) } label: {
            Text(titolo)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 88, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(colore.opacity(0.85)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Una sfera per agente in orbita attorno al reattore; i sottoagenti le girano attorno come satelliti.
    @ViewBuilder
    private func orbits(time t: Double) -> some View {
        let list = crew.agents
        if !list.isEmpty {
            ZStack {
                Circle()
                    .stroke(tint.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [2, 5]))
                    .frame(width: orbit * 2, height: orbit * 2)
                ForEach(Array(list.enumerated()), id: \.element.id) { i, agent in
                    let phase = Double(i) / Double(list.count) * 2 * .pi
                    let angle = agent.isVerifier ? -t * 0.9 : phase + t * 0.55
                    let r = agent.isVerifier ? orbit - 16 : orbit
                    AgentOrb(agent: agent, time: t)
                        .offset(x: cos(angle) * r, y: sin(angle) * r)
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func reactor(time t: Double) -> some View {
        // Tutto il reattore si espande e si contrae col volume: la tua voce mentre ascolta, la sua mentre parla.
        let active = model.state == .speaking || model.state == .hearing || model.state == .listening
        let level = active ? model.level : 0
        let size = 1 + level * 0.38 + 0.025 * sin(t * 2)
        let pulse = 1 + level * 0.18
        let spin = model.state == .thinking || model.state == .booting ? t * 140 : t * 18
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0.0)], center: .center, startRadius: 4, endRadius: 60))
                .scaleEffect(pulse * 1.1)
            Circle()
                .stroke(tint.opacity(0.25), lineWidth: 1)
                .frame(width: 104, height: 104)
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(tint.opacity(0.85), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 5]))
                .frame(width: 92, height: 92)
                .rotationEffect(.degrees(spin))
            Circle()
                .trim(from: 0, to: 0.35)
                .stroke(tint.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(width: 78, height: 78)
                .rotationEffect(.degrees(-spin * 1.6))
            Circle()
                .fill(RadialGradient(colors: [.white, tint, tint.opacity(0.2)], center: .center, startRadius: 1, endRadius: 26))
                .frame(width: 44, height: 44)
                .scaleEffect(pulse)
                .shadow(color: tint, radius: 14 + level * 10)
        }
        .scaleEffect(size)
        .animation(.easeOut(duration: 0.08), value: model.level)
    }
}

struct AgentOrb: View {
    let agent: AgentState
    let time: Double

    private var color: Color {
        if agent.isVerifier { return Color(red: 1.0, green: 0.8, blue: 0.35) }
        switch agent.status {
        case .done: return Color(red: 0.45, green: 1.0, blue: 0.7)
        case .failed: return Color(red: 1.0, green: 0.4, blue: 0.35)
        case .cancelled: return Color.white.opacity(0.35)
        case .queued, .running: return Color(red: 0.35, green: 0.85, blue: 1.0)
        }
    }

    var body: some View {
        let running = agent.status == .running
        let size: CGFloat = agent.isVerifier ? 12 : 10
        let subs = min(agent.subagentsActive, 8)
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [.white, color, color.opacity(0.25)], center: .center, startRadius: 0, endRadius: size * 0.6))
                .frame(width: size, height: size)
                .shadow(color: color, radius: running ? 6 : 2)
                .scaleEffect(running ? 1 + 0.14 * sin(time * 4 + Double(agent.id.hashValue % 7)) : 1)
                .opacity(agent.status == .queued ? 0.4 : 1)
            ForEach(0..<subs, id: \.self) { k in
                let a = time * 2.6 + Double(k) / Double(max(subs, 1)) * 2 * .pi
                Circle()
                    .fill(color.opacity(0.9))
                    .frame(width: 4, height: 4)
                    .shadow(color: color, radius: 2)
                    .offset(x: cos(a) * (size * 0.5 + 6), y: sin(a) * (size * 0.5 + 6))
            }
        }
    }
}

/// Vista che riceve i clic: un clic fermo è un tocco (interrompe), un trascinamento sposta la sfera.
final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    var onTap: (() -> Void)?
    /// True se il punto (coordinate della vista, origine in alto a sinistra) cade su un pulsante SwiftUI:
    /// quel clic va ai pulsanti invece di diventare tocco o trascinamento.
    var suPulsante: ((CGPoint) -> Bool)?
    private var downPoint: NSPoint?
    private var dragged = false
    private var aiPulsanti = false

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let alto = isFlipped ? p : CGPoint(x: p.x, y: bounds.height - p.y)
        if suPulsante?(alto) == true {
            aiPulsanti = true
            super.mouseDown(with: event)
            return
        }
        aiPulsanti = false
        downPoint = event.locationInWindow
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        if aiPulsanti { super.mouseDragged(with: event); return }
        guard let start = downPoint, !dragged else { return }
        let p = event.locationInWindow
        if hypot(p.x - start.x, p.y - start.y) > 3 {
            dragged = true
            window?.performDrag(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if aiPulsanti { aiPulsanti = false; super.mouseUp(with: event); return }
        if !dragged { onTap?() }
        downPoint = nil
        dragged = false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Pannello trasparente, sempre in primo piano, presente in tutte le Scrivanie; ricorda dove l'hai lasciato.
final class HUDPanel: NSPanel, NSWindowDelegate {
    private static let originKey = "jarvis.hud.origin"

    init(model: HUDModel, crew: AgentManager, onTap: @escaping () -> Void) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isMovable = true
        hidesOnDeactivate = false
        delegate = self
        let host = DraggableHostingView(rootView: HUDView(model: model, crew: crew))
        host.onTap = onTap
        host.suPulsante = { [weak model] p in model.map { $0.conferma && $0.rettangoloPulsanti.contains(p) } ?? false }
        host.wantsLayer = true
        host.layer?.backgroundColor = .clear
        contentView = host
        restorePosition()
    }

    private func restorePosition() {
        if let saved = UserDefaults.standard.string(forKey: Self.originKey) {
            let p = NSPointFromString(saved)
            if NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -60, dy: -60).contains(p) }) {
                setFrameOrigin(p)
                return
            }
        }
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            setFrameOrigin(NSPoint(x: f.maxX - 370, y: f.minY + 10))
        }
    }

    func windowDidMove(_ notification: Notification) {
        UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: Self.originKey)
    }

    override var canBecomeKey: Bool { false }
}
