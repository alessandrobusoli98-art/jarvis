import SwiftUI
import AppKit

// MARK: dati

/// Punto da rivedere preso da un resoconto, spuntabile nella dashboard.
struct ReviewItem: Identifiable, Hashable {
    let key: String
    let tag: String
    let text: String
    let date: Date
    /// Compito da cui viene il punto (assente per i punti sollevati dalla verifica finale).
    var agentId: String? = nil
    var id: String { key }
}

extension BatchReport {
    /// Punti da rivedere (stessa logica del resoconto): compiti falliti, punti segnalati, verifiche non superate.
    var reviewItems: [ReviewItem] {
        var out: [(String, String, String?)] = []
        let agents = self.agents.filter { $0.status != .cancelled }
        for a in agents {
            if a.status == .failed { out.append((a.title, "Non portato a termine: \(a.report?.sintesi ?? "")", a.id)) }
            for p in a.report?.daRivedere ?? [] { out.append((a.title, p, a.id)) }
            if let c = verification?.verifiche.first(where: { $0.id == a.id }), !c.verificato {
                out.append((a.title, "Verifica non superata: \(c.nota)", a.id))
            }
        }
        for p in verification?.daRivedere ?? [] { out.append(("Verifica", p, nil)) }
        let stamp = Int(endedAt.timeIntervalSince1970)
        return out.map { ReviewItem(key: "\(stamp)|\($0.0)|\($0.1)", tag: $0.0, text: $0.1, date: endedAt, agentId: $0.2) }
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

    /// Punti degli ultimi 7 giorni, già rivisti compresi (i più vecchi escono da soli dall'elenco).
    var recentReview: [ReviewItem] {
        let since = Date().addingTimeInterval(-7 * 86400)
        return reports.filter { $0.report.endedAt >= since }.flatMap { $0.report.reviewItems }
    }

    /// Quelli ancora da rivedere.
    var openReview: [ReviewItem] { recentReview.filter { !reviewed.contains($0.key) } }

    func toggleReviewed(_ item: ReviewItem) {
        let remove = reviewed.contains(item.key)
        updateReviewed { keys in
            if remove { keys.remove(item.key) } else { keys.insert(item.key) }
        }
    }

    func markReviewed(_ items: [ReviewItem]) {
        let keys = items.map(\.key)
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

/// Centro di controllo: in alto lo stato, sotto il lavoro (agenti dal vivo e resoconto scelto) su una sola colonna.
/// Gli elenchi compaiono solo a richiesta: un clic su un riquadro apre il pannello di quella categoria.
struct DashboardRoot: View {
    let initial: BatchReport?
    let crew: AgentManager?
    @StateObject private var model = DashboardModel()
    @State private var selected: URL?
    @State private var panel: ControlPanelKind?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Oltre questa larghezza le righe diventano troppo lunghe: la colonna resta centrata.
    private static let columnWidth: CGFloat = 1080

    /// `panel` si può impostare per aprire subito un elenco.
    init(initial: BatchReport?, crew: AgentManager?, panel: ControlPanelKind? = nil) {
        self.initial = initial
        self.crew = crew
        _panel = State(initialValue: panel)
    }

    private var report: BatchReport? {
        if let selected, let r = model.reports.first(where: { $0.url == selected }) { return r.report }
        return initial ?? model.reports.first?.report
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        TopBar(model: model, crew: crew, open: open)
                        main
                    }
                    .frame(maxWidth: Self.columnWidth, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.top, 40)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
                .allowsHitTesting(panel == nil)
                .accessibilityHidden(panel != nil)

                if let panel {
                    Button(action: close) { Color.black.opacity(0.5).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Chiudi l'elenco")
                        .ignoresSafeArea()
                        .transition(.opacity)
                    ControlPanel(kind: panel, model: model, report: report, close: close) { url in
                        selected = url
                        close()
                    }
                    .id(panel)
                    .frame(maxWidth: min(780, geo.size.width - 64), maxHeight: max(320, geo.size.height - 96))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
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

    private func open(_ kind: ControlPanelKind) {
        withAnimation(.spring(duration: 0.28)) { panel = kind }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.18)) { panel = nil }
    }

    @ViewBuilder private var main: some View {
        VStack(alignment: .leading, spacing: 26) {
            if let crew { LiveIfWorking(crew: crew) }
            if let report {
                ReportSummary(report: report, model: model,
                              isLatest: report.endedAt >= (model.reports.first?.report.endedAt ?? .distantPast), open: open)
                    .id(report.endedAt)
            } else {
                EmptyCard(icon: "sparkles", title: "Nessun resoconto ancora",
                          text: "Chiedi a Jarvis di fare qualcosa: qui vedrai gli agenti al lavoro e, a fine giro, il resoconto.")
            }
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
    let open: (ControlPanelKind) -> Void

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        return h < 13 ? "Buongiorno, Signore" : h < 18 ? "Buon pomeriggio, Signore" : "Buonasera, Signore"
    }
    private var date: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "EEEE d MMMM"
        return f.string(from: Date()).capitalized
    }

    var body: some View {
        // Nella finestra stretta i riquadri vanno sotto il saluto.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 18) {
                title
                Spacer(minLength: 12)
                stats
            }
            VStack(alignment: .leading, spacing: 18) { title; stats }
        }
    }

    private var title: some View {
        HStack(alignment: .center, spacing: 18) {
            ReactorBadge()
            VStack(alignment: .leading, spacing: 5) {
                Text("J.A.R.V.I.S. · CENTRO DI CONTROLLO")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(2.5)
                    .foregroundStyle(Palette.cyan)
                Text(greeting).font(.system(size: 24, weight: .semibold)).foregroundStyle(Palette.text)
                Text(date).font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            .fixedSize()
        }
    }

    private var stats: some View {
        let sessions = model.sessions.filter(\.active).count
        let review = model.openReview.count
        let reviewColor = review == 0 ? Palette.green : Palette.amber
        return HStack(spacing: 14) {
            if let crew { WorkingStat(crew: crew) }
            Button { open(.sessions) } label: { MiniStat(value: "\(sessions)", label: "SESSIONI ATTIVE", color: Palette.violet, opens: true) }
                .buttonStyle(SelectorStyle(color: Palette.violet, radius: 14))
                .help("Mostra le sessioni Claude Code")
            Button { open(.review) } label: { MiniStat(value: "\(review)", label: "DA RIVEDERE", color: reviewColor, opens: true) }
                .buttonStyle(SelectorStyle(color: reviewColor, radius: 14))
                .help("Mostra i punti da rivedere degli ultimi 7 giorni")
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
    /// Il riquadro apre un elenco: lo segnala una freccia accanto all'etichetta.
    var opens = false
    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).foregroundStyle(color)
                .shadow(color: color.opacity(0.45), radius: 8)
            HStack(spacing: 5) {
                Text(label).font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1.4).lineLimit(1).fixedSize()
                if opens { Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold)) }
            }
            .foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassCard(radius: 14)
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

/// Resoconto essenziale: sintesi, quattro riquadri cliccabili e un compito per riga (espandibile).
private struct ReportSummary: View {
    let report: BatchReport
    @ObservedObject var model: DashboardModel
    let isLatest: Bool
    let open: (ControlPanelKind) -> Void
    @State private var expanded: Set<String> = []

