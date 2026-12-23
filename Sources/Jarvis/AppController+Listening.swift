import AppKit
import AVFoundation

/// Voce in ingresso: frasi riconosciute, comandi a voce e invio delle richieste a Claude.
extension AppController {
    // MARK: voce in ingresso

    func wireListener() {
        let vp = voicePrint
        listener.onAudio = { buffer in vp.append(buffer) }
        listener.echoCancellation = config.echoCancellation
        listener.expectingAnswer = { [weak self] in self?.awaitingAnswer ?? false }
        listener.awaitingWake = { [weak self] in self.map { !$0.awake && $0.config.wakeOnNameAlone } ?? false }
        listener.pauseSeconds = config.speculateAfterSeconds
        listener.onPause = { [weak self] text in
            self?.logOwnVoiceScore()
            self?.speculate(text)
        }
        listener.onPartial = { [weak self] text in
            guard let self, self.awake || self.awaitingAnswer else { return }
            if let s = self.specText, !TextRules.sameUtterance(s, text) { self.cancelSpeculation("l'utente continua a parlare") }
            if self.hud.state == .speaking {
                // Nome o "basta"/"fermati" che Jarvis non sta dicendo: si ferma subito, senza impronta.
                // L'impronta scarta i richiami brevi (mezzo secondo di voce, audio ripulito dall'eco).
                if self.config.stopWordsIgnoreVoice, !self.bargedIn,
                   let w = TextRules.stopKeyword(heard: text, recentSpoken: self.recentSpoken.reduce(into: Set<String>()) { $0.formUnion($1) },
                                                 keywords: self.config.stopWords) {
                    Log.write("richiamo mentre parlo: «\(w)» (assente dalla frase che sto dicendo) → mi fermo senza impronta")
                    self.bargeIn()
                    return
                }
                let barge = TextRules.isBargeIn(heard: text, spoken: self.echoWords)
                if Date().timeIntervalSince(self.partialLoggedAt) > 4 {
                    self.partialLoggedAt = Date()
                    Log.write("sentito mentre parlo: «…\(String(text.suffix(60)))» → \(barge ? "parole dell'utente" : "solo eco")")
                }
                guard barge else { return }
                // Con l'impronta registrata si ferma solo per la voce dell'utente (TV, altri, la sua eco: no).
                if self.voicePrint.isActive { self.bargeInIfOwner(source: "testo"); return }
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
            // Prima la frase, poi la voce trattenuta: la voce che riparte mette Jarvis in "parla" e handleUtterance
            // scarterebbe la frase come eco (registro 13/12 16:15: 35 s di dettatura persi così).
            self?.handleUtterance(text)
            self?.releaseVoice()
            if self?.talkActive == true { self?.endTalk("frase ricevuta") }
        }
    }

    /// Mentre l'utente detta, Jarvis non gli parla sopra: le risposte già pronte aspettano la fine della frase.
    /// Prima, una risposta che partiva a metà dettatura azzerava l'ascolto e la frase spariva dal riquadro.
    private func holdVoiceWhileDictating() {
        speaker.held = true
        holdTimer?.invalidate()
        // Rete di sicurezza: se la frase non arriva mai (ascolto azzerato), la voce riparte comunque.
        armHoldTimer()
    }

    /// Se l'utente sta ancora dettando (frase aperta nel Listener) la voce resta trattenuta: farla partire
    /// azzererebbe l'ascolto e la frase in corso andrebbe persa.
    private func armHoldTimer() {
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: config.silenceSeconds * 2 + 8, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.listener.hasPendingSpeech { self.armHoldTimer(); return }
            self.releaseVoice()
        }
    }

    func releaseVoice() {
        guard specText == nil else { return } // la risposta in anticipo aspetta la fine della frase
        holdTimer?.invalidate()
        holdTimer = nil
        speaker.held = false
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

        // A riposo: tutto ciò che non è "sveglia Jarvis" o il nome da solo viene ignorato e non finisce nel registro.
        guard awake else {
            if let command = TextRules.wakeCommand(text) { wake(command: command) }
            else if config.wakeOnNameAlone && TextRules.isNameOnlyCall(text) { wake(command: nil) }
            else if TextRules.isDeactivation(n) && TextRules.unifyName(n).contains("jarvis") { shutdown() }
            // Solo il conteggio, mai le parole: serve a capire i richiami mancati senza registrare ciò che si dice.
            else if TextRules.words(text).contains(where: TextRules.isFullName) {
                Log.write("a riposo: nome sentito in una frase di \(TextRules.words(text).count) parole, nessun risveglio")
            }
            return
        }
        Log.write(String(format: "sentito (fine frase dopo %.1f s di silenzio): ", listener.lastWait) + text)
        scheduleSleep()

        if TextRules.isDeactivation(n) { shutdown(); return }

        if TextRules.isSleepRequest(n) {
            speaker.speak("Come desidera, \(h).") { [weak self] in self?.goToSleep() }
            return
        }

        if TextRules.isStandbyRequest(n) { standBy(); return }

        if let r = TextRules.controlCenterRequest(n) {
            switch r {
            case .open: openLastReport()
            case .maximize: ReportWindowController.setMaximized(true)
            case .restore: if ReportWindowController.isMaximized { ReportWindowController.setMaximized(false) }
            }
            if !busy { refreshIdleState() }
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

    func send(_ text: String, normalized n: String, interrupted: Bool = false) {
        if tryInstant(text) { return } // "scorri giù", "nuova scheda", "apri Safari": subito, senza Claude
        utteranceAt = Date()
        utteranceWordAt = listener.lastUtteranceWordAt
        startTurn(text, normalized: n, interrupted: interrupted, speculative: false)
    }

    func startTurn(_ text: String, normalized n: String, interrupted: Bool, speculative: Bool) {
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
            message += "\n\n(L'utente ha detto di non chiedere conferme per questa richiesta: le azioni sensibili verranno approvate in automatico, tranne l'invio di mail e messaggi, che chiede comunque un sì. Non leggergli la mail prima dell'invio.)"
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
}
