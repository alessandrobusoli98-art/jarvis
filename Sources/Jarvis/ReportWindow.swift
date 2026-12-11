import SwiftUI
import AppKit

// MARK: palette

private enum Palette {
    static let cyan = Color(red: 0.35, green: 0.85, blue: 1.0)
    static let green = Color(red: 0.45, green: 1.0, blue: 0.7)
    static let amber = Color(red: 1.0, green: 0.74, blue: 0.3)
    static let violet = Color(red: 0.68, green: 0.55, blue: 1.0)
    static let red = Color(red: 1.0, green: 0.42, blue: 0.38)
    static let text = Color.white.opacity(0.92)
    static let muted = Color.white.opacity(0.55)
}

// MARK: finestra

/// Finestra del resoconto: vetro scuro sopra la Scrivania, sintesi in alto e lavori espandibili sotto.
final class ReportWindowController: NSObject, NSWindowDelegate {
    private static var open: [ReportWindowController] = []
    private let window: NSWindow

    static func show(_ report: BatchReport) {
        let c = ReportWindowController(report: report)
        open.append(c)
        NSApp.activate(ignoringOtherApps: true)
        c.window.makeKeyAndOrderFront(nil)
    }

    private init(report: BatchReport) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Resoconto di Jarvis"
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 760, height: 520)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let root = ZStack {
            GlassBackground()
            ReportView(report: report)
        }
        window.contentView = NSHostingView(rootView: root)
        window.center()
    }

    func windowWillClose(_ notification: Notification) {
        Self.open.removeAll { $0 === self }
    }
}

private struct GlassBackground: View {
    var body: some View {
        ZStack {
            VisualEffect()
            // Bagliori morbidi agli angoli, nei colori del reattore.
            RadialGradient(colors: [Palette.cyan.opacity(0.22), .clear], center: .topLeading, startRadius: 10, endRadius: 520)
            RadialGradient(colors: [Palette.violet.opacity(0.16), .clear], center: .bottomTrailing, startRadius: 10, endRadius: 560)
            LinearGradient(colors: [Color.black.opacity(0.25), Color.black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}

private struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: contenuto

private struct Point: Identifiable {
    let id = UUID()
    let text: String
    let tag: String
}

struct ReportView: View {
    let report: BatchReport
    @State private var expanded: Set<String> = []

    private var agents: [AgentState] { report.agents.filter { $0.status != .cancelled } }
    private var cancelled: [AgentState] { report.agents.filter { $0.status == .cancelled } }

    private func check(_ id: String) -> Verification.Check? { report.verification?.verifiche.first { $0.id == id } }

    private var completed: [Point] {
        agents.filter { $0.status == .done }.map { Point(text: $0.report?.sintesi ?? "", tag: $0.title) }
    }

    private var toReview: [Point] {
        var out: [Point] = []
        for a in agents {
            if a.status == .failed { out.append(Point(text: "Non portato a termine: \(a.report?.sintesi ?? "")", tag: a.title)) }
            for p in a.report?.daRivedere ?? [] { out.append(Point(text: p, tag: a.title)) }
            if let c = check(a.id), !c.verificato { out.append(Point(text: "Verifica non superata: \(c.nota)", tag: a.title)) }
        }
        for p in report.verification?.daRivedere ?? [] { out.append(Point(text: p, tag: "Verifica")) }
        return out
    }

    private var toDeepen: [Point] {
        var out: [Point] = []
        for a in agents { for p in a.report?.daApprofondire ?? [] { out.append(Point(text: p, tag: a.title)) } }
        for p in report.verification?.daApprofondire ?? [] { out.append(Point(text: p, tag: "Verifica")) }
        return out
    }

    private var headline: String {
        if let s = report.verification?.sintesi, !s.isEmpty { return s }
        let done = agents.filter { $0.status == .done }.count
        return done == agents.count ? "Tutti i compiti sono stati portati a termine." : "\(done) compiti su \(agents.count) portati a termine."
    }

    private var when: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "EEEE d MMMM, HH:mm"
        let minutes = max(1, Int(report.endedAt.timeIntervalSince(report.startedAt) / 60))
        return "\(f.string(from: report.endedAt).capitalized) · \(minutes) min di lavoro · \(agents.count) agenti"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                stats
                HStack(alignment: .top, spacing: 14) {
                    Column(title: "Portati a termine", icon: "checkmark.seal.fill", color: Palette.green, points: completed,
                           empty: "Nessun compito concluso.")
                    Column(title: "Da rivedere", icon: "exclamationmark.triangle.fill", color: Palette.amber, points: toReview,
                           empty: "Niente da rivedere.")
                    Column(title: "Da approfondire", icon: "scope", color: Palette.violet, points: toDeepen,
                           empty: "Niente da approfondire.")
                }
                agentsSection
            }
            .padding(.horizontal, 34)
            .padding(.top, 44)
            .padding(.bottom, 34)
        }
        .scrollIndicators(.hidden)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            ReactorBadge()
            VStack(alignment: .leading, spacing: 6) {
                Text("J.A.R.V.I.S. · RESOCONTO OPERATIVO")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .tracking(2.5)
                    .foregroundStyle(Palette.cyan)
                Text(headline)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(when)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
        }
    }

    private var stats: some View {
        let done = agents.filter { $0.status == .done }.count
        let verified = report.verification?.verifiche.filter(\.verificato).count
        return HStack(spacing: 12) {
            Stat(value: "\(done)/\(agents.count)", label: "COMPLETATI", color: Palette.green)
            Stat(value: "\(toReview.count)", label: "DA RIVEDERE", color: Palette.amber)
            Stat(value: "\(toDeepen.count)", label: "DA APPROFONDIRE", color: Palette.violet)
            Stat(value: verified.map { "\($0)/\(agents.count)" } ?? "—", label: "VERIFICATI", color: Palette.cyan)
            Stat(value: "\(agents.reduce(0) { $0 + $1.subagentsTotal })", label: "SOTTOAGENTI", color: .white)
        }
    }

    private var agentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("LAVORI DEGLI AGENTI")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .tracking(2.5)
                    .foregroundStyle(Palette.muted)
                Spacer()
                Button {
                    withAnimation(.spring(duration: 0.35)) {
                        expanded = expanded.count == agents.count ? [] : Set(agents.map(\.id))
                    }
                } label: {
                    Label(expanded.count == agents.count ? "Comprimi tutto" : "Espandi tutto",
                          systemImage: expanded.count == agents.count ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                }
                .buttonStyle(GlassButton())
            }
            ForEach(agents) { a in
                AgentCard(agent: a, check: check(a.id), expanded: expanded.contains(a.id)) {
                    withAnimation(.spring(duration: 0.35)) {
                        if expanded.contains(a.id) { expanded.remove(a.id) } else { expanded.insert(a.id) }
                    }
                }
            }
            if !cancelled.isEmpty {
                Text("Annullati: " + cancelled.map(\.title).joined(separator: ", "))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
        }
    }
}