    private var agents: [AgentState] { report.agents.filter { $0.status != .cancelled } }
    private var meta: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "EEEE d MMMM, HH:mm"
        let minutes = max(1, Int(report.endedAt.timeIntervalSince(report.startedAt) / 60))
        return "\(f.string(from: report.endedAt).capitalized) · \(minutes) min · \(agents.count) agenti"
    }

    var body: some View {
        let done = agents.filter { $0.status == .done }.count
        let verified = report.verification?.verifiche.filter(\.verificato).count
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(isLatest ? "ULTIMO RESOCONTO" : "RESOCONTO")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(2.5).foregroundStyle(Palette.muted)
                    Text(report.headline).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Text(meta).font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 0)
                Button { open(.history) } label: { Label("Resoconti precedenti", systemImage: "clock.arrow.circlepath") }
                    .buttonStyle(GlassButton())
                    .fixedSize()
            }
            HStack(spacing: 12) {
                tile(.completed, "\(done)/\(agents.count)", "completati", "checkmark.circle", Palette.green)
                let review = report.reviewItems.filter { !model.reviewed.contains($0.key) }.count
                tile(.reportReview, "\(review)", "da rivedere", "checklist", review == 0 ? Palette.green : Palette.amber)
                tile(.deepen, "\(report.deepenItems.count)", "da approfondire", "scope", Palette.violet)
                if let verified { tile(.verified, "\(verified)/\(agents.count)", "verificati", "checkmark.shield", Palette.cyan) }
            }
            ForEach(agents) { a in
                AgentCard(agent: a, check: report.verification?.verifiche.first { $0.id == a.id },
                          expanded: expanded.contains(a.id)) {
                    withAnimation(.spring(duration: 0.3)) {
                        if expanded.contains(a.id) { expanded.remove(a.id) } else { expanded.insert(a.id) }
                    }
                }
            }
        }
    }

    private func tile(_ kind: ControlPanelKind, _ value: String, _ label: String, _ icon: String, _ color: Color) -> some View {
        Button { open(kind) } label: { SelectorTile(value: value, label: label, icon: icon, color: color) }
            .buttonStyle(SelectorStyle(color: color, radius: 16))
            .help("Mostra: \(label)")
    }
}

/// Riquadro che apre l'elenco della sua categoria.
private struct SelectorTile: View {
    let value: String
    let label: String
    let icon: String
    let color: Color
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium)).foregroundStyle(color).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundStyle(color)
                Text(label).font(.system(size: 11.5)).foregroundStyle(Palette.muted).lineLimit(1).minimumScaleFactor(0.8)
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .glassCard(radius: 16, accent: color)
    }
}
