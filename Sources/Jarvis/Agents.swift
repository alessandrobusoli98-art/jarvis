import Foundation

// MARK: modello

enum AgentStatus: String, Codable {
    case queued, running, done, failed, cancelled
    var isOpen: Bool { self == .queued || self == .running }
}

/// Resoconto strutturato che ogni agente consegna alla fine (output --json-schema di Claude Code).
struct AgentReport: Codable, Equatable {
    var esito = "completato"            // completato | parziale | fallito
    var sintesi = ""
    var fatto: [String] = []
    var daRivedere: [String] = []
    var daApprofondire: [String] = []
    var dettaglio = ""
    var file: [String] = []

    static let schema = """
    {"type":"object","properties":{\
    "esito":{"type":"string","enum":["completato","parziale","fallito"]},\
    "sintesi":{"type":"string","description":"Una o due frasi: cosa è stato fatto e con quale esito."},\
    "fatto":{"type":"array","items":{"type":"string"},"description":"Cose portate a termine, una per voce, brevi."},\
    "da_rivedere":{"type":"array","items":{"type":"string"},"description":"Problemi trovati e punti che l'utente deve controllare o decidere."},\
    "da_approfondire":{"type":"array","items":{"type":"string"},"description":"Aspetti che meritano un'analisi ulteriore."},\
    "dettaglio":{"type":"string","description":"Spiegazione completa in markdown semplice: problematiche trovate, cosa migliorare e come, nel concreto."},\
    "file":{"type":"array","items":{"type":"string"},"description":"Percorsi assoluti dei file prodotti o modificati."}},\
    "required":["esito","sintesi","fatto","da_rivedere","da_approfondire","dettaglio","file"]}
    """

    static func from(_ obj: [String: Any]?, fallback text: String) -> AgentReport {
        var r = AgentReport()
        guard let obj else { r.sintesi = String(text.prefix(400)); r.dettaglio = text; return r }
        r.esito = obj["esito"] as? String ?? r.esito
        r.sintesi = obj["sintesi"] as? String ?? ""
        r.fatto = obj["fatto"] as? [String] ?? []
        r.daRivedere = obj["da_rivedere"] as? [String] ?? []
        r.daApprofondire = obj["da_approfondire"] as? [String] ?? []
        r.dettaglio = obj["dettaglio"] as? String ?? ""
        r.file = obj["file"] as? [String] ?? []
        return r
    }
}

/// Esito della verifica finale, compito per compito.
struct Verification: Codable, Equatable {
    struct Check: Codable, Equatable { var id: String; var verificato: Bool; var nota: String }
    var sintesi = ""
    var verifiche: [Check] = []
    var daRivedere: [String] = []
    var daApprofondire: [String] = []

    static let schema = """
    {"type":"object","properties":{\
    "sintesi":{"type":"string","description":"Una o due frasi sull'esito complessivo dei lavori."},\
    "verifiche":{"type":"array","items":{"type":"object","properties":{\
    "id":{"type":"string"},"verificato":{"type":"boolean"},"nota":{"type":"string"}},\
    "required":["id","verificato","nota"]}},\
    "da_rivedere":{"type":"array","items":{"type":"string"}},\
    "da_approfondire":{"type":"array","items":{"type":"string"}}},\
    "required":["sintesi","verifiche","da_rivedere","da_approfondire"]}
    """

    static func from(_ obj: [String: Any]?, fallback text: String) -> Verification {
        var v = Verification()
        guard let obj else { v.sintesi = String(text.prefix(400)); return v }
        v.sintesi = obj["sintesi"] as? String ?? ""
        v.daRivedere = obj["da_rivedere"] as? [String] ?? []
        v.daApprofondire = obj["da_approfondire"] as? [String] ?? []
        v.verifiche = (obj["verifiche"] as? [[String: Any]] ?? []).map {
            Check(id: $0["id"] as? String ?? "", verificato: $0["verificato"] as? Bool ?? false, nota: $0["nota"] as? String ?? "")
        }
        return v
    }
}

