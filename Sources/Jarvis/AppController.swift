import AppKit
import AVFoundation
import Speech

final class AppController: NSObject, NSApplicationDelegate {
    private let config = JarvisConfig.load()
    private let hud = HUDModel()
    private var panel: HUDPanel!
    private var statusItem: NSStatusItem!
    private lazy var listener = Listener(silenceSeconds: config.silenceSeconds)
    private lazy var speaker = Speaker(config: config)
    private let voicePrint = VoicePrint()  // impronta vocale: solo la voce dell'utente interrompe Jarvis
    private var voiceChecking = false
    private var voiceCheckAt = Date.distantPast
    private var enrollTimer: Timer?
    private let server = ApprovalServer()
    private var bridge: ClaudeBridge?
    private var port: UInt16 = 0

    private var busy = false            // turno di Claude in corso
    private var muteTurn = false        // l'utente ha interrotto: non leggere il resto del turno
    private var autoApproveTurn = false // l'utente ha detto "senza chiedere conferma" per questa richiesta
    private var pendingText = ""
    private var reply = ""              // risposta del turno, mostrata per intero nel riquadro
    private var turnRaw = ""            // risposta completa del turno, con i blocchi <task> per gli agenti
    private var turnInterrupted = false // turno fermato a metà: i compiti eventualmente scritti non partono
    private var markup = TextRules.MarkupFilter()
    private var holdTimer: Timer?       // tiene in coda la voce di Jarvis mentre l'utente detta
    private lazy var crew = AgentManager(config: config, workspace: workspace)
    private var hotKey: HotKey?
    private var echoWords: Set<String> = [] // parole che Jarvis sta pronunciando, da non scambiare per l'utente
    private var bargedIn = false        // l'utente ha parlato sopra: la frase in arrivo è un'interruzione
    private var awake = false           // visibile e in conversazione; a riposo ascolta solo "sveglia Jarvis"
    private var sleepTimer: Timer?
    private var shuttingDown = false
    private var restarts = 0
    private var greeted = false
    private let launchedAt = Date()
    private var turnStartedAt: Date?    // invio della richiesta a Claude: misura dei tempi del turno
    private var firstTextLogged = false
    private var utteranceAt: Date?      // frase dell'utente chiusa: misura dell'attesa percepita
    private var utteranceWordAt: Date?  // ultima parola nuova di quella frase

    // Anticipo: alla prima breve pausa la frase parte verso Claude e la risposta si prepara in silenzio.
    // Se la frase si chiude identica la voce parte subito; se l'utente continua, il turno viene scartato.
    private var specText: String?       // frase inviata in anticipo, in attesa che si chiuda
    private var specTurnOpen = false    // il turno anticipato non ha ancora mandato il suo "result"
    private var specFinished: (raw: String, isError: Bool)? // turno anticipato finito prima della conferma
    private var specDiscarded = false   // nella conversazione c'è un turno scartato: va detto a Claude
    private var specTimer: Timer?
    private var discardResults = 0      // turni interrotti il cui "result" va ignorato (arriva prima del turno nuovo)

    private struct Approval { let action: String; let done: (Bool, String) -> Void }
    private var approvals: [Approval] = []
    private var awaitingAnswer = false
    private var approvalTimer: Timer?
    private var reasked = false

