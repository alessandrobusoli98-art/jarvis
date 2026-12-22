import AppKit

/// Voce in uscita: ciò che Claude scrive diventa frasi pronunciate, e la fine del turno riporta Jarvis in ascolto.
extension AppController {
    // MARK: voce in uscita

    func wireSpeaker() {
        speaker.onStart = { [weak self] in
            guard let self else { return }
            // Resta in ascolto mentre parla, così l'utente può interromperlo.
            if self.awake && !self.shuttingDown && self.speaker.isInterruptible {
                if self.hud.state != .speaking {
                    self.echoWords = []; self.recentSpoken = []
                    self.bargedIn = false; self.listener.reset(); self.listener.resume()
                    self.startSpeakingChecks()
                }
                self.lastSpokenText = self.speaker.currentText
                let said = Set(TextRules.words(self.speaker.currentText))
                self.echoWords.formUnion(said)
                self.recentSpoken.append(said)
                if self.recentSpoken.count > 2 { self.recentSpoken.removeFirst() }
            } else {
                self.listener.pause()
                if self.hud.state != .speaking {
                    Log.write("parlo senza ascoltare (frase da dire fino in fondo); sveglio=\(self.awake)")
                }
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
            self.stopSpeakingChecks()
            self.refreshIdleState()
            if self.awake { self.scheduleSleep() } else if !self.busy && !self.shuttingDown && self.hud.state != .error { self.hideHUD() }
        }
        speaker.onLevel = { [weak self] l in if self?.hud.state == .speaking { self?.hud.level = CGFloat(l) } }
    }

    /// Quando Jarvis tace: torna in ascolto (anche mentre Claude lavora, per accettare nuove richieste).
    func refreshIdleState() {
        guard !shuttingDown, hud.state != .error || bridge != nil else { return }
        if specText != nil { listener.resume(); return } // risposta in anticipo: l'utente è ancora "in ascolto"
        guard !speaker.isBusy else { return }
        // Scarta l'eco della propria voce, ma tiene gli ultimi istanti: l'utente comincia spesso a parlare sulla
        // coda di Jarvis e la sua prima parola andava persa (registro 16/12: «La scheda» per «Nuova scheda»).
        if hud.state == .speaking && !bargedIn {
            listener.reset(keepLast: config.preRollSeconds, echoTail: TextRules.words(lastSpokenText))
        }
        listener.resume()
        if awaitingAnswer { hud.state = .approval }
        else if busy { hud.state = .thinking }
        else { hud.state = .listening }
        applyMicMode()
        reopenTalkIfAsked()
    }

    func receive(_ text: String) {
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

    func flush() {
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

    func turnComplete(_ isError: Bool) {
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

    func finishTurn(raw: String, isError: Bool) {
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
}
