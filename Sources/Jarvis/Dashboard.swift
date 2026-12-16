import SwiftUI
import AppKit

// MARK: dati

/// Punto da rivedere preso da un resoconto, spuntabile nella dashboard.
struct ReviewItem: Identifiable, Hashable {
    let key: String
    let tag: String
    let text: String
    let date: Date
    var id: String { key }
}

extension BatchReport {
    /// Punti da rivedere (stessa logica del resoconto): compiti falliti, punti segnalati, verifiche non superate.
    var reviewItems: [ReviewItem] {
        var out: [(String, String)] = []
        let agents = self.agents.filter { $0.status != .cancelled }
        for a in agents {
            if a.status == .failed { out.append((a.title, "Non portato a termine: \(a.report?.sintesi ?? "")")) }
            for p in a.report?.daRivedere ?? [] { out.append((a.title, p)) }
            if let c = verification?.verifiche.first(where: { $0.id == a.id }), !c.verificato {
                out.append((a.title, "Verifica non superata: \(c.nota)"))
            }
        }
        for p in verification?.daRivedere ?? [] { out.append(("Verifica", p)) }
        let stamp = Int(endedAt.timeIntervalSince1970)
        return out.map { ReviewItem(key: "\(stamp)|\($0.0)|\($0.1)", tag: $0.0, text: $0.1, date: endedAt) }
    }

    var headline: String {
        if let s = verification?.sintesi, !s.isEmpty { return s }
        let agents = self.agents.filter { $0.status != .cancelled }
        let done = agents.filter { $0.status == .done }.count
        return done == agents.count ? "Tutti i compiti sono stati portati a termine." : "\(done) compiti su \(agents.count) portati a termine."
    }
}

/// Sessione Claude Code nelle cartelle progetto (attiva o salvata di recente).
struct CodeSession: Identifiable, Hashable {
    let sessionId: String
    let bgId: String?
    let title: String
    let project: String
    let cwd: String
    let state: String
    let date: Date
    let active: Bool
    var id: String { sessionId }
}

@MainActor
final class DashboardModel: ObservableObject {
    @Published var reports: [(url: URL, report: BatchReport)] = []
    @Published var sessions: [CodeSession] = []
    @Published private(set) var reviewed: Set<String> = DashboardModel.loadReviewed()

    nonisolated static let roots = [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Developer").path,
                        "/Volumes/Extreme SSD/projects"]
    private static let reviewedURL = JarvisConfig.dir.appendingPathComponent("rivisti.json")

    /// Punti ancora da rivedere degli ultimi 7 giorni (i più vecchi escono da soli dall'elenco).
    var openReview: [ReviewItem] {
        let since = Date().addingTimeInterval(-7 * 86400)
        return reports.filter { $0.report.endedAt >= since }.flatMap { $0.report.reviewItems }.filter { !reviewed.contains($0.key) }
    }


    func toggleReviewed(_ item: ReviewItem) {
        let remove = reviewed.contains(item.key)
        updateReviewed { keys in
            if remove { keys.remove(item.key) } else { keys.insert(item.key) }
        }
    }

    func markAllReviewed() {
        let keys = openReview.map(\.key)
        updateReviewed { $0.formUnion(keys) }
    }

    /// Il file è condiviso con l'iPhone (il ponte vi aggiunge le spunte fatte dal telefono): si rilegge subito
    /// prima di scrivere, così nessuna spunta va persa, e si scrive in modo atomico. Le chiavi più vecchie di
    /// 30 giorni si tolgono: quei resoconti non compaiono più fra i punti da rivedere.
    private func updateReviewed(_ change: (inout Set<String>) -> Void) {
        var keys = Self.loadReviewed()
        change(&keys)
        let cutoff = Date().addingTimeInterval(-30 * 86400).timeIntervalSince1970
        keys = keys.filter { (Double($0.split(separator: "|", maxSplits: 1).first ?? "") ?? 0) >= cutoff }
        reviewed = keys
        do {
            try JSONEncoder().encode(keys.sorted()).write(to: Self.reviewedURL, options: .atomic)
        } catch {
            Log.write("spunte non salvate: \(error.localizedDescription)")
        }
    }

    /// Riallinea le spunte fatte dall'iPhone.
    func reloadReviewed() {
        let keys = Self.loadReviewed()
        if keys != reviewed { reviewed = keys }
    }