    private var h: String { config.honorific }
    private var workspace: String { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Jarvis").path }

    // MARK: ciclo di vita

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(atPath: workspace, withIntermediateDirectories: true)
        clearGate()
        StatoJarvis.pubblica(attivo: true)
        panel = HUDPanel(model: hud, crew: crew) { [weak self] in self?.orbTapped() }
        wireCrew()
        showHUD()
        setupStatusItem()
        hotKey = HotKey { [weak self] in self?.hotKeyPressed() }
        wireSpeaker()
        wireListener()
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

    /// jarvis://toggle (widget) · jarvis://disattiva · jarvis://attiva · jarvis://resoconto (ultimo resoconto)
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
        clearGate()
        bridge?.stop()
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
        server.onReady = { [weak self] port in
            self?.port = port
            self?.launchClaude()
        }
        server.onRequest = { [weak self] action, _, agentId, done in
            self?.enqueueApproval(action, agentId: agentId, done) ?? done(false, "Jarvis non disponibile")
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

    private func showHUD() {
        guard let panel else { return }
        if !panel.isVisible { panel.alphaValue = 0; panel.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            panel.animator().alphaValue = 1
        }
    }

    private func hideHUD() {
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
    private func wake(command: String?) {
        let wasAwake = awake
        awake = true
        hud.asleep = false
        statusItem?.button?.title = "◉"
        showHUD()
        if let command, !command.isEmpty {
            Log.write("risveglio con richiesta")
            send(command, normalized: TextRules.normalize(command))
        } else {
            Log.write("risveglio")
            if !wasAwake { hud.caption = ""; speaker.speak("Sì, \(h)?") }
        }
        scheduleSleep()
    }

    /// Dopo `idleSleepSeconds` senza conversazione torna a riposo (mai durante un lavoro o una conferma).
    private func scheduleSleep() {
        sleepTimer?.invalidate()
        sleepTimer = Timer.scheduledTimer(withTimeInterval: config.idleSleepSeconds, repeats: false) { [weak self] _ in
            self?.goToSleep()
        }
    }

    private func goToSleep() {
        guard awake, !shuttingDown else { return }
        if busy || speaker.isBusy || awaitingAnswer || !approvals.isEmpty { scheduleSleep(); return }
        awake = false
        sleepTimer?.invalidate()
        statusItem?.button?.title = "○"
        hud.caption = ""
        hud.asleep = !crew.agents.isEmpty // con agenti al lavoro il reattore resta visibile
        Log.write("a riposo")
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

    // MARK: voce in uscita

    private func wireSpeaker() {
        speaker.onStart = { [weak self] in
            guard let self else { return }
            // Resta in ascolto mentre parla, così l'utente può interromperlo.
            if self.awake && !self.shuttingDown && self.speaker.isInterruptible {
                if self.hud.state != .speaking { self.echoWords = []; self.bargedIn = false; self.listener.reset(); self.listener.resume() }
                self.echoWords.formUnion(TextRules.words(self.speaker.currentText))
            } else {
                self.listener.pause()
            }
            self.hud.state = .speaking
            self.showHUD()
            if let t = self.turnStartedAt {
                self.turnStartedAt = nil
                Log.write(String(format: "tempi: voce dopo %.2f s dall'invio a Claude", Date().timeIntervalSince(t)))
            }
            if let u = self.utteranceAt {
                self.utteranceAt = nil
                let w = self.utteranceWordAt.map { Date().timeIntervalSince($0) } ?? 0
                Log.write(String(format: "tempi: voce dopo %.2f s dalla chiusura della frase, %.2f s dall'ultima parola sentita",
                                 Date().timeIntervalSince(u), w))
            }
        }
        speaker.onIdle = { [weak self] in
            guard let self else { return }
            self.refreshIdleState()
            if self.awake { self.scheduleSleep() } else if !self.busy && !self.shuttingDown && self.hud.state != .error { self.hideHUD() }
        }
        speaker.onLevel = { [weak self] l in if self?.hud.state == .speaking { self?.hud.level = CGFloat(l) } }
    }

    /// Quando Jarvis tace: torna in ascolto (anche mentre Claude lavora, per accettare nuove richieste).
    private func refreshIdleState() {
        guard !shuttingDown, hud.state != .error || bridge != nil else { return }
        if specText != nil { listener.resume(); return } // risposta in anticipo: l'utente è ancora "in ascolto"
        guard !speaker.isBusy else { return }
        if hud.state == .speaking && !bargedIn { listener.reset() } // scarta l'eco della propria voce
        listener.resume()
        if awaitingAnswer { hud.state = .approval }
        else if busy { hud.state = .thinking }
        else { hud.state = .listening }
    }

    private func receive(_ text: String) {
        if discardResults > 0 { return } // coda di un turno scartato
        if !firstTextLogged, let t = turnStartedAt {
            firstTextLogged = true
            Log.write(String(format: "tempi: primo testo di Claude dopo %.2f s", Date().timeIntervalSince(t)))
        }
        turnRaw += text
        let spoken = markup.feed(text)
        guard !muteTurn else { return }
        pendingText += spoken
        while let cut = TextRules.sentenceBoundary(in: pendingText) {
            let sentence = String(pendingText[..<cut])
            pendingText = String(pendingText[cut...])
            say(sentence)
        }
    }

    private func flush() {
        if discardResults > 0 { return }
        let rest = pendingText + markup.finish()
        pendingText = ""
        if !muteTurn { say(rest) }
    }

    private func say(_ sentence: String) {
        let s = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        reply = reply.isEmpty ? s : reply + " " + s
        if specText == nil { hud.caption = reply }
        speaker.speak(s)
    }

    private func turnComplete(_ isError: Bool) {
        if discardResults > 0 {
            discardResults -= 1
            if specText != nil { setGate("hold") } else if discardResults == 0 { clearGate() }
            return
        }
        flush()
        let raw = turnRaw
        turnRaw = ""
        if specText != nil {
            // Risposta pronta prima che la frase si chiuda: resta in attesa della conferma.
            specTurnOpen = false
            specFinished = (raw, isError)
            return
        }
        finishTurn(raw: raw, isError: isError)
    }

    private func finishTurn(raw: String, isError: Bool) {
        if !turnInterrupted { dispatchTasks(from: raw) }
        turnInterrupted = false
        busy = false
        muteTurn = false
        autoApproveTurn = false
        hud.detail = ""
        restarts = 0
        if isError && !speaker.isBusy { speaker.speak("Non sono riuscito a completare la richiesta, \(h).") }
        if !speaker.isBusy { utteranceAt = nil }
        refreshIdleState()
        if awake { scheduleSleep() } else if !speaker.isBusy { hideHUD() }
    }

    // MARK: voce in ingresso

    private func wireListener() {
        let vp = voicePrint
        listener.onAudio = { buffer in vp.append(buffer) }
        listener.expectingAnswer = { [weak self] in self?.awaitingAnswer ?? false }
        listener.pauseSeconds = config.speculateAfterSeconds
        listener.onPause = { [weak self] text in self?.speculate(text) }
        listener.onPartial = { [weak self] text in
            guard let self, self.awake || self.awaitingAnswer else { return }
            if let s = self.specText, !TextRules.sameUtterance(s, text) { self.cancelSpeculation("l'utente continua a parlare") }
            if self.hud.state == .speaking {
                guard TextRules.isBargeIn(heard: text, spoken: self.echoWords) else { return }
                // Con l'impronta registrata si ferma solo per la voce dell'utente (TV, altri, la sua eco: no).
                if self.voicePrint.isActive { self.bargeInIfOwner(); return }
                self.bargeIn()
            }
            self.sleepTimer?.invalidate()
            if !self.awaitingAnswer && !self.busy { self.hud.state = .hearing }
            self.hud.caption = text
            if !self.awaitingAnswer { self.holdVoiceWhileDictating() }
        }
        listener.onLevel = { [weak self] l in
            guard let self, self.hud.state == .hearing || self.hud.state == .listening else { return }
            self.hud.level = CGFloat(l)
        }
        listener.onUtterance = { [weak self] text in
            self?.releaseVoice()
            self?.handleUtterance(text)
        }
    }

    /// Mentre l'utente detta, Jarvis non gli parla sopra: le risposte già pronte aspettano la fine della frase.
    /// Prima, una risposta che partiva a metà dettatura azzerava l'ascolto e la frase spariva dal riquadro.
    private func holdVoiceWhileDictating() {
        speaker.held = true
        holdTimer?.invalidate()
        // Rete di sicurezza: se la frase non arriva mai (ascolto azzerato), la voce riparte comunque.
        holdTimer = Timer.scheduledTimer(withTimeInterval: config.silenceSeconds * 2 + 8, repeats: false) { [weak self] _ in
            self?.releaseVoice()
        }
    }

    private func releaseVoice() {
        guard specText == nil else { return } // la risposta in anticipo aspetta la fine della frase
        holdTimer?.invalidate()
        holdTimer = nil
        speaker.held = false
    }

    /// Tace subito. Il lavoro in corso si ferma quando arriva la frase completa dell'utente.
    private func bargeIn() {
        Log.write("interrotto a voce")
        bargedIn = true
        if busy { muteTurn = true }
        pendingText = ""
        speaker.stop()
    }

    /// Qualcuno parla sopra Jarvis: si ferma solo se la voce somiglia all'impronta dell'utente.
    /// Verifica fuori dal thread principale (~20 ms), al massimo una ogni 0,3 s.
    private func bargeInIfOwner() {
        guard !voiceChecking, Date().timeIntervalSince(voiceCheckAt) > 0.3 else { return }
        voiceChecking = true
        voiceCheckAt = Date()
        let threshold = Float(JarvisConfig.load().voiceThreshold) // letta ogni volta: si regola senza riavviare
        voicePrint.verify(threshold: threshold) { [weak self] ok, score in
            guard let self else { return }
            self.voiceChecking = false
            Log.write(String(format: "voce sopra Jarvis: somiglianza all'impronta %.2f (soglia %.2f) → %@",
                             score, threshold, ok ? "è l'utente, mi fermo" : "non è l'utente, continuo"))
            if ok && self.hud.state == .speaking && !self.bargedIn { self.bargeIn() }
        }
    }

    // MARK: impronta vocale

    /// "Registra la mia voce": dopo il segnale ascolta l'utente per qualche secondo e salva l'impronta in locale.
    private func enrollVoice() {
        guard voicePrint.hasModel else {
            speaker.speak("Manca il modello per riconoscere la voce, \(h): va preparato una volta con lo script speaker_model.py.")
            return
        }
        guard !voicePrint.isEnrolling else { return }
        let secs = max(12, JarvisConfig.load().voiceEnrollSeconds)
        speaker.speak("Va bene, \(h). Dopo il segnale parli con la sua voce normale per circa \(Int(secs)) secondi, "
                      + "per esempio mi racconti la sua giornata. Meglio senza TV né altre voci. Le dico io quando basta.") { [weak self] in
            guard let self else { return }
            NSSound(named: "Tink")?.play()
            self.voicePrint.startEnrollment()
            self.hud.caption = "Registro la sua voce…"
            self.sleepTimer?.invalidate()
            self.enrollTimer?.invalidate()
            self.enrollTimer = Timer.scheduledTimer(withTimeInterval: secs, repeats: false) { [weak self] _ in self?.finishEnrollment() }
        }
    }

    private func finishEnrollment() {
        enrollTimer?.invalidate()
        enrollTimer = nil
        NSSound(named: "Pop")?.play()
        voicePrint.finishEnrollment { [weak self] r in
            guard let self else { return }
            if r.ok {
                self.speaker.speak("Fatto, \(self.h): ho registrato la sua voce. D'ora in poi mentre parlo mi fermo solo per lei.")
            } else if r.voicedSeconds < 8 {
                self.speaker.speak("Ho sentito troppo poca voce, \(self.h). Riproviamo quando vuole: dica registra la mia voce.")
            } else {
                self.speaker.speak("Ho sentito più voci o troppo rumore, \(self.h). Riproviamo in un momento più tranquillo.")
            }
            if self.awake { self.scheduleSleep() }
        }
    }

    private func forgetVoice() {
        voicePrint.forget()
        speaker.speak("Impronta vocale cancellata, \(h). Ora mi fermo per qualunque voce, come prima.")
    }

    private func handleUtterance(_ heard: String) {
        var text = heard
        if voicePrint.isEnrolling { return } // durante la registrazione dell'impronta la voce serve solo a quella
        if hud.state == .speaking { return } // solo eco della propria voce
        let interrupted = bargedIn
        if bargedIn {
            bargedIn = false
            text = TextRules.stripEcho(heard, spoken: echoWords)
            guard !text.isEmpty else { return }
            if busy { discardCurrentTurn() }
        }
        if let s = specText {
            if awake && !awaitingAnswer && !interrupted && TextRules.sameUtterance(s, text) { commitSpeculation(); return }
            cancelSpeculation("la frase finale è diversa")
            releaseVoice()
        }
        let n = TextRules.normalize(text)

        if awaitingAnswer { Log.write("sentito: \(text)"); answerApproval(n); return }

        // A riposo: tutto ciò che non è "sveglia Jarvis" viene ignorato e non finisce nel registro.
        guard awake else {
            if let command = TextRules.wakeCommand(text) { wake(command: command) }
            else if TextRules.isDeactivation(n) && n.contains("jarvis") { shutdown() }
            return
        }
        Log.write(String(format: "sentito (fine frase dopo %.1f s di silenzio): ", listener.lastWait) + text)
        scheduleSleep()

        if TextRules.isDeactivation(n) { shutdown(); return }

        if TextRules.isSleepRequest(n) {
            speaker.speak("Come desidera, \(h).") { [weak self] in self?.goToSleep() }
            return
        }

        if TextRules.isStop(n) {
            speaker.stop()
            if busy { muteTurn = true; turnInterrupted = true; bridge?.interrupt() }
            speaker.speak("Come desidera.")
            return
        }

        if VoicePrint.isEnrollCommand(n) { enrollVoice(); return }
        if VoicePrint.isForgetCommand(n) { forgetVoice(); return }

        // "Sveglia Jarvis, ..." detto mentre è già sveglio: vale la richiesta che segue.
        if let command = TextRules.wakeCommand(text, atStart: true) {
            if command.isEmpty { speaker.speak("Sono qui, \(h).") } else { send(command, normalized: n) }
            return
        }
        send(text, normalized: n, interrupted: interrupted)
    }

    private func send(_ text: String, normalized n: String, interrupted: Bool = false) {
        utteranceAt = Date()
        utteranceWordAt = listener.lastUtteranceWordAt
        startTurn(text, normalized: n, interrupted: interrupted, speculative: false)
    }

    private func startTurn(_ text: String, normalized n: String, interrupted: Bool, speculative: Bool) {
        var message = text
        if let status = crew.statusForCoordinator() { message = status + "\n" + message }
        if specDiscarded {
            specDiscarded = false
            message = "(Il messaggio precedente era partito in anticipo mentre l'utente stava ancora parlando: ignoralo, "
                + "e ignora la tua risposta a quello, che l'utente non ha sentito. Ecco la frase completa.)\n" + message
        }
        if interrupted {
            message += "\n\n(L'utente ti ha interrotto mentre parlavi: rispondi a quello che dice ora, senza riprendere il discorso di prima.)"
        }
        guard let bridge else { speaker.speak("Un momento, \(h): sto ancora avviando i sistemi."); return }
        if TextRules.waivesConfirmation(n) {
            autoApproveTurn = true
            message += "\n\n(L'utente ha detto di non chiedere conferme per questa richiesta: le azioni sensibili verranno approvate in automatico. Non leggergli la mail prima dell'invio.)"
        }
        busy = true
        muteTurn = false
        reply = ""
        hud.detail = ""
        if !speculative {
            hud.state = .thinking
            hud.caption = text
            NSSound(named: "Tink")?.play()
        }
        turnStartedAt = Date()
        firstTextLogged = false
        bridge.send(message)
    }

    // MARK: anticipo

    private func speculate(_ text: String) {
        guard specText == nil, awake, !busy, !awaitingAnswer, approvals.isEmpty, !bargedIn, !shuttingDown,
              hud.state == .hearing, !speaker.isBusy, bridge != nil, TextRules.canSpeculate(text),
              !voicePrint.isEnrolling, !VoicePrint.isEnrollCommand(TextRules.normalize(text)),
              !VoicePrint.isForgetCommand(TextRules.normalize(text)) else { return }
        specText = text
        specFinished = nil
        setGate("hold")
        speaker.held = true
        Log.write("anticipo: frase inviata dopo \(config.speculateAfterSeconds) s di pausa")
        startTurn(text, normalized: TextRules.normalize(text), interrupted: false, speculative: true)
        specTurnOpen = true
        specTimer?.invalidate()
        // Rete di sicurezza: se la frase non si chiude mai (ascolto azzerato), l'anticipo si scarta.
        specTimer = Timer.scheduledTimer(withTimeInterval: config.silenceSeconds * 2 + 15, repeats: false) { [weak self] _ in
            self?.cancelSpeculation("frase mai chiusa")
            self?.releaseVoice()
        }
    }

    /// La frase si è chiusa identica: la risposta (già pronta o in arrivo) parte subito.
    private func commitSpeculation() {
        guard let text = specText else { return }
        specText = nil
        specTimer?.invalidate()
        clearGate()
        utteranceAt = Date()
        utteranceWordAt = listener.lastUtteranceWordAt
        Log.write(String(format: "sentito (fine frase dopo %.1f s di silenzio, risposta preparata in anticipo%@): ",
                         listener.lastWait, specFinished == nil ? "" : ", già completa") + text)
        scheduleSleep()
        NSSound(named: "Tink")?.play()
        hud.state = .thinking
        hud.caption = reply.isEmpty ? text : reply
        releaseVoice()
        if let f = specFinished {
            specFinished = nil
            finishTurn(raw: f.raw, isError: f.isError)
        } else {
            refreshIdleState()
        }
    }

    /// L'utente ha continuato a parlare (o la frase è cambiata): la risposta preparata si butta.
    private func cancelSpeculation(_ reason: String) {
        guard specText != nil else { return }
        specText = nil
        specTimer?.invalidate()
        specFinished = nil
        specDiscarded = true
        Log.write("anticipo scartato: \(reason)")
        if specTurnOpen {
            specTurnOpen = false
            setGate("cancel")
            discardCurrentTurn()
        } else {
            clearGate()
            resetTurnState()
        }
        speaker.stop() // frasi preparate e non ancora dette
    }

    /// Interrompe il turno in corso e ne ignora la coda: serve quando subito dopo parte un messaggio nuovo.
    private func discardCurrentTurn() {
        guard busy else { return }
        discardResults += 1
        bridge?.interrupt()
        resetTurnState()
    }

    private func resetTurnState() {
        busy = false
        muteTurn = false
        turnInterrupted = false
        reply = ""
        turnRaw = ""
        pendingText = ""
        markup = TextRules.MarkupFilter()
        turnStartedAt = nil
        firstTextLogged = false
        hud.detail = ""
    }

    private func setGate(_ state: String) {
        try? state.write(to: JarvisConfig.gateURL, atomically: true, encoding: .utf8)
    }

    private func clearGate() {
        try? FileManager.default.removeItem(at: JarvisConfig.gateURL)
    }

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
    private func hotKeyPressed() {
        guard greeted, !shuttingDown else { return }
        if speaker.isBusy || busy { orbTapped() }
        else if awake { goToSleep() }
        else { wake(command: nil) }
    }

    private func shutdown() {
        guard !shuttingDown else { return }
        shuttingDown = true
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
        speaker.speak("Disattivazione in corso. A presto, \(h).") { quit() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { quit() }
    }

    // MARK: permessi a voce

    private func enqueueApproval(_ action: String, agentId: String, _ done: @escaping (Bool, String) -> Void) {
        let agent = agentId.isEmpty ? nil : crew.agent(agentId)
        if agent?.autoApprove ?? (agentId.isEmpty && autoApproveTurn) {
            Log.write("permesso concesso in automatico: \(action) — l'utente ha detto di non chiedere conferma")
            done(true, "L'utente ha già autorizzato a voce questa azione, senza conferma")
            return
        }
        // Le domande degli agenti dicono per quale compito servono.
        let phrase = agent.map { "per il compito \($0.title), devo \(action)" } ?? "devo \(action)"
        approvals.append(Approval(action: phrase, done: done))
        if approvals.count == 1 { askNextApproval() }
    }

    private func askNextApproval() {
        guard let a = approvals.first else { return }
        reasked = false
        showHUD()
        NSSound(named: "Purr")?.play()
        hud.caption = a.action.prefix(1).uppercased() + a.action.dropFirst() + "?"
        speaker.speak("\(h), \(a.action). Procedo?") { [weak self] in self?.startWaitingForAnswer() }
    }

    private func startWaitingForAnswer() {
        awaitingAnswer = true
        hud.state = .approval
        approvalTimer?.invalidate()
        approvalTimer = Timer.scheduledTimer(withTimeInterval: config.approvalTimeoutSeconds, repeats: false) { [weak self] _ in
            self?.resolveApproval(false, reason: "Nessuna risposta vocale entro il tempo limite", ack: "Nessuna risposta: annullo.")
        }
        refreshIdleState()
    }

    private func answerApproval(_ n: String) {
        switch TextRules.parseYesNo(n) {
        // Dopo il sì nessuna frase: l'azione parte e basta (richiesta dell'utente, 11/12).
        case .some(true): resolveApproval(true, reason: "Confermato a voce dall'utente", ack: TextRules.approvalAck(allowed: true))
        case .some(false): resolveApproval(false, reason: "L'utente ha risposto no a voce", ack: TextRules.approvalAck(allowed: false))
        case .none:
            if reasked {
                resolveApproval(false, reason: "Risposta non chiara", ack: "Non ho capito: annullo per sicurezza.")
            } else {
                reasked = true
                approvalTimer?.invalidate()
                awaitingAnswer = false
                speaker.speak("Sì o no, \(h)?") { [weak self] in self?.startWaitingForAnswer() }
            }
        }
    }

    private func resolveApproval(_ allow: Bool, reason: String, ack: String) {
        approvalTimer?.invalidate()
        awaitingAnswer = false
        guard !approvals.isEmpty else { return }
        let a = approvals.removeFirst()
        Log.write("permesso \(allow ? "concesso" : "negato"): \(a.action) — \(reason)")
        a.done(allow, reason)
        if ack.isEmpty { NSSound(named: "Tink")?.play() } else { speaker.speak(ack) }
        if !approvals.isEmpty { askNextApproval() } else { refreshIdleState() }
    }

    // MARK: barra dei menu

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "○"
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Mostra/nascondi Jarvis", action: #selector(toggleHUD), keyEquivalent: "j"))
        menu.addItem(NSMenuItem(title: "Impostazioni…", action: #selector(openConfig), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Apri registro", action: #selector(openLog), keyEquivalent: "l"))
        menu.addItem(NSMenuItem(title: "Ultimo resoconto", action: #selector(openLastReport), keyEquivalent: "r"))
        menu.addItem(NSMenuItem(title: "Ferma tutti gli agenti", action: #selector(stopAgents), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Registra la mia voce", action: #selector(enrollFromMenu), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Dimentica la mia voce", action: #selector(forgetFromMenu), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Disattiva Jarvis", action: #selector(quitFromMenu), keyEquivalent: "q"))
        for item in menu.items { item.target = self }
        statusItem.menu = menu
    }

    @objc private func toggleHUD() { panel.isVisible ? panel.orderOut(nil) : panel.orderFrontRegardless() }
    @objc private func openConfig() { NSWorkspace.shared.open(JarvisConfig.url) }
    @objc private func openLog() { NSWorkspace.shared.open(JarvisConfig.logDir.appendingPathComponent("jarvis.log")) }
    @objc private func quitFromMenu() { shutdown() }
    @objc private func stopAgents() { crew.cancel(["tutti"]) }
    @objc private func enrollFromMenu() { if !awake { wake(command: nil) }; enrollVoice() }
    @objc private func forgetFromMenu() { forgetVoice() }
    @objc private func openLastReport() {
        if let r = BatchReport.latest() { ReportWindowController.show(r) } else { NSSound.beep() }
    }

    // MARK: agenti

    private func wireCrew() {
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
    private func dispatchTasks(from answer: String) {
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
        if name.contains("computer-use") { return "Agisco sullo schermo" }
        if name.contains("Calendar") { return "Calendario" }
        if name == "Agent" || name == "Task" { return "Delego un'analisi" }
        return "Al lavoro"
    }
}