struct AgentState: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    let brief: String
    var isVerifier = false
    var autoApprove = false
    var usesScreen = false
    var status: AgentStatus = .queued
    var activity = ""
    var subagentsActive = 0
    var subagentsTotal = 0
    var startedAt: Date?
    var endedAt: Date?
    var folder: String = ""
    var sessionId: String?
    var report: AgentReport?
    /// Cronologia dei passaggi (strumenti, testo intermedio, sottoagenti). Facoltativa per leggere i resoconti vecchi.
    var steps: [AgentStep]?
}

/// Un giro di lavoro: i compiti dettati da un resoconto all'altro.
struct BatchReport: Codable {
    var startedAt: Date
    var endedAt: Date
    var agents: [AgentState]
    var verification: Verification?

    static func save(_ r: BatchReport) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: JarvisConfig.reportsDir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let url = JarvisConfig.reportsDir.appendingPathComponent("resoconto_\(f.string(from: r.endedAt)).json")
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(r), (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        prune()
        return url
    }

    /// Resoconti tenuti: gli ultimi 90 giorni, al massimo 200. Ognuno contiene istruzioni e cronologia dei passaggi.
    static let keepDays = 90
    static let keepCount = 200

    /// Toglie i resoconti oltre il limite (i nomi resoconto_AAAA-MM-GG_… si ordinano per data).
    static func prune(in dir: URL = JarvisConfig.reportsDir, now: Date = Date()) {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("resoconto_") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86400)
        for (i, url) in files.enumerated() {
            let day = f.date(from: String(url.lastPathComponent.dropFirst("resoconto_".count).prefix(10)))
            if i >= keepCount || (day.map { $0 < cutoff } ?? false) { try? fm.removeItem(at: url) }
        }
    }

    static func latest() -> BatchReport? {
        let files = (try? FileManager.default.contentsOfDirectory(at: JarvisConfig.reportsDir, includingPropertiesForKeys: nil)) ?? []
        guard let last = files.filter({ $0.pathExtension == "json" }).map(\.path).sorted().last,
              let data = FileManager.default.contents(atPath: last) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(BatchReport.self, from: data)
    }
}

// MARK: un processo claude per agente

/// Esegue un compito in una sessione `claude -p` separata e ne segue l'avanzamento dal flusso stream-json.
final class AgentRun {
    enum Event {
        case session(String)
        case step(AgentStep.Kind, String)
        case subagents(active: Int, total: Int)
        case finished(structured: [String: Any]?, text: String, isError: Bool)
        case exited(Int32)
    }
    var onEvent: ((Event) -> Void)?

    private let process = Process()
    private var buffer = Data()
    private var openSubagents: Set<String> = []
    private var subagentNames: [String: String] = [:]
    /// Sottoagenti in background: il loro tool_result arriva subito, la fine con task_notification.
    private var backgrounded: Set<String> = []
    private var lastProgress: [String: String] = [:]
    private var totalSubagents = 0
    private var gotResult = false

    init(claudePath: String, arguments: [String], environment: [String: String]) {
        process.executableURL = URL(fileURLWithPath: claudePath)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    }