    private static func loadReviewed() -> Set<String> {
        guard let d = try? Data(contentsOf: reviewedURL), let a = try? JSONDecoder().decode([String].self, from: d) else { return [] }
        return Set(a)
    }

    func loadReports() {
        let files = ((try? FileManager.default.contentsOfDirectory(at: JarvisConfig.reportsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .prefix(15)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        reports = files.compactMap { url in
            guard let d = try? Data(contentsOf: url), let r = try? dec.decode(BatchReport.self, from: d) else { return nil }
            return (url, r)
        }
    }

    func loadSessions() async {
        let claude = JarvisConfig.load().resolvedClaudePath()
        let found = await Task.detached(priority: .utility) { DashboardModel.scanSessions(claude: claude) }.value
        sessions = found
    }

    nonisolated static func allowed(_ path: String) -> Bool {
        roots.contains { path.hasPrefix($0 + "/") }
    }

    /// Sessioni attive (`claude agents --json`) e salvate (trascrizioni in ~/.claude/projects), solo nei progetti.
    nonisolated static func scanSessions(claude: String?) -> [CodeSession] {
        var out: [CodeSession] = []
        var seen = Set<String>()
        if let claude {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: claude)
            p.arguments = ["agents", "--json"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                // Se `claude agents` si blocca, dopo 5 s si chiude: lo stdout si chiude e la lettura finisce.
                let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                watchdog.cancel()
                for a in (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? [] {
                    guard let cwd = a["cwd"] as? String, allowed(cwd), let sid = a["sessionId"] as? String else { continue }
                    let started = (a["startedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
                    out.append(CodeSession(sessionId: sid, bgId: (a["kind"] as? String) == "background" ? a["id"] as? String : nil,
                                           title: a["name"] as? String ?? "Sessione", project: (cwd as NSString).lastPathComponent,
                                           cwd: cwd, state: (a["state"] as? String) ?? (a["status"] as? String) ?? "",
                                           date: started, active: true))
                    seen.insert(sid)
                }
            }
        }
        let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let fm = FileManager.default
        var files: [(URL, Date)] = []
        for dir in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
            where f.pathExtension == "jsonl" {
                let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                files.append((f, d))
            }
        }
        var saved: [CodeSession] = []
        for (f, d) in files.sorted(by: { $0.1 > $1.1 }).prefix(300) where saved.count < 8 {
            let sid = f.deletingPathExtension().lastPathComponent
            guard !seen.contains(sid), let (cwd, title) = cachedHeader(f, modified: d), allowed(cwd) else { continue }
            saved.append(CodeSession(sessionId: sid, bgId: nil, title: title.isEmpty ? "Senza titolo" : title,
                                     project: (cwd as NSString).lastPathComponent, cwd: cwd, state: "salvata", date: d, active: false))
        }
        return out + saved
    }

    /// Cartella e titolo (scelto dall'utente o automatico) dalle prime righe della trascrizione.
    /// Cartella e titolo si leggono una volta per versione del file (data di modifica + dimensione):
    /// senza cache il giro ogni 20 s rileggerebbe decine di MB di trascrizioni.
    private struct HeaderKey: Hashable { let path: String; let modified: Date; let size: Int }
    nonisolated(unsafe) private static var headerCache: [HeaderKey: (String, String)?] = [:]
    nonisolated private static let headerLock = NSLock()

    nonisolated private static func cachedHeader(_ url: URL, modified: Date) -> (String, String)? {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let key = HeaderKey(path: url.path, modified: modified, size: size)
        headerLock.lock()
        if let hit = headerCache[key] { headerLock.unlock(); return hit }
        headerLock.unlock()
        let value = header(url)
        headerLock.lock()
        if headerCache.count > 2000 { headerCache.removeAll() }
        headerCache[key] = value
        headerLock.unlock()
        return value
    }

    nonisolated private static func header(_ url: URL) -> (String, String)? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var cwd: String?, custom = "", auto = ""
        var buffer = Data()
        var read = 0
        while read < 6_000_000, let chunk = try? h.read(upToCount: 262_144), !chunk.isEmpty {
            read += chunk.count
            buffer.append(chunk)
            var lines = buffer.split(separator: 0x0A, omittingEmptySubsequences: false)
            buffer = Data(lines.removeLast())
            for line in lines {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                if cwd == nil, let c = obj["cwd"] as? String {
                    cwd = c
                    if !allowed(c) { return (c, "") }
                }
                switch obj["type"] as? String {
                case "custom-title": custom = obj["customTitle"] as? String ?? custom
                case "ai-title": if auto.isEmpty { auto = obj["aiTitle"] as? String ?? "" }
                default: break
                }
                if cwd != nil, !custom.isEmpty { return (cwd!, custom) }
            }
        }
        guard let cwd else { return nil }
        return (cwd, custom.isEmpty ? auto : custom)
    }
}

// MARK: vista

/// Centro di controllo: in alto lo stato, a sinistra il lavoro (agenti dal vivo e resoconto scelto),
/// a destra le cose da fare (punti da rivedere), le sessioni Claude Code e lo storico dei resoconti.
struct DashboardRoot: View {
    let initial: BatchReport?
    let crew: AgentManager?
    @StateObject private var model = DashboardModel()
    @State private var selected: URL?

    private var report: BatchReport? {
        if let selected, let r = model.reports.first(where: { $0.url == selected }) { return r.report }
        return initial ?? model.reports.first?.report
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    TopBar(model: model, crew: crew)
                    if geo.size.width >= 1040 {
                        HStack(alignment: .top, spacing: 20) {
                            main.frame(maxWidth: .infinity, alignment: .topLeading)
                            side.frame(width: 340)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 20) { main; side }
                    }
                }
                .padding(.horizontal, 32)
                .padding(.top, 40)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
        }
        .task {
            model.loadReports()
            while !Task.isCancelled {
                model.reloadReviewed()
                await model.loadSessions()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    @ViewBuilder private var main: some View {
        VStack(alignment: .leading, spacing: 26) {
            if let crew { LiveIfWorking(crew: crew) }
            if let report {
                ReportSummary(report: report, isLatest: report.endedAt == model.reports.first?.report.endedAt)
                    .id(report.endedAt)
            } else {
                EmptyCard(icon: "sparkles", title: "Nessun resoconto ancora",
                          text: "Chiedi a Jarvis di fare qualcosa: qui vedrai gli agenti al lavoro e, a fine giro, il resoconto.")
            }
        }
    }

    private var side: some View {
        VStack(alignment: .leading, spacing: 16) {
            SessionsCard(model: model)
            ReviewCard(model: model)
            HistoryCard(model: model, selected: $selected, current: report?.endedAt)
        }
    }
}

private struct LiveIfWorking: View {
    @ObservedObject var crew: AgentManager
    var body: some View {
        if crew.hasOpenWork { LiveSection(crew: crew, showBadge: false) }
    }
}

private struct TopBar: View {
    @ObservedObject var model: DashboardModel
    let crew: AgentManager?

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        return h < 13 ? "Buongiorno, Signore" : h < 18 ? "Buon pomeriggio, Signore" : "Buonasera, Signore"
    }
    private var date: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "EEEE d MMMM"
        return f.string(from: Date()).capitalized
    }

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            ReactorBadge()
            VStack(alignment: .leading, spacing: 5) {
                Text("J.A.R.V.I.S. · CENTRO DI CONTROLLO")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(2.5)
                    .foregroundStyle(Palette.cyan)
                Text(greeting).font(.system(size: 24, weight: .semibold)).foregroundStyle(Palette.text)
                Text(date).font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 12)
            if let crew { WorkingStat(crew: crew) }
            MiniStat(value: "\(model.sessions.filter(\.active).count)", label: "SESSIONI ATTIVE", color: Palette.violet)
            MiniStat(value: "\(model.openReview.count)", label: "DA RIVEDERE", color: model.openReview.isEmpty ? Palette.green : Palette.amber)
        }
    }
}