// MARK: componenti

private struct ReactorBadge: View {
    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle().fill(RadialGradient(colors: [Palette.cyan.opacity(0.5), .clear], center: .center, startRadius: 2, endRadius: 34))
                Circle().trim(from: 0, to: 0.7)
                    .stroke(Palette.cyan.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 4]))
                    .frame(width: 46, height: 46)
                    .rotationEffect(.degrees(t * 25))
                Circle().fill(RadialGradient(colors: [.white, Palette.cyan, Palette.cyan.opacity(0.2)], center: .center, startRadius: 1, endRadius: 12))
                    .frame(width: 20, height: 20)
                    .shadow(color: Palette.cyan, radius: 10)
            }
            .frame(width: 64, height: 64)
        }
    }
}

private struct Stat: View {
    let value: String
    let label: String
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .shadow(color: color.opacity(0.5), radius: 8)
            Text(label)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .tracking(1.6)
                .foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .glassCard(radius: 16)
    }
}

private struct Column: View {
    let title: String
    let icon: String
    let color: Color
    let points: [Point]
    let empty: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(color)
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .tracking(1.8)
                    .foregroundStyle(Palette.text)
                Spacer()
                Text("\(points.count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(color)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(color.opacity(0.14)))
            }
            if points.isEmpty {
                Text(empty).font(.system(size: 12.5)).foregroundStyle(Palette.muted)
            }
            ForEach(points) { p in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Circle().fill(color).frame(width: 5, height: 5).shadow(color: color, radius: 3)
                        .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 4 }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.tag.uppercased())
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .tracking(1.2)
                            .foregroundStyle(color.opacity(0.8))
                        Text(p.text)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(18)
        .glassCard(radius: 20, accent: color)
    }
}

private struct AgentCard: View {
    let agent: AgentState
    let check: Verification.Check?
    let expanded: Bool
    let toggle: () -> Void

