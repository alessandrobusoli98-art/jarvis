import AppKit
import AVFoundation
import Speech

final class AppController: NSObject, NSApplicationDelegate {
    let config = JarvisConfig.load()
    let hud = HUDModel()
    var panel: HUDPanel!
    var statusItem: NSStatusItem!
    lazy var listener = Listener(silenceSeconds: config.silenceSeconds)
    /// Con la cancellazione dell'eco la voce esce dal motore del microfono, che così sa cosa togliere.
    lazy var speaker = Speaker(config: config, engine: config.echoCancellation ? listener.engine : nil)
    let voicePrint = VoicePrint()  // impronta vocale: solo la voce dell'utente interrompe Jarvis
    var voiceChecking = false
    var voiceCheckAt = Date.distantPast
    var speakCheckTimer: Timer?     // mentre parla: controllo periodico dell'impronta sull'audio
    var speakChecks = 0             // controlli sull'audio in questo turno di voce (per il registro)
    var speakCheckMax: Float = -1   // somiglianza più alta vista in questo turno di voce
    var partialLoggedAt = Date.distantPast
    var enrollTimer: Timer?
    private let server = ApprovalServer()
    let schermo = Schermo()     // occhi e mani sullo schermo (Freefall), serviti a Claude via MCP
    var bridge: ClaudeBridge?
    private var port: UInt16 = 0

    var busy = false            // turno di Claude in corso
    var muteTurn = false        // l'utente ha interrotto: non leggere il resto del turno
    var autoApproveTurn = false // l'utente ha detto "senza chiedere conferma" per questa richiesta
    var pendingText = ""
    var reply = ""              // risposta del turno, mostrata per intero nel riquadro
    var turnRaw = ""            // risposta completa del turno, con i blocchi <task> per gli agenti
    var turnInterrupted = false // turno fermato a metà: i compiti eventualmente scritti non partono
    var markup = TextRules.MarkupFilter()
    var holdTimer: Timer?       // tiene in coda la voce di Jarvis mentre l'utente detta
    lazy var crew = AgentManager(config: config, workspace: workspace)
    var hotKey: HotKey?
    var talkCombo: HotKey.Combo?    // scorciatoia per parlare (⇧⌥Spazio)
    let audioAltrui = AudioAltrui() // altre app che suonano: modalità musica
    let alimentazione = Alimentazione() // schermo e corrente: a batteria, Mac a dormire → Jarvis si spegne
    var energiaTimer: Timer?
    var micMode = MicMode.normale
    var sentinella = RegolaSentinella() // microfono muto o controlli fermi: li rimette in moto
    var sentinellaTimer: Timer?
    var sordoDa: Date?              // da quando il riconoscimento è fermo (per il registro)
    var sordoRegistrato = Date.distantPast
    var micModeRetry: Timer?
    var micModeWaitSince: Date?     // da quando un cambio di modalità aspetta la fine di una frase
    var talkHeardAt: Date?          // ultima volta che, durante l'ascolto a scorciatoia, il microfono ha sentito una voce vicina
    var talkActive = false          // ascolto aperto con la scorciatoia in modalità musica
    var talkStartedAt = Date.distantPast
    var talkTimer: Timer?
    var lastSpokenText = ""         // ultima frase pronunciata da Jarvis (per togliere la sua eco)
    var echoWords: Set<String> = [] // parole che Jarvis sta pronunciando, da non scambiare per l'utente
    var recentSpoken: [Set<String>] = [] // parole delle ultime due frasi avviate: dove può stare l'eco adesso
    var ownVoiceLoggedAt = Date.distantPast
    var bargedIn = false        // l'utente ha parlato sopra: la frase in arrivo è un'interruzione
    var awake = false           // visibile e in conversazione; a riposo ascolta solo "sveglia Jarvis"
    var sleepTimer: Timer?
    var shuttingDown = false
    var restarts = 0
    var greeted = false
    private let launchedAt = Date()
    var turnStartedAt: Date?    // invio della richiesta a Claude: misura dei tempi del turno
    var firstTextLogged = false
    var utteranceAt: Date?      // frase dell'utente chiusa: misura dell'attesa percepita
    var utteranceWordAt: Date?  // ultima parola nuova di quella frase