private struct WorkingStat: View {
    @ObservedObject var crew: AgentManager
    var body: some View {
        let n = crew.agents.filter { $0.status == .running || $0.status == .queued }.count
        MiniStat(value: "\(n)", label: "AGENTI AL LAVORO", color: n > 0 ? Palette.cyan : Palette.muted)
    }
}

private struct MiniStat: View {
    let value: String
    let label: String
    let color: Color
    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).foregroundStyle(color)
                .shadow(color: color.opacity(0.45), radius: 8)
            Text(label).font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1.4).foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassCard(radius: 14)
    }
}

private struct CardTitle: View {
    let icon: String
    let title: String
    let color: Color
    var count: Int? = nil
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(title.uppercased()).font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1.8)
                .foregroundStyle(Palette.text)
            Spacer()
            if let count {
                Text("\(count)").font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(color)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(color.opacity(0.14)))
            }
        }
    }
}

private struct EmptyCard: View {
    let icon: String
    let title: String
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: 20)).foregroundStyle(Palette.cyan)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text)
                Text(text).font(.system(size: 12.5)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .glassCard(radius: 18)
    }
}

/// Tutti i punti da rivedere degli ultimi resoconti, in un solo elenco da spuntare.
private struct ReviewCard: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        let items = model.openReview
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(icon: "checklist", title: "Da rivedere", color: items.isEmpty ? Palette.green : Palette.amber, count: items.count)
            if items.isEmpty {
                Text("Tutto rivisto. Niente in sospeso.").font(.system(size: 12.5)).foregroundStyle(Palette.muted)
            }
            ForEach(items.prefix(5)) { item in
                Button { withAnimation(.easeOut(duration: 0.2)) { model.toggleReviewed(item) } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Image(systemName: "circle").font(.system(size: 12)).foregroundStyle(Palette.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.tag.uppercased()).font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1.1)
                                .foregroundStyle(Palette.amber.opacity(0.8))
                            Text(item.text).font(.system(size: 12.5)).foregroundStyle(Palette.text)
                                .multilineTextAlignment(.leading).lineLimit(3)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.text + "\n\nClic: segna come rivisto")
            }
            if items.count > 5 {
                Text("e altri \(items.count - 5)…").font(.system(size: 11.5)).foregroundStyle(Palette.muted)
            }
            if items.count > 1 {
                Button("Segna tutto come rivisto") { withAnimation(.easeOut(duration: 0.2)) { model.markAllReviewed() } }
                    .buttonStyle(GlassButton())
            }
        }
        .padding(18)
        .glassCard(radius: 18, accent: Palette.amber)
    }
}

