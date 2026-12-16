import AppKit

/// Anticipo: la frase parte verso Claude alla prima pausa; il turno si conferma o si scarta quando la frase si chiude.
extension AppController {
    // MARK: anticipo

    func speculate(_ text: String) {
        guard specText == nil, awake, !busy, !awaitingAnswer, approvals.isEmpty, !bargedIn, !shuttingDown,
              hud.state == .hearing, !speaker.isBusy, bridge != nil, TextRules.canSpeculate(text),
              !voicePrint.isEnrolling, !VoicePrint.isEnrollCommand(TextRules.normalize(text)),
              !VoicePrint.isForgetCommand(TextRules.normalize(text)),
              Istantanei.riconosci(text, browser: true) == nil else { return } // i comandi istantanei non vanno a Claude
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
    func commitSpeculation() {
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
    func cancelSpeculation(_ reason: String) {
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
    func discardCurrentTurn() {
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

    func setGate(_ state: String) {
        try? state.write(to: JarvisConfig.gateURL, atomically: true, encoding: .utf8)
    }

    func clearGate() {
        try? FileManager.default.removeItem(at: JarvisConfig.gateURL)
    }
}