    func start(prompt: String, label: String) throws {
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe
        let exit = ExitAfterOutput { [weak self] code in self?.onEvent?(.exited(code)) }
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                DispatchQueue.main.async { exit.outputDidClose() }
                return
            }
            DispatchQueue.main.async { self?.consume(d) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            if let s = String(data: d, encoding: .utf8) { Log.write("agente \(label) stderr: \(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))") }
        }
        process.terminationHandler = { p in
            let code = p.terminationStatus
            DispatchQueue.main.async { exit.processDidExit(code) }
        }
        try process.run()
        try? inPipe.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
        try? inPipe.fileHandleForWriting.close()
    }

    func stop() {
        if process.isRunning { process.terminate() }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard !line.isEmpty, let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            handle(obj)
        }
    }

    private func handle(_ obj: [String: Any]) {
        let parent = obj["parent_tool_use_id"] as? String
        let topLevel = parent == nil
        let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
        switch obj["type"] as? String {
        case "system":
            let tid = obj["tool_use_id"] as? String ?? ""
            switch obj["subtype"] as? String {
            case "init":
                if let sid = obj["session_id"] as? String { onEvent?(.session(sid)) }
            case "task_started" where openSubagents.contains(tid):
                if obj["is_backgrounded"] as? Bool == true { backgrounded.insert(tid) }
            case "task_progress" where openSubagents.contains(tid):
                let d = StepText.excerpt(obj["description"] as? String ?? "", max: 160)
                if !d.isEmpty, lastProgress[tid] != d {
                    lastProgress[tid] = d
                    onEvent?(.step(.subagent, "↳ \(subagentNames[tid] ?? "sottoagente"): \(d)"))
                }
            case "task_notification":
                if openSubagents.remove(tid) != nil {
                    let st = obj["status"] as? String ?? ""
                    let ok = st.isEmpty || st == "completed"
                    onEvent?(.step(ok ? .subagent : .error, "Sottoagente concluso: \(subagentNames[tid] ?? "")" + (ok ? "" : " (\(st))")))
                    onEvent?(.subagents(active: openSubagents.count, total: totalSubagents))
                }
            default: break
            }
        case "assistant" where topLevel:
            for block in content {
                switch block["type"] as? String {
                case "tool_use":
                    let name = block["name"] as? String ?? ""
                    let input = block["input"] as? [String: Any] ?? [:]
                    if name == "Agent" || name == "Task", let id = block["id"] as? String {
                        openSubagents.insert(id)
                        totalSubagents += 1
                        let d = StepText.excerpt(input["description"] as? String ?? "", max: 80)
                        subagentNames[id] = d.isEmpty ? "sottoagente \(totalSubagents)" : d
                        onEvent?(.step(.subagent, StepText.tool(name, input)))
                        onEvent?(.subagents(active: openSubagents.count, total: totalSubagents))
                    } else {
                        onEvent?(.step(.tool, StepText.tool(name, input)))
                    }
                case "text":
                    let t = StepText.excerpt(block["text"] as? String ?? "")
                    if !t.isEmpty { onEvent?(.step(.text, t)) }
                default: break
                }
            }
        case "assistant":
            // Lavoro di un sottoagente: si segnano solo gli strumenti, col nome del sottoagente.
            let who = parent.flatMap { subagentNames[$0] } ?? "sottoagente"
            for block in content where block["type"] as? String == "tool_use" {
                let input = block["input"] as? [String: Any] ?? [:]
                onEvent?(.step(.subagent, "↳ \(who): " + StepText.tool(block["name"] as? String ?? "", input)))
            }
        case "user" where topLevel:
            for block in content where block["type"] as? String == "tool_result" {
                if let id = block["tool_use_id"] as? String, backgrounded.contains(id) {
                    backgrounded.remove(id)
                    onEvent?(.step(.subagent, "Sottoagente in background: \(subagentNames[id] ?? "")"))
                } else if let id = block["tool_use_id"] as? String, openSubagents.remove(id) != nil {
                    onEvent?(.step(.subagent, "Sottoagente concluso: \(subagentNames[id] ?? "")"))
                    onEvent?(.subagents(active: openSubagents.count, total: totalSubagents))
                } else if block["is_error"] as? Bool == true {
                    onEvent?(.step(.error, "Lo strumento ha restituito un errore"))
                }
            }
        case "result":
            gotResult = true
            onEvent?(.finished(structured: obj["structured_output"] as? [String: Any],
                               text: obj["result"] as? String ?? "",
                               isError: obj["is_error"] as? Bool ?? false))
        default: break
        }
    }
}

// MARK: squadra di agenti

/// Avvia un agente per ogni compito dettato, li tiene in coda oltre `maxParallelAgents`,
/// a fine giro fa verificare i risultati e consegna il resoconto.
final class AgentManager: ObservableObject {
    @Published private(set) var agents: [AgentState] = []

