import SwiftUI
import AppKit

// Pannello del centro di controllo: l'elenco della categoria scelta e, a un clic, il dettaglio di una voce.

/// Categoria mostrata nel pannello. Sessioni, punti da rivedere e storico riguardano tutto il lavoro recente;
/// le altre il resoconto in primo piano.
enum ControlPanelKind: Hashable {
    case sessions, review, history
    case completed, reportReview, deepen, verified

    var title: String {
        switch self {
        case .sessions: return "Sessioni attive"
        case .review, .reportReview: return "Da rivedere"
        case .history: return "Resoconti precedenti"
        case .completed: return "Completati"
        case .deepen: return "Da approfondire"
        case .verified: return "Verificati"
        }
    }
    var icon: String {
        switch self {
        case .sessions: return "terminal"
        case .review, .reportReview: return "checklist"
        case .history: return "clock.arrow.circlepath"
        case .completed: return "checkmark.circle"
        case .deepen: return "scope"
        case .verified: return "checkmark.shield"
        }
    }
    var color: Color {
        switch self {
        case .sessions, .deepen: return Palette.violet
        case .review, .reportReview: return Palette.amber
        case .history, .verified: return Palette.cyan
        case .completed: return Palette.green
        }
    }
}

/// Voce aperta nel pannello.
private enum PanelDetail {
    /// Un compito (o la verifica finale, se `agentId` manca) con l'eventuale punto da cui si è partiti.
    case work(report: BatchReport, agentId: String?, point: String?, review: ReviewItem?)
    case session(CodeSession)
}

struct ControlPanel: View {
    let kind: ControlPanelKind
    @ObservedObject var model: DashboardModel
    let report: BatchReport?
    let close: () -> Void
    let showReport: (URL) -> Void