/// Sessioni Claude Code nei progetti: attive (anche dall'iPhone) e salvate, da riprendere in Terminale.
private struct SessionsCard: View {
    @ObservedObject var model: DashboardModel

    private static let when: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.locale = Locale(identifier: "it_IT"); f.unitsStyle = .short; return f
    }()

    static func stateLabel(_ s: String) -> String {
        switch s {
        case "running", "busy": return "al lavoro"
        case "idle": return "in attesa"
        case "blocked": return "aspetta te"
        case "done": return "finita"
        default: return s
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(icon: "terminal", title: "Sessioni Claude Code", color: Palette.violet,
                      count: model.sessions.filter(\.active).count)
            if model.sessions.isEmpty {
                Text("Nessuna sessione nei progetti.").font(.system(size: 12.5)).foregroundStyle(Palette.muted)
            }
            ForEach(model.sessions.prefix(6)) { s in
                HStack(alignment: .center, spacing: 10) {
                    PulseDot(color: s.active ? (s.state == "running" || s.state == "busy" ? Palette.cyan : Palette.green) : Palette.muted,
                             active: s.state == "running" || s.state == "busy")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                        Text("\(s.project) · \(s.active ? Self.stateLabel(s.state) : Self.when.localizedString(for: s.date, relativeTo: Date()))")
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Palette.muted).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    // Le sessioni aperte in un terminale sono già sullo schermo: riprenderle ne farebbe una copia.
                    if s.bgId != nil || !s.active {
                        Button(s.bgId != nil ? "Apri" : "Riprendi") {
                            if let id = s.bgId { Terminal.attach(id: id) } else { Terminal.resume(sessionId: s.sessionId, cwd: s.cwd) }
                        }
                        .buttonStyle(GlassButton())
                    }
                }
            }
        }
        .padding(18)
        .glassCard(radius: 18, accent: Palette.violet)
    }
}