    var onBatchFinished: ((BatchReport) -> Void)?
    var onChange: (() -> Void)?

    private let config: JarvisConfig
    private let workspace: String
    private var claudePath = ""
    private var hookCommand = ""
    private var port: UInt16 = 0
    private var token = ""

    private var runs: [String: AgentRun] = [:]
    private var timers: [String: Timer] = [:]
    private var counter = 0
    private var batchStart: Date?
    private var verifyingIds: [String] = []
    /// Compiti già consegnati nel resoconto, in attesa di sparire dal reattore.
    private var closedIds: Set<String> = []
    /// Esiti non ancora riferiti al coordinatore (arrivano col messaggio successivo dell'utente).
    private var unreported: [String] = []

    /// Spunta a fine giro le voci aperte che risultano risolte.
    private(set) lazy var controllo = ControlloVoci(config: config)

    func controllaVoci(dopo report: BatchReport) { controllo.controlla(dopo: report, claudePath: claudePath) }

    init(config: JarvisConfig, workspace: String) {
        self.config = config
        self.workspace = workspace
    }

    func configure(claudePath: String, hookCommand: String, port: UInt16, token: String) {
        self.claudePath = claudePath
        self.hookCommand = hookCommand
        self.port = port
        self.token = token
    }

    var workers: [AgentState] { agents.filter { !$0.isVerifier } }
    var hasOpenWork: Bool { agents.contains { $0.status.isOpen } }
    var isVerifying: Bool { agents.contains { $0.isVerifier && $0.status.isOpen } }

    func agent(_ id: String) -> AgentState? { agents.first { $0.id == id } }

    /// Compito concluso i cui risultati sono ora sotto la verifica finale.
    func isUnderVerification(_ id: String) -> Bool { isVerifying && verifyingIds.contains(id) }

    private var stepCounter = 0

    private func addStep(_ i: Int, _ kind: AgentStep.Kind, _ text: String) {
        stepCounter += 1
        var steps = agents[i].steps ?? []
        steps.append(AgentStep(id: stepCounter, at: Date(), kind: kind, text: text))
        if steps.count > AgentStep.limit { steps.removeFirst(steps.count - AgentStep.limit) }
        agents[i].steps = steps
    }

    // MARK: comandi

    @discardableResult
    func dispatch(_ tasks: [TextRules.DictatedTask], autoApprove: Bool) -> [AgentState] {
        guard !claudePath.isEmpty else { return [] }
        if batchStart == nil { batchStart = Date() }
        var added: [AgentState] = []
        let day = DateFormatter(); day.dateFormat = "yyyy-MM-dd"
        for t in tasks {
            counter += 1
            let id = "t\(counter)"
            let folder = URL(fileURLWithPath: workspace)
                .appendingPathComponent("Lavori/\(day.string(from: Date()))/\(id)-\(AgentManager.slug(t.title))").path
            var a = AgentState(id: id, title: t.title, brief: t.brief)
            a.autoApprove = autoApprove
            a.usesScreen = t.usesScreen
            a.folder = folder
            stepCounter += 1
            a.steps = [AgentStep(id: stepCounter, at: Date(), kind: .status, text: "In coda")]
            agents.append(a)
            added.append(a)
            Log.write("compito \(id) «\(t.title)»: \(t.brief.replacingOccurrences(of: "\n", with: " ").prefix(300))")
        }
        pump()
        return added
    }

    /// ID dei compiti oppure "tutti".
    func cancel(_ ids: [String]) {
        let all = ids.contains { ["tutti", "tutto", "all"].contains($0) }
        for a in agents where a.status.isOpen && !a.isVerifier && (all || ids.contains(a.id)) {
            Log.write("compito \(a.id) annullato")
            runs[a.id]?.stop()
            finish(a.id, status: .cancelled, report: nil)
        }
    }

    func stopAll() {
        controllo.stop()
        for run in runs.values { run.stop() }
        runs.removeAll()
        for t in timers.values { t.invalidate() }
        timers.removeAll()
    }

