import SwiftUI
import AppKit

// Agenti al lavoro in tempo reale: stato, attività corrente, tempo trascorso e cronologia dei passaggi.

// MARK: contenuto

private enum LiveStatus {
    case queued, working, verifying, done, partial, failed, cancelled

    var label: String {
        switch self {
        case .queued: return "IN CODA"
        case .working: return "IN LAVORO"
        case .verifying: return "IN VERIFICA"
        case .done: return "FINITO"
        case .partial: return "FINITO IN PARTE"
        case .failed: return "ERRORE"
        case .cancelled: return "ANNULLATO"
        }
    }
    var color: Color {
        switch self {
        case .queued: return Palette.muted
        case .working: return Palette.cyan
        case .verifying: return Palette.violet
        case .done: return Palette.green
        case .partial: return Palette.amber
        case .failed: return Palette.red
        case .cancelled: return Palette.muted
        }
    }
    var pulsing: Bool { self == .working || self == .verifying }

    static func of(_ a: AgentState, verifying: Bool) -> LiveStatus {
        switch a.status {
        case .queued: return .queued
        case .running: return a.isVerifier ? .verifying : .working
        case .done: return verifying ? .verifying : (a.report?.esito == "parziale" ? .partial : .done)
        case .failed: return .failed
        case .cancelled: return .cancelled
        }
    }
}

struct LiveSection: View {
    @ObservedObject var crew: AgentManager
    /// Nella dashboard il reattore è già in alto: qui basta il titolo.
    var showBadge = true
    @State private var expanded: Set<String> = []

    private var subtitle: String {
        let queued = crew.agents.filter { $0.status == .queued }.count
        var bits: [String] = []
        let workers = crew.agents.filter { $0.status == .running && !$0.isVerifier }.count
        if workers > 0 || !crew.isVerifying { bits.append(workers == 1 ? "1 agente al lavoro" : "\(workers) agenti al lavoro") }
        if queued > 0 { bits.append("\(queued) in coda") }
        let subs = crew.agents.reduce(0) { $0 + $1.subagentsActive }
        if subs > 0 { bits.append(subs == 1 ? "1 sottoagente attivo" : "\(subs) sottoagenti attivi") }
        if crew.isVerifying { bits.append("verifica finale in corso") }
        return bits.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 18) {
                if showBadge { ReactorBadge() }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        PulseDot(color: Palette.cyan, active: true)
                        Text("J.A.R.V.I.S. · IN TEMPO REALE")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .tracking(2.5)
                            .foregroundStyle(Palette.cyan)
                    }
                    Text(crew.isVerifying ? "Verifica finale in corso" : "Lavori in corso")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Palette.text)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 0)
            }
            ForEach(crew.agents) { a in
                LiveAgentCard(agent: a,
                              status: LiveStatus.of(a, verifying: crew.isUnderVerification(a.id)),
                              expanded: expanded.contains(a.id)) {
                    withAnimation(.spring(duration: 0.35)) {
                        if expanded.contains(a.id) { expanded.remove(a.id) } else { expanded.insert(a.id) }
                    }
                }
            }
        }
    }
}

private struct LiveAgentCard: View {
    let agent: AgentState
    let status: LiveStatus
    let expanded: Bool
    let toggle: () -> Void

    private var steps: [AgentStep] { agent.steps ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                PulseDot(color: status.color, active: status.pulsing)
                Text(agent.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Text(agent.id.uppercased())
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                Chip(text: status.label, color: status.color)
                if agent.subagentsActive > 0 || agent.subagentsTotal > 0 {
                    Chip(text: "SOTTOAGENTI \(agent.subagentsActive)/\(agent.subagentsTotal)", color: Palette.violet,
                         icon: "point.3.connected.trianglepath.dotted")
                }
                Spacer()
                Elapsed(start: agent.startedAt, end: agent.endedAt)
                Button(action: toggle) {
                    Label(expanded ? "Riduci" : "Cronologia", systemImage: expanded ? "chevron.up" : "list.bullet.rectangle")
                }
                .buttonStyle(GlassButton())
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("▸").foregroundStyle(status.color)
                Text(currentActivity)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Palette.text.opacity(0.88))
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            if expanded {
                StepList(steps: steps, follow: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if steps.count > 1 {
                StepList(steps: Array(steps.suffix(3)), follow: false)
            }
        }
        .padding(18)
        .glassCard(radius: 18, accent: status.color)
    }

    private var currentActivity: String {
        switch status {
        case .queued: return "In attesa che si liberi un posto"
        case .verifying where agent.status == .done: return "Risultati sotto verifica finale"
        case .done, .partial: return agent.report?.sintesi.isEmpty == false ? agent.report!.sintesi : "Concluso"
        case .failed: return agent.report?.sintesi ?? "Non portato a termine"
        case .cancelled: return "Annullato"
        default: return agent.activity.isEmpty ? "Al lavoro" : agent.activity
        }
    }
}

/// Tempo trascorso, aggiornato ogni secondo finché l'agente lavora.
struct Elapsed: View {
    let start: Date?
    let end: Date?

    var body: some View {
        if let start {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                Text(Self.format((end ?? tl.date).timeIntervalSince(start)))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                    .monospacedDigit()
            }
        } else {
            Text("--:--").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Palette.muted.opacity(0.6))
        }
    }

    static func format(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// Elenco dei passaggi con ora, icona e testo; se `follow`, scorre da solo all'ultimo.
struct StepList: View {
    let steps: [AgentStep]
    let follow: Bool

    private static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    var body: some View {
        if follow {
            ScrollViewReader { proxy in
                ScrollView {
                    rows.padding(12)
                }
                .frame(maxHeight: 280)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.28)))
                .onAppear { proxy.scrollTo(steps.last?.id, anchor: .bottom) }
                .onChange(of: steps.last?.id) { _, last in
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
        } else {
            rows
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.22)))
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(steps) { st in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(Self.time.string(from: st.at))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Palette.muted)
                    Image(systemName: icon(st.kind))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(color(st.kind))
                        .frame(width: 14)
                    Text(st.text)
                        .font(.system(size: 12, design: st.kind == .text ? .default : .monospaced))
                        .italic(st.kind == .text)
                        .foregroundStyle(st.kind == .text ? Palette.text.opacity(0.75) : Palette.text.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .id(st.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func icon(_ k: AgentStep.Kind) -> String {
        switch k {
        case .status: return "circle.dashed"
        case .tool: return "wrench.and.screwdriver"
        case .text: return "text.bubble"
        case .subagent: return "point.3.connected.trianglepath.dotted"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private func color(_ k: AgentStep.Kind) -> Color {
        switch k {
        case .status: return Palette.green
        case .tool: return Palette.cyan
        case .text: return Palette.muted
        case .subagent: return Palette.violet
        case .error: return Palette.red
        }
    }
}