    private var report: AgentReport { agent.report ?? AgentReport() }
    private var color: Color {
        switch agent.status {
        case .done: return report.esito == "parziale" ? Palette.amber : Palette.green
        case .failed: return Palette.red
        default: return Palette.muted
        }
    }
    private var esito: String {
        agent.status == .failed ? "NON CONCLUSO" : report.esito.uppercased()
    }
    private var duration: String {
        guard let s = agent.startedAt, let e = agent.endedAt else { return "" }
        let m = Int(e.timeIntervalSince(s) / 60)
        return m < 1 ? "<1 min" : "\(m) min"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Circle().fill(color).frame(width: 9, height: 9).shadow(color: color, radius: 5)
                Text(agent.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Text(agent.id.uppercased())
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                Chip(text: esito, color: color)
                if let check {
                    Chip(text: check.verificato ? "VERIFICATO" : "DA CONTROLLARE",
                         color: check.verificato ? Palette.cyan : Palette.amber,
                         icon: check.verificato ? "checkmark.shield" : "exclamationmark.shield")
                }
                Spacer()
                if !duration.isEmpty {
                    Text(duration).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                }
                Button(action: toggle) {
                    Label(expanded ? "Riduci" : "Dettagli", systemImage: expanded ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(GlassButton())
            }
            Text(report.sintesi.isEmpty ? "Nessuna sintesi." : report.sintesi)
                .font(.system(size: 13))
                .foregroundStyle(Palette.text.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if expanded { details.transition(.opacity.combined(with: .move(edge: .top))) }
        }
        .padding(18)
        .glassCard(radius: 18)
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let check, !check.nota.isEmpty {
                InfoSection(title: "Esito della verifica", color: check.verificato ? Palette.cyan : Palette.amber, items: [check.nota])
            }
            InfoSection(title: "Fatto", color: Palette.green, items: report.fatto)
            InfoSection(title: "Problemi e punti da rivedere", color: Palette.amber, items: report.daRivedere)
            InfoSection(title: "Da approfondire", color: Palette.violet, items: report.daApprofondire)
            if !report.dettaglio.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(text: "Analisi completa", color: Palette.cyan)
                    Markdown(text: report.dettaglio)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.28)))
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(text: "Istruzioni ricevute", color: Palette.muted)
                Text(agent.brief)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if !report.file.isEmpty || agent.sessionId != nil {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(text: "File e sessione", color: Palette.cyan)
                    ForEach(report.file, id: \.self) { path in
                        HStack(spacing: 10) {
                            Image(systemName: "doc.text").foregroundStyle(Palette.cyan)
                            Text(path)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Palette.text)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Apri") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.buttonStyle(GlassButton())
                            Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                                .buttonStyle(GlassButton())
                        }
                    }
                    if let sid = agent.sessionId {
                        Button {
                            Terminal.resume(sessionId: sid)
                        } label: {
                            Label("Continua questo lavoro in Terminale", systemImage: "terminal")
                        }
                        .buttonStyle(GlassButton())
                    }
                }
            }
        }
        .padding(.top, 4)
    }
}

private struct InfoSection: View {
    let title: String
    let color: Color
    let items: [String]
    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                SectionTitle(text: title, color: color)
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("›").foregroundStyle(color)
                        Text(item)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

private struct SectionTitle: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .tracking(1.8)
            .foregroundStyle(color)
    }
}

private struct Chip: View {
    let text: String
    let color: Color
    var icon: String? = nil
    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 9, weight: .semibold)) }
            Text(text).font(.system(size: 9.5, weight: .semibold, design: .monospaced)).tracking(1.1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.12)))
        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 0.8))
    }
}

/// Markdown semplice: titoli ed elenchi riga per riga, grassetto/corsivo/codice con AttributedString.
private struct Markdown: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                line(raw)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func line(_ raw: String) -> some View {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty {
            Spacer().frame(height: 2)
        } else if s.hasPrefix("#") {
            inline(s.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Palette.text)
                .padding(.top, 4)
        } else if s.hasPrefix("- ") || s.hasPrefix("* ") || s.hasPrefix("• ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(Palette.cyan)
                inline(String(s.dropFirst(2))).font(.system(size: 12.5)).foregroundStyle(Palette.text.opacity(0.88))
            }
            .padding(.leading, raw.hasPrefix("  ") ? 16 : 0)
        } else {
            inline(s).font(.system(size: 12.5)).foregroundStyle(Palette.text.opacity(0.88))
        }
    }

    private func inline(_ s: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let a = try? AttributedString(markdown: s, options: opts) { return Text(a) }
        return Text(s)
    }
}

private struct GlassButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.08)))
            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.8))
            .contentShape(Capsule())
    }
}

private extension View {
    func glassCard(radius: CGFloat, accent: Color? = nil) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(LinearGradient(colors: [Color.white.opacity(0.07), (accent ?? .white).opacity(0.02)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(LinearGradient(colors: [Color.white.opacity(0.22), (accent ?? .white).opacity(0.06)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9)
                )
                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        )
    }
}

// MARK: Terminale

enum Terminal {
    /// Riapre la sessione dell'agente in Terminale, per approfondire con Claude Code.
    static func resume(sessionId: String) {
        let safe = sessionId.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let script = "tell application \"Terminal\"\nactivate\ndo script \"cd ~ && claude --resume \(safe)\"\nend tell"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if let err { Log.write("Terminale non aperto: \(err)") }
    }
}