    /// Riga di stato da anteporre al messaggio dell'utente per il coordinatore.
    func statusForCoordinator() -> String? {
        var parts: [String] = []
        for a in workers where a.status.isOpen {
            parts.append("\(a.id) «\(a.title)» \(a.status == .queued ? "in coda" : "in corso")")
        }
        for id in unreported {
            guard let a = agent(id) ?? lastReported[id] else { continue }
            let esito = a.status == .cancelled ? "annullato" : (a.report?.esito ?? "fallito")
            parts.append("\(a.id) «\(a.title)» \(esito): \(a.report?.sintesi ?? "")")
        }
        unreported.removeAll()
        if isVerifying { parts.append("verifica finale in corso") }
        return parts.isEmpty ? nil : "[Stato lavori: " + parts.joined(separator: "; ") + "]"
    }

    /// Conteggi per l'etichetta del HUD.
    var hudSummary: String {
        let running = workers.filter { $0.status == .running }.count
        let queued = workers.filter { $0.status == .queued }.count
        let subs = agents.reduce(0) { $0 + $1.subagentsActive }
        if isVerifying { return "VERIFICA FINALE" }
        var bits: [String] = []
        if running > 0 { bits.append(running == 1 ? "1 AGENTE" : "\(running) AGENTI") }
        if subs > 0 { bits.append(subs == 1 ? "1 SOTTOAGENTE" : "\(subs) SOTTOAGENTI") }
        if queued > 0 { bits.append("\(queued) IN CODA") }
        if bits.isEmpty, !agents.isEmpty { bits.append("COMPITI CONCLUSI") }
        return bits.joined(separator: " · ")
    }

    // MARK: esecuzione

    private var lastReported: [String: AgentState] = [:]

    private func pump() {
        let running = agents.filter { $0.status == .running && !$0.isVerifier }
        var free = max(1, config.maxParallelAgents) - running.count
        // Lo schermo è uno solo: un compito alla volta con mouse e browser.
        var screenBusy = running.contains { $0.usesScreen }
        for a in agents where a.status == .queued && !a.isVerifier && free > 0 {
            if a.usesScreen && screenBusy { continue }
            start(a.id)
            free -= 1
            if a.usesScreen { screenBusy = true }
        }
        checkBatchEnd()
        onChange?()
    }