/// Resoconti passati: un clic li mostra a sinistra.
private struct HistoryCard: View {
    @ObservedObject var model: DashboardModel
    @Binding var selected: URL?
    let current: Date?

    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "EEE d MMM · HH:mm"; return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(icon: "clock.arrow.circlepath", title: "Storico resoconti", color: Palette.cyan, count: model.reports.count)
            ForEach(model.reports, id: \.url) { entry in
                let r = entry.report
                let isCurrent = r.endedAt == current
                let review = r.reviewItems.filter { !model.reviewed.contains($0.key) }.count
                Button { withAnimation(.easeOut(duration: 0.2)) { selected = entry.url } } label: {
                    HStack(spacing: 10) {
                        Circle().fill(isCurrent ? Palette.cyan : Color.white.opacity(0.2)).frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.fmt.string(from: r.endedAt).capitalized)
                                .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Palette.muted)
                            Text(r.headline).font(.system(size: 12)).foregroundStyle(Palette.text.opacity(isCurrent ? 1 : 0.8))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if review > 0 { Chip(text: "\(review)", color: Palette.amber) }
                    }
                    .padding(.vertical, 4).padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: 9).fill(isCurrent ? Palette.cyan.opacity(0.08) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if model.reports.isEmpty {
                Text("Ancora nessun resoconto salvato.").font(.system(size: 12.5)).foregroundStyle(Palette.muted)
            }
        }
        .padding(18)
        .glassCard(radius: 18, accent: Palette.cyan)
    }
}

/// Resoconto essenziale: sintesi, quattro numeri, un compito per riga (espandibile) e, a richiesta, cosa approfondire.
private struct ReportSummary: View {
    let report: BatchReport
    let isLatest: Bool
    @State private var expanded: Set<String> = []
    @State private var showDeepen = false

    private var agents: [AgentState] { report.agents.filter { $0.status != .cancelled } }
    private var deepen: [(String, String)] {
        agents.flatMap { a in (a.report?.daApprofondire ?? []).map { (a.title, $0) } }
            + (report.verification?.daApprofondire ?? []).map { ("Verifica", $0) }
    }
    private var meta: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "EEEE d MMMM, HH:mm"
        let minutes = max(1, Int(report.endedAt.timeIntervalSince(report.startedAt) / 60))
        return "\(f.string(from: report.endedAt).capitalized) · \(minutes) min · \(agents.count) agenti"
    }

    var body: some View {
        let done = agents.filter { $0.status == .done }.count
        let verified = report.verification?.verifiche.filter(\.verificato).count
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(isLatest ? "ULTIMO RESOCONTO" : "RESOCONTO")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(2.5).foregroundStyle(Palette.muted)
                Text(report.headline).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text(meta).font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            HStack(spacing: 8) {
                Pill(value: "\(done)/\(agents.count)", label: "completati", color: Palette.green)
                Pill(value: "\(report.reviewItems.count)", label: "da rivedere", color: Palette.amber)
                Pill(value: "\(deepen.count)", label: "da approfondire", color: Palette.violet)
                if let verified { Pill(value: "\(verified)/\(agents.count)", label: "verificati", color: Palette.cyan) }
                Spacer(minLength: 0)
            }
            ForEach(agents) { a in
                AgentCard(agent: a, check: report.verification?.verifiche.first { $0.id == a.id },
                          expanded: expanded.contains(a.id)) {
                    withAnimation(.spring(duration: 0.3)) {
                        if expanded.contains(a.id) { expanded.remove(a.id) } else { expanded.insert(a.id) }
                    }
                }
            }
            if !deepen.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Button { withAnimation(.spring(duration: 0.3)) { showDeepen.toggle() } } label: {
                        Label("Da approfondire (\(deepen.count))", systemImage: showDeepen ? "chevron.up" : "scope")
                    }
                    .buttonStyle(GlassButton())
                    if showDeepen {
                        ForEach(Array(deepen.enumerated()), id: \.offset) { _, p in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("›").foregroundStyle(Palette.violet)
                                Text(p.1).font(.system(size: 12.5)).foregroundStyle(Palette.text)
                                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct Pill: View {
    let value: String
    let label: String
    let color: Color
    var body: some View {
        HStack(spacing: 6) {
            Text(value).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(color)
            Text(label).font(.system(size: 11.5)).foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Capsule().fill(color.opacity(0.10)))
        .overlay(Capsule().stroke(color.opacity(0.28), lineWidth: 0.8))
    }
}