    // Anticipo: alla prima breve pausa la frase parte verso Claude e la risposta si prepara in silenzio.
    // Se la frase si chiude identica la voce parte subito; se l'utente continua, il turno viene scartato.
    var specText: String?       // frase inviata in anticipo, in attesa che si chiuda
    var specTurnOpen = false    // il turno anticipato non ha ancora mandato il suo "result"
    var specFinished: (raw: String, isError: Bool)? // turno anticipato finito prima della conferma
    var specDiscarded = false   // nella conversazione c'è un turno scartato: va detto a Claude
    var specTimer: Timer?
    var discardResults = 0      // turni interrotti il cui "result" va ignorato (arriva prima del turno nuovo)

    /// `voce` false: conferma solo con i pulsanti, senza domanda a voce (sessioni esterne, CanaleEsterno).
    struct Approval { var id = UUID(); let action: String; var voce = true; let done: (Bool, String) -> Void }
    var approvals: [Approval] = []
    var awaitingAnswer = false
    var approvalTimer: Timer?
    var reasked = false

    var h: String { config.honorific }
    private var workspace: String { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Jarvis").path }

    // MARK: ciclo di vita

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(atPath: workspace, withIntermediateDirectories: true)
        clearGate()
        StatoJarvis.pubblica(attivo: true)
        panel = HUDPanel(model: hud, crew: crew) { [weak self] in self?.orbTapped() }
        hud.onRisposta = { [weak self] sì in self?.answerApprovalButton(sì) }
        wireCrew()
        showHUD()
        setupStatusItem()
        hotKey = HotKey()
        wireSpeaker()
        wireListener()
        wireSchermo()
        wireMusica()
        wireAlimentazione()
        if config.whisper, let w = Whisper(modelPath: config.whisperModel, vocabulary: Listener.vocabulary) {
            listener.whisper = w
            w.start()
        }
        requestPermissions { [weak self] ok in
            guard let self else { return }
            guard ok else {
                self.fail("Servono i permessi per microfono e riconoscimento vocale (Impostazioni di Sistema › Privacy).")
                return
            }
            do { try self.listener.startEngine() } catch {
                self.fail("Microfono non disponibile: \(error.localizedDescription)")
                return
            }
            self.startServer()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        wake(command: nil)
        return false
    }

    /// jarvis://toggle (widget) · jarvis://disattiva · jarvis://attiva · jarvis://resoconto (ultimo resoconto e agenti in tempo reale)
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "jarvis" {
            switch url.host {
            case "disattiva": shutdown()
            case "attiva": if greeted { wake(command: nil) }
            case "resoconto": openLastReport()
            case "toggle":
                // Dal widget: se il tocco ha appena avviato l'app, l'URL arriva subito dopo e va ignorato.
                if Date().timeIntervalSince(launchedAt) > 4 { shutdown() }
            default: break
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        StatoJarvis.pubblica(attivo: false)
        CanaleEsterno.ritira()
        clearGate()
        bridge?.stop()
        listener.whisper?.stop()
    }

    // MARK: avvio

    private func requestPermissions(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { mic in
            SFSpeechRecognizer.requestAuthorization { status in
                DispatchQueue.main.async { done(mic && status == .authorized) }
            }
        }
    }

    private func startServer() {
        server.esternoAttivo = config.schermoEsterno
        server.onReady = { [weak self] port in
            self?.port = port
            if let self, self.config.schermoEsterno { CanaleEsterno.pubblica(porta: port, token: self.server.tokenEsterno) }
            self?.launchClaude()
        }
        server.onRequest = { [weak self] id, action, _, agentId, kind, done in
            self?.enqueueApproval(action, agentId: agentId, messaggio: kind == "messaggio", id: id, done)
                ?? done(false, "Jarvis non disponibile")
        }
        server.onCancel = { [weak self] id in self?.dropApproval(id) }
        server.onMCP = { [weak self] req, agentId, reply in
            guard let self else { reply(nil); return }
            SchermoMCP.gestisci(req, agente: agentId, schermo: self.schermo, rispondi: reply)
        }
        do { try server.start() } catch { fail("Impossibile avviare il canale dei permessi: \(error.localizedDescription)") }
    }

    private func launchClaude() {
        guard let claude = config.resolvedClaudePath() else {
            fail("Non trovo Claude Code. Imposta claudePath in ~/.jarvis/config.json.")
            return
        }
        let hookPath = Bundle.main.path(forResource: "approve", ofType: "py") ?? "\(FileManager.default.currentDirectoryPath)/hooks/approve.py"
        let hookCommand = "/usr/bin/python3 '\(hookPath)'"
        crew.configure(claudePath: claude, hookCommand: hookCommand, port: port, token: server.token)
        let b = ClaudeBridge(claudePath: claude, config: config,
                             persona: Persona.systemPrompt(honorific: h, workspace: workspace),
                             hookCommand: hookCommand, port: port, token: server.token)
        b.onReady = { [weak self] in self?.claudeReady() }
        b.onText = { [weak self] t in self?.receive(t) }
        b.onTextBlockEnd = { [weak self] in self?.flush() }
        b.onToolUse = { [weak self] name in self?.hud.detail = AppController.describeTool(name) }
        b.onTurnComplete = { [weak self] isError in self?.turnComplete(isError) }
        b.onExit = { [weak self] code in self?.claudeExited(code) }
        do {
            try b.start()
            bridge = b
        } catch {
            fail("Claude Code non si avvia: \(error.localizedDescription)")
            return
        }
        // Il messaggio "init" arriva solo col primo turno: Jarvis è pronto appena il processo parte.
        claudeReady()
    }

    private func claudeReady() {
        guard !greeted else { return }
        greeted = true
        hud.state = .listening
        hud.caption = "Online. Dì «Sveglia Jarvis»."
        NSSound(named: "Purr")?.play()
        listener.resume()
        applyMicMode()
        avviaSentinella()
        // Frasi fisse già scaricate: risveglio e conferme partono senza aspettare la sintesi.
        speaker.prefetch(["Sì, \(h)?", "Sono qui, \(h).", "Annullato.", "Sì o no, \(h)?", "Come desidera.",
                          "Come desidera, \(h).", "Interrotto, \(h).", "Nessuna risposta: annullo.",
                          "Non ho capito: annullo per sicurezza.", "Disattivazione in corso. A presto, \(h)."])
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, !self.awake else { return }
            self.hideHUD()
        }
    }

    // MARK: riposo e risveglio

    func showHUD() {
        guard let panel else { return }
        if !panel.isVisible { panel.alphaValue = 0; panel.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            panel.animator().alphaValue = 1
        }
    }

    func hideHUD() {
        guard let panel, panel.isVisible, crew.agents.isEmpty else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.45
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.awake, self.hud.state != .error, self.crew.agents.isEmpty else { return }
            panel.orderOut(nil)
            panel.alphaValue = 1
        })
    }

    /// "Sveglia Jarvis" (eventualmente seguito da una richiesta): compare e resta in conversazione.
    func wake(command: String?) {
        let wasAwake = awake
        awake = true
        hud.asleep = false
        statusItem?.button?.title = "◉"
        showHUD()
        applyMicMode() // in chiamata il microfono si apre solo da sveglio
        if let command, !command.isEmpty {
            Log.write("risveglio con richiesta")
            send(command, normalized: TextRules.normalize(command))
        } else {
            Log.write("risveglio")
            // In modalità musica il microfono ascolta solo dopo la scorciatoia: il risveglio apre l'ascolto.
            if isMusicMode { startTalk(reason: "risveglio") }
            else if !wasAwake { hud.caption = ""; speaker.speak("Sì, \(h)?") }
        }
        scheduleSleep()
    }

    /// Dopo `idleSleepSeconds` senza conversazione torna a riposo (mai durante un lavoro o una conferma).
    func scheduleSleep() {
        sleepTimer?.invalidate()
        sleepTimer = Timer.scheduledTimer(withTimeInterval: config.idleSleepSeconds, repeats: false) { [weak self] _ in
            self?.goToSleep()
        }
    }

    func goToSleep() {
        guard awake, !shuttingDown else { return }
        if talkActive { endTalk("a riposo") }
        if busy || speaker.isBusy || awaitingAnswer || !approvals.isEmpty { scheduleSleep(); return }
        awake = false
        sleepTimer?.invalidate()
        statusItem?.button?.title = "○"
        hud.caption = ""
        hud.asleep = !crew.agents.isEmpty // con agenti al lavoro il reattore resta visibile
        Log.write("a riposo")
        applyMicMode()
        hideHUD()
    }

    private func claudeExited(_ code: Int32) {
        bridge = nil
        busy = false
        if specText != nil { specText = nil; specTimer?.invalidate(); specFinished = nil; releaseVoice() }
        specTurnOpen = false
        discardResults = 0
        clearGate()
        Log.write("claude terminato con codice \(code)")
        guard !shuttingDown else { return }
        restarts += 1
        if restarts > 3 { fail("Claude Code si è chiuso più volte. Controlla ~/.jarvis/logs/jarvis.log."); return }
        speaker.speak("Riavvio dei sottosistemi, \(h).")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.launchClaude() }
    }

    private func fail(_ message: String) {
        Log.write("errore: \(message)")
        showHUD()
        hud.state = .error
        hud.caption = message
        speaker.speak("\(h), c'è un problema. \(message)")
    }

    // MARK: comandi

    private func orbTapped() {
        if specText != nil { cancelSpeculation("fermato dall'utente"); releaseVoice(); return }
        if speaker.isBusy {
            speaker.stop()
            if busy { muteTurn = true }
        } else if busy {
            muteTurn = true
            turnInterrupted = true
            bridge?.interrupt()
            speaker.speak("Interrotto, \(h).")
        }
    }

    /// ⌥⌘J: interrompe se sta parlando o lavorando, altrimenti sveglia o mette a riposo.
    func hotKeyPressed() {
        guard greeted, !shuttingDown else { return }
        if speaker.isBusy || busy { orbTapped() }
        else if awake { goToSleep() }
        else { wake(command: nil) }
    }

    /// "Vai in stand-by" a voce: il ramo "a riposo" di ⌥⌘J (`goToSleep`), in silenzio come la scorciatoia.
    /// Se stava parlando o lavorando, prima tace e scarta il turno: la frase vale come i due tocchi di ⌥⌘J.
    func standBy() {
        guard greeted, !shuttingDown, awake else { return }
        Log.write("stand-by a voce")
        if specText != nil { cancelSpeculation("stand-by"); releaseVoice() }
        speaker.stop()
        discardCurrentTurn()
        goToSleep()
        // Se la voce sta ancora chiudendo, riprova per qualche istante invece di aspettare `idleSleepSeconds`.
        var tries = 0
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] timer in
            tries += 1
            guard let self, self.awake, !self.shuttingDown, tries <= 10 else { timer.invalidate(); return }
            self.goToSleep()
        }
    }

    /// `inSilenzio`: senza saluto (spegnimento per la batteria, a schermo spento).
    func shutdown(inSilenzio: Bool = false) {
        guard !shuttingDown else { return }
        shuttingDown = true
        energiaTimer?.invalidate()
        StatoJarvis.pubblica(attivo: false)
        listener.pause()
        for a in approvals { a.done(false, "Jarvis disattivato") }
        approvals.removeAll()
        speaker.stop()
        crew.stopAll()
        hud.state = .booting
        hud.caption = "Disattivazione…"
        bridge?.stop()
        var finished = false
        let quit = { if !finished { finished = true; NSApp.terminate(nil) } }
        if inSilenzio { quit(); return }
        speaker.speak("Disattivazione in corso. A presto, \(h).") { quit() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { quit() }
    }
}