    private func start(_ id: String) {
        guard let i = agents.firstIndex(where: { $0.id == id }) else { return }
        let a = agents[i]
        if !a.isVerifier { try? FileManager.default.createDirectory(atPath: a.folder, withIntermediateDirectories: true) }
        var args = [
            "-p",
            "--output-format", "stream-json",
            "--verbose",
            "--json-schema", a.isVerifier ? Verification.schema : AgentReport.schema,
            "--append-system-prompt", a.isVerifier ? Persona.verifierPrompt(workspace: workspace) : Persona.agentPrompt(workspace: workspace),
            "--settings", ClaudeBridge.settingsJSON(hookCommand: hookCommand, config: config),
            "--permission-mode", "manual",
            "--permission-prompts", "none",
            "--disable-slash-commands",
        ]
        // Lo schermo è uno solo: solo l'agente con schermo="sì" riceve gli strumenti per vederlo e usarlo.
        if a.usesScreen && !a.isVerifier { args += ["--mcp-config", ClaudeBridge.mcpConfig(port: port, token: token, agentId: a.id)] }
        if !config.agentModel.isEmpty { args += ["--model", config.agentModel] }
        if !config.agentEffort.isEmpty { args += ["--effort", config.agentEffort] }
        var env = ClaudeBridge.environment(port: port, token: token)
        env["JARVIS_AGENT_ID"] = a.id
        env["JARVIS_AGENT"] = a.title

        let run = AgentRun(claudePath: claudePath, arguments: args, environment: env)
        run.onEvent = { [weak self] ev in self?.handle(ev, for: id) }
        let prompt = a.isVerifier ? verifierBrief() : """
            Compito «\(a.title)» (ID \(a.id)), dettato a voce dall'utente e preparato da Jarvis:

            \(a.brief)

            Cartella per i file che produci: \(a.folder)
            \(a.usesScreen ? "Hai lo schermo, il mouse e il browser solo per te: nessun altro agente li usa mentre lavori. Per vederlo e agire usa gli strumenti mcp__jarvis__guarda e mcp__jarvis__agisci, ma solo per ciò che non si fa con connettori, comandi o file." : "Non usare il controllo dello schermo né i clic nel browser: lavora con file, comandi, ricerche e connettori. Se il compito li richiede, segnalalo nel resoconto.")
            """
        do {
            try run.start(prompt: prompt, label: a.id)
        } catch {
            Log.write("agente \(a.id) non avviato: \(error.localizedDescription)")
            var r = AgentReport(); r.esito = "fallito"; r.sintesi = "L'agente non è partito: \(error.localizedDescription)"
            finish(id, status: .failed, report: r)
            return
        }
        runs[id] = run
        agents[i].status = .running
        agents[i].startedAt = Date()
        agents[i].activity = a.isVerifier ? "Verifico" : "Avvio"
        addStep(i, .status, a.isVerifier ? "Verifica avviata" : "Al lavoro")
        Log.write("agente \(a.id) avviato")
        let limit = max(1, config.agentTimeoutMinutes) * 60
        timers[id] = Timer.scheduledTimer(withTimeInterval: limit, repeats: false) { [weak self] _ in
            Log.write("agente \(id) oltre il tempo limite: lo fermo")
            self?.runs[id]?.stop()
            var r = AgentReport(); r.esito = "fallito"; r.sintesi = "Fermato dopo \(Int(limit / 60)) minuti senza aver finito."
            self?.finish(id, status: .failed, report: r)
        }
    }

    private func handle(_ ev: AgentRun.Event, for id: String) {
        guard let i = agents.firstIndex(where: { $0.id == id }), agents[i].status == .running else { return }
        switch ev {
        case .session(let sid): agents[i].sessionId = sid
        case .step(let kind, let text):
            addStep(i, kind, text)
            if kind != .error && !text.hasPrefix("Sottoagente concluso") { agents[i].activity = text }
        case .subagents(let active, let total):
            agents[i].subagentsActive = active
            agents[i].subagentsTotal = total
        case .finished(let structured, let text, let isError):
            if agents[i].isVerifier {
                finishVerification(Verification.from(structured, fallback: text), failed: isError)
            } else {
                var r = AgentReport.from(structured, fallback: text)
                if isError && structured == nil { r.esito = "fallito" }
                finish(id, status: r.esito == "fallito" ? .failed : .done, report: r)
            }
        case .exited(let code):
            // Uscito senza consegnare il resoconto.
            if agents[i].isVerifier { finishVerification(nil, failed: true); return }
            var r = AgentReport(); r.esito = "fallito"; r.sintesi = "La sessione dell'agente si è chiusa senza resoconto (codice \(code))."
            finish(id, status: .failed, report: r)
        }
    }

    private func finish(_ id: String, status: AgentStatus, report: AgentReport?) {
        guard let i = agents.firstIndex(where: { $0.id == id }), agents[i].status.isOpen else { return }
        timers.removeValue(forKey: id)?.invalidate()
        runs.removeValue(forKey: id)?.stop()
        agents[i].status = status
        agents[i].endedAt = Date()
        agents[i].subagentsActive = 0
        agents[i].activity = ""
        agents[i].report = report ?? agents[i].report
        let label: String
        switch status {
        case .done: label = "Finito" + ((report?.esito).map { " (\($0))" } ?? "")
        case .failed: label = "Errore: " + StepText.excerpt(report?.sintesi ?? "", max: 160)
        case .cancelled: label = "Annullato"
        default: label = status.rawValue
        }
        addStep(i, status == .failed ? .error : .status, label)
        // Cartella rimasta vuota: niente da conservare.
        let folder = agents[i].folder
        if !folder.isEmpty, (try? FileManager.default.contentsOfDirectory(atPath: folder))?.isEmpty == true {
            try? FileManager.default.removeItem(atPath: folder)
        }
        if !agents[i].isVerifier { unreported.append(id) }
        Log.write("agente \(id) \(status.rawValue): \(report?.sintesi.prefix(200) ?? "")")
        pump()
    }

