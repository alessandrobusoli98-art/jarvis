import AppKit

/// Squadra di agenti: avvio dei compiti scritti dal coordinatore e resoconto finale.
extension AppController {
    // MARK: agenti

    func wireCrew() {
        ReportWindowController.crew = crew
        crew.onChange = { [weak self] in
            guard let self, !self.shuttingDown else { return }
            if !self.crew.agents.isEmpty { self.showHUD() }
            else {
                self.hud.asleep = false
                if !self.awake && !self.busy && !self.speaker.isBusy && self.hud.state != .error { self.hideHUD() }
            }
        }
        crew.onBatchFinished = { [weak self] report in self?.presentReport(report) }
    }

    /// Avvia gli agenti per i blocchi <task> scritti dal coordinatore e ferma quelli in <annulla>.
    func dispatchTasks(from answer: String) {
        let parsed = TextRules.parseTasks(answer)
        if !parsed.cancel.isEmpty { crew.cancel(parsed.cancel) }
        guard !parsed.tasks.isEmpty else { return }
        let started = crew.dispatch(parsed.tasks, autoApprove: autoApproveTurn)
        Log.write("agenti avviati: \(started.map { "\($0.id) «\($0.title)»" }.joined(separator: ", "))")
        if started.isEmpty { speaker.speak("\(h), non riesco ad avviare gli agenti.") }
    }

    private func presentReport(_ report: BatchReport) {
        let url = BatchReport.save(report)
        Log.write("resoconto pronto: \(url?.path ?? "non salvato")")
        guard !shuttingDown else { return }
        ReportWindowController.show(report)
        if url != nil { crew.controllaVoci(dopo: report) }
        let agents = report.agents.filter { $0.status != .cancelled }
        let toReview = agents.reduce(0) { $0 + ($1.report?.daRivedere.count ?? 0) + ($1.status == .failed ? 1 : 0) }
            + (report.verification?.verifiche.filter { !$0.verificato }.count ?? 0)
        let tail = toReview == 0 ? "" : toReview == 1 ? ", con un punto da rivedere" : ", con \(toReview) punti da rivedere"
        speaker.speak("\(h), i compiti sono conclusi\(tail). Il resoconto è sullo schermo.")
    }

    static func describeTool(_ name: String) -> String {
        if name == "Bash" { return "Eseguo" }
        if name == "WebSearch" { return "Cerco sul web" }
        if name == "WebFetch" { return "Leggo una pagina" }
        if name == "Read" || name == "Grep" || name == "Glob" { return "Consulto i file" }
        if name == "Write" || name == "Edit" { return "Scrivo" }
        if name.contains("Gmail") { return "Posta" }
        if name.contains("computer-use") || name == "mcp__jarvis__agisci" { return "Agisco sullo schermo" }
        if name == "mcp__jarvis__guarda" { return "Guardo lo schermo" }
        if name.contains("Calendar") { return "Calendario" }
        if name == "Agent" || name == "Task" { return "Delego un'analisi" }
        return "Al lavoro"
    }
}