    @State private var detail: PanelDetail?
    /// Punti spuntati da quando il pannello è aperto: restano in elenco, così un clic sbagliato si annulla.
    @State private var justReviewed: Set<String> = []
    @State private var showClosed = false
    @State private var exchange: [SessionExcerpt.Line]?

    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "EEE d MMM · HH:mm"; return f
    }()
    private static let when: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.locale = Locale(identifier: "it_IT"); f.unitsStyle = .short; return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 14)
            Rectangle().fill(Color.white.opacity(0.09)).frame(height: 0.8)
            // Alto quanto il contenuto; oltre lo spazio disponibile, scorre.
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }.id(detail == nil)
            }
        }
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(red: 0.06, green: 0.08, blue: 0.12).opacity(0.74)))
        .glassCard(radius: 22, accent: kind.color)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .stroke(LinearGradient(colors: [Color.white.opacity(0.26), kind.color.opacity(0.22)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9))
        .shadow(color: .black.opacity(0.45), radius: 40, y: 18)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let detail { detailView(detail) } else { list }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: intestazione

    private var header: some View {
        HStack(spacing: 12) {
            if detail != nil {
                Button(action: back) { Label("Indietro", systemImage: "chevron.left") }
                    .buttonStyle(GlassButton())
            }
            Image(systemName: kind.icon).font(.system(size: 15, weight: .medium)).foregroundStyle(kind.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
                Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Palette.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            if detail == nil, isReview {
                let open = reviewItems.filter { !model.reviewed.contains($0.key) }
                if open.count > 1 {
                    Button("Segna tutto come rivisto") {
                        withAnimation(.easeOut(duration: 0.2)) {
                            justReviewed.formUnion(open.map(\.key))
                            model.markReviewed(open)
                        }
                    }
                    .buttonStyle(GlassButton())
                }
            }
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).padding(.vertical, 2) }
                .buttonStyle(GlassButton())
                .help("Chiudi (Esc)")
                .accessibilityLabel("Chiudi")
        }
        .background {
            // Esc: dal dettaglio torna all'elenco, dall'elenco chiude.
            Button("", action: { detail == nil ? close() : back() })
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var subtitle: String {
        switch kind {
        case .sessions: return "Claude Code nelle cartelle dei progetti"
        case .review: return "Punti segnalati negli ultimi 7 giorni"
        case .history: return "Un clic lo porta in primo piano"
        default: return report.map { "Resoconto di " + Self.stamp.string(from: $0.endedAt) } ?? ""
        }
    }

    private func show(_ d: PanelDetail) {
        exchange = nil
        withAnimation(.easeOut(duration: 0.2)) { detail = d }
    }

    private func back() {
        withAnimation(.easeOut(duration: 0.2)) { detail = nil }
    }

    // MARK: elenchi

    @ViewBuilder private var list: some View {
        switch kind {
        case .sessions: sessionList
        case .review, .reportReview: reviewList
        case .history: historyList
        case .completed: completedList
        case .deepen: deepenList
        case .verified: verifiedList
        }
    }

    private var isReview: Bool { kind == .review || kind == .reportReview }

    /// Per il singolo resoconto tutti i punti; per i 7 giorni quelli aperti e quelli appena spuntati.
    private var reviewItems: [ReviewItem] {
        if kind == .reportReview { return (report?.reviewItems ?? []).filter { model.autoClosure($0) == nil } }
        return model.recentReview.filter { model.autoClosure($0) == nil }.filter { !model.reviewed.contains($0.key) || justReviewed.contains($0.key) }
    }

    @ViewBuilder private var reviewList: some View {
        if reviewItems.isEmpty { empty("Tutto rivisto. Niente in sospeso.") }
        if kind == .review {
            // Sette giorni di lavori: i punti si leggono compito per compito, dal più recente.
            ForEach(ReviewGroup.make(reviewItems)) { g in
                HStack(spacing: 8) {
                    SectionTitle(text: g.tag, color: Palette.amber)
                    Text("\(Self.stamp.string(from: g.date)) · \(g.items.count)").font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
                .padding(.top, 8)
                ForEach(g.items) { checkRow($0, grouped: true) }
            }
        } else {
            ForEach(reviewItems) { checkRow($0) }
        }
        closedByJarvis(kind == .review ? model.recentAutoClosed : (report?.reviewItems ?? []).filter { model.autoClosure($0) != nil })
    }

    private func checkRow(_ item: ReviewItem, closure: ChiusuraAutomatica? = nil, grouped: Bool = false) -> some View {
        let done = model.reviewed.contains(item.key)
        let color = item.kind == .approfondire ? Palette.violet : Palette.amber
        // Nell'elenco misto le voci dell'altra categoria si riconoscono dall'etichetta.
        let tag = kind == .review && item.kind == .approfondire ? "Da approfondire · \(item.tag)" : item.tag
        return HStack(alignment: .top, spacing: 4) {
            Button { toggle(item) } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16)).foregroundStyle(done ? Palette.green : color)
                    .frame(width: 34, height: 40)
            }
            .buttonStyle(SelectorStyle(color: Palette.green, radius: 10, lifts: false))
            .help(closure != nil ? "Riapri la voce" : done ? "Segna come ancora aperta" : "Segna come rivisto")
            .accessibilityLabel(closure != nil ? "Riapri la voce" : done ? "Rivisto" : "Segna come rivisto")
            PanelRow(tag: grouped ? nil : tag, text: item.text, color: color, note: closure?.motivo) { show(detail(for: item)) }
                .opacity(done && closure == nil ? 0.5 : 1)
        }
    }

    /// Voci spuntate da Jarvis a fine giro, con il motivo. Un clic sulla spunta le riapre.
    @ViewBuilder private func closedByJarvis(_ items: [ReviewItem]) -> some View {
        if !items.isEmpty {
            Button { withAnimation(.easeOut(duration: 0.2)) { showClosed.toggle() } } label: {
                HStack(spacing: 8) {
                    SectionTitle(text: "Chiuse da Jarvis · \(items.count)", color: Palette.green)
                    Image(systemName: showClosed ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showClosed ? "Nascondi le voci chiuse da Jarvis" : "Mostra le voci chiuse da Jarvis e il motivo")
            .padding(.top, 8)
            if showClosed { ForEach(items) { checkRow($0, closure: model.autoClosure($0)) } }
        }
    }

    private func toggle(_ item: ReviewItem) {
        withAnimation(.easeOut(duration: 0.2)) {
            justReviewed.insert(item.key)
            model.toggleReviewed(item)
        }
    }

    private func detail(for item: ReviewItem) -> PanelDetail {
        let source = kind != .review ? report : model.reports.first { $0.report.endedAt == item.date }?.report
        return .work(report: source ?? BatchReport(startedAt: item.date, endedAt: item.date, agents: [], verification: nil),
                     agentId: item.agentId, point: item.text, review: item)
    }

    @ViewBuilder private var deepenList: some View {
        let items = report?.deepenItems ?? []
        let open = items.filter { model.autoClosure($0) == nil }
        if open.isEmpty { empty(items.isEmpty ? "Nessun aspetto da approfondire in questo resoconto." : "Niente più da approfondire in questo resoconto.") }
        ForEach(open) { checkRow($0) }
        closedByJarvis(items.filter { model.autoClosure($0) != nil })
    }

    private var agents: [AgentState] { (report?.agents ?? []).filter { $0.status != .cancelled } }

    @ViewBuilder private var completedList: some View {
        let done = agents.filter { $0.status == .done }, rest = agents.filter { $0.status != .done }
        if done.isEmpty { empty("Nessun compito portato a termine in questo resoconto.") }
        ForEach(done) { a in
            agentRow(a, text: a.report?.sintesi, color: a.report?.esito == "parziale" ? Palette.amber : Palette.green,
                     chip: a.report?.esito == "parziale" ? "PARZIALE" : nil)
        }
        if !rest.isEmpty {
            SectionTitle(text: "Non portati a termine", color: Palette.red).padding(.top, 8)
            ForEach(rest) { a in agentRow(a, text: a.report?.sintesi, color: Palette.red) }
        }
    }

    @ViewBuilder private var verifiedList: some View {
        let checks = report?.verification?.verifiche ?? []
        let ok = agents.filter { a in checks.contains { $0.id == a.id && $0.verificato } }
        let rest = agents.filter { a in !ok.contains { $0.id == a.id } }
        if ok.isEmpty { empty("Nessun compito ha superato la verifica in questo resoconto.") }
        ForEach(ok) { a in agentRow(a, text: checks.first { $0.id == a.id }?.nota, color: Palette.cyan) }
        if !rest.isEmpty {
            SectionTitle(text: "Da controllare", color: Palette.amber).padding(.top, 8)
            ForEach(rest) { a in
                agentRow(a, text: checks.first { $0.id == a.id }?.nota ?? "Nessun esito dalla verifica finale.", color: Palette.amber)
            }
        }
    }

    private func agentRow(_ a: AgentState, text: String?, color: Color, chip: String? = nil) -> some View {
        PanelRow(title: a.title, text: text?.isEmpty == false ? text! : "Nessuna sintesi.", color: color, chip: chip) {
            if let report { show(.work(report: report, agentId: a.id, point: nil, review: nil)) }
        }
    }

    @ViewBuilder private var sessionList: some View {
        let active = model.sessions.filter(\.active), saved = model.sessions.filter { !$0.active }
        if active.isEmpty { empty("Nessuna sessione attiva nei progetti.") }
        ForEach(active) { sessionRow($0) }
        if !saved.isEmpty {
            SectionTitle(text: "Recenti, da riprendere", color: Palette.muted).padding(.top, 8)
            ForEach(saved) { sessionRow($0) }
        }
    }

    private func sessionRow(_ s: CodeSession) -> some View {
        PanelRow(title: s.title, text: "\(s.project) · \(Self.state(s))", color: s.dotColor, pulses: s.isWorking) { show(.session(s)) }
    }

    private static func state(_ s: CodeSession) -> String {
        s.active ? s.stateLabel : when.localizedString(for: s.date, relativeTo: Date())
    }

    @ViewBuilder private var historyList: some View {
        if model.reports.isEmpty { empty("Ancora nessun resoconto salvato.") }
        ForEach(model.reports, id: \.url) { entry in
            let r = entry.report
            let open = r.reviewItems.filter { !model.reviewed.contains($0.key) }.count
            PanelRow(tag: Self.stamp.string(from: r.endedAt), text: r.headline, color: Palette.cyan,
                     chip: open > 0 ? "\(open) DA RIVEDERE" : nil, chipColor: Palette.amber,
                     selected: r.endedAt == report?.endedAt) { showReport(entry.url) }
        }
    }

    private func empty(_ text: String) -> some View {
        Label(text, systemImage: "tray")
            .font(.system(size: 13)).foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
    }

    // MARK: dettaglio

    @ViewBuilder private func detailView(_ d: PanelDetail) -> some View {
        switch d {
        case let .work(report, agentId, point, review):
            VStack(alignment: .leading, spacing: 16) {
                if let point { pointCard(point, review: review) }
                if let agentId, let a = report.agents.first(where: { $0.id == agentId }) {
                    AgentCard(agent: a, check: report.verification?.verifiche.first { $0.id == a.id }, expanded: true, toggle: nil)
                } else if let v = report.verification, !v.sintesi.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(text: "Verifica finale", color: Palette.cyan)
                        Text(v.sintesi).font(.system(size: 13)).foregroundStyle(Palette.text)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading).glassCard(radius: 18)
                }
            }
        case let .session(s): sessionDetail(s)
        }
    }

    private func pointCard(_ text: String, review: ReviewItem?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let review {
                let done = model.reviewed.contains(review.key)
                let closure = model.autoClosure(review)
                if let closure {
                    VStack(alignment: .leading, spacing: 5) {
                        SectionTitle(text: "Chiusa da Jarvis · " + Self.stamp.string(from: closure.quando), color: Palette.green)
                        Text(closure.motivo).font(.system(size: 13)).foregroundStyle(Palette.text)
                        Text("Prova: " + closure.prova).font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                Button { toggle(review) } label: {
                    if closure != nil { Label("Riapri la voce", systemImage: "arrow.uturn.backward") }
                    else { Label(done ? "Rivisto" : "Segna come rivisto", systemImage: done ? "checkmark.circle.fill" : "circle") }
                }
                .buttonStyle(GlassButton())
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(kind.color.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(kind.color.opacity(0.3), lineWidth: 0.9))
    }

    private func sessionDetail(_ s: CodeSession) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                PulseDot(color: s.dotColor, active: s.isWorking)
                Text(s.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Chip(text: (s.active ? s.stateLabel : "salvata").uppercased(), color: s.dotColor)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(s.cwd).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                Text((s.active ? "Avviata " : "Ultima attività ") + Self.when.localizedString(for: s.date, relativeTo: Date()))
                    .font(.system(size: 12))
            }
            .foregroundStyle(Palette.muted)
            if let exchange {
                if !exchange.isEmpty { SectionTitle(text: "Ultimi messaggi", color: Palette.violet) }
                ForEach(Array(exchange.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(line.fromUser ? "Tu" : "Claude").font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(line.fromUser ? Palette.cyan : Palette.violet).frame(width: 48, alignment: .leading)
                        Text(line.text).font(.system(size: 12.5)).foregroundStyle(Palette.text.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
            HStack(spacing: 8) {
                // Le sessioni aperte in un terminale sono già sullo schermo: riprenderle ne farebbe una copia.
                if let id = s.bgId {
                    Button { Terminal.attach(id: id) } label: { Label("Apri in Terminale", systemImage: "terminal") }
                } else if !s.active {
                    Button { Terminal.resume(sessionId: s.sessionId, cwd: s.cwd) } label: { Label("Riprendi in Terminale", systemImage: "terminal") }
                } else {
                    Text("È già aperta in una finestra di Terminale o dell'editor.").font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: s.cwd)) } label: { Label("Cartella", systemImage: "folder") }
            }
            .buttonStyle(GlassButton())
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 18, accent: Palette.violet)
        .task(id: s.id) {
            let id = s.sessionId
            exchange = await Task.detached(priority: .userInitiated) { SessionExcerpt.last(sessionId: id) }.value
        }
    }
}

/// Riga di un elenco: tutta cliccabile, apre il dettaglio.
private struct PanelRow: View {
    var tag: String? = nil
    var title: String? = nil
    let text: String
    let color: Color
    var chip: String? = nil
    var chipColor: Color? = nil
    /// Motivo della chiusura automatica.
    var note: String? = nil
    var pulses = false
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                if title != nil { PulseDot(color: color, active: pulses) }
                VStack(alignment: .leading, spacing: 4) {
                    if let tag {
                        Text(tag.uppercased()).font(.system(size: 9.5, weight: .semibold, design: .monospaced)).tracking(1.1)
                            .foregroundStyle(color.opacity(0.85)).lineLimit(1)
                    }
                    if let title {
                        Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    }
                    Text(text).font(.system(size: 12.5)).foregroundStyle(title == nil ? Palette.text : Palette.muted)
                        .multilineTextAlignment(.leading).lineLimit(2)
                    if let note {
                        Label(note, systemImage: "checkmark").font(.system(size: 11.5)).foregroundStyle(Palette.green)
                            .multilineTextAlignment(.leading).lineLimit(3)
                    }
                }
                Spacer(minLength: 8)
                if let chip { Chip(text: chip, color: chipColor ?? color).fixedSize() }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? color.opacity(0.1) : Color.white.opacity(0.05)))
        }
        .buttonStyle(SelectorStyle(color: color, radius: 12, lifts: false))
    }
}