    // MARK: fine del giro e verifica

    private func checkBatchEnd() {
        guard !isVerifying else { return }
        let w = workers.filter { !closedIds.contains($0.id) }
        guard !w.isEmpty, !w.contains(where: { $0.status.isOpen }) else { return }
        let finished = w.filter { $0.status == .done || $0.status == .failed }
        guard !finished.isEmpty else { closeBatch(nil); return }
        if config.verifyAtEnd && finished.contains(where: { $0.status == .done }) {
            verifyingIds = finished.map(\.id)
            var v = AgentState(id: "verifica", title: "Verifica finale", brief: "")
            v.isVerifier = true
            agents.append(v)
            start(v.id)
        } else {
            closeBatch(nil)
        }
    }

    private func verifierBrief() -> String {
        var s = "Verifica che questi compiti, svolti da agenti separati per l'utente, siano stati portati a termine correttamente.\n"
        for a in workers where verifyingIds.contains(a.id) {
            let r = a.report ?? AgentReport()
            s += """

            ── \(a.id) «\(a.title)» — esito dichiarato: \(r.esito)
            Istruzioni ricevute:
            \(a.brief)
            Sintesi dell'agente: \(r.sintesi)
            Fatto: \(r.fatto.joined(separator: " | "))
            Da rivedere: \(r.daRivedere.joined(separator: " | "))
            File: \(r.file.joined(separator: ", "))
            Dettaglio:
            \(r.dettaglio.prefix(6000))

            """
        }
        return s
    }

    private func finishVerification(_ v: Verification?, failed: Bool) {
        if let i = agents.firstIndex(where: { $0.isVerifier }) {
            timers.removeValue(forKey: agents[i].id)?.invalidate()
            runs.removeValue(forKey: agents[i].id)?.stop()
            agents[i].status = failed && v == nil ? .failed : .done
            agents[i].endedAt = Date()
            agents[i].subagentsActive = 0
            agents[i].activity = ""
            addStep(i, v == nil ? .error : .status, v == nil ? "Verifica non riuscita" : "Verifica conclusa")
        }
        if v == nil { Log.write("verifica finale non riuscita") }
        closeBatch(v)
    }

    /// Consegna il resoconto dei compiti chiusi; quelli arrivati durante la verifica restano per il giro dopo.
    private func closeBatch(_ verification: Verification?) {
        let pending = workers.filter { !closedIds.contains($0.id) }
        let ids = verifyingIds.isEmpty ? pending.filter { !$0.status.isOpen }.map(\.id) : verifyingIds
        let closed = pending.filter { (ids.contains($0.id) || $0.status == .cancelled) && !$0.status.isOpen }
        closedIds.formUnion(closed.map(\.id))
        let report = BatchReport(startedAt: batchStart ?? Date(), endedAt: Date(), agents: closed, verification: verification)
        verifyingIds = []
        for a in closed { lastReported[a.id] = a }
        let done = closed.contains { $0.status != .cancelled }
        // Le sfere restano un attimo, poi spariscono dal reattore.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self else { return }
            let gone = Set(closed.map(\.id))
            self.agents.removeAll { gone.contains($0.id) || ($0.isVerifier && !$0.status.isOpen) }
            self.closedIds.subtract(gone)
            self.batchStart = self.agents.isEmpty ? nil : Date()
            self.onChange?()
            self.checkBatchEnd()
        }
        onChange?()
        if done { onBatchFinished?(report) }
    }

    static func slug(_ s: String) -> String {
        let n = TextRules.normalize(s).split(separator: " ").prefix(6).joined(separator: "-")
        return n.isEmpty ? "compito" : String(n.prefix(48))
    }
}