private extension CodeSession {
    var isWorking: Bool { state == "running" || state == "busy" }
    var dotColor: Color { !active ? Palette.muted : isWorking ? Palette.cyan : state == "blocked" ? Palette.amber : Palette.green }
    var stateLabel: String {
        switch state {
        case "running", "busy": return "al lavoro"
        case "idle": return "in attesa"
        case "blocked": return "aspetta te"
        case "done": return "finita"
        default: return state
        }
    }
}

/// Ultimi messaggi di una sessione, letti dalla coda della trascrizione.
enum SessionExcerpt {
    struct Line { let fromUser: Bool; let text: String }

    static func last(sessionId: String, count: Int = 4) -> [Line] {
        let fm = FileManager.default
        let projects = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let file = ((try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [])
            .map { $0.appendingPathComponent("\(sessionId).jsonl") }.first { fm.fileExists(atPath: $0.path) }
        guard let file, let h = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 1_000_000 ? size - 1_000_000 : 0)
        guard let data = try? h.readToEnd() else { return [] }
        return parse(data, count: count)
    }

    static func parse(_ data: Data, count: Int) -> [Line] {
        var out: [Line] = []
        for raw in data.split(separator: 0x0A).reversed() where out.count < count {
            guard let o = try? JSONSerialization.jsonObject(with: Data(raw)) as? [String: Any],
                  let type = o["type"] as? String, type == "user" || type == "assistant",
                  o["isMeta"] as? Bool != true, o["isSidechain"] as? Bool != true,
                  let content = (o["message"] as? [String: Any])?["content"] else { continue }
            let text = content as? String ?? (content as? [[String: Any]] ?? [])
                .filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
            let clean = StepText.excerpt(text, max: 420)
            // Le righe che iniziano con un tag sono messaggi di sistema, non della conversazione.
            guard !clean.isEmpty, !clean.hasPrefix("<") else { continue }
            out.append(Line(fromUser: type == "user", text: clean))
        }
        return out.reversed()
    }
}
