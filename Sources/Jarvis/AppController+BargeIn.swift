import AppKit

/// Interruzioni a voce mentre Jarvis parla, con il controllo dell'impronta vocale dell'utente.
extension AppController {
    /// Tace subito. Il lavoro in corso si ferma quando arriva la frase completa dell'utente.
    func bargeIn() {
        Log.write("interrotto a voce")
        bargedIn = true
        if busy { muteTurn = true }
        pendingText = ""
        speaker.stop()
    }

    /// Qualcuno parla sopra Jarvis: si ferma solo se la voce somiglia all'impronta dell'utente.
    /// Verifica fuori dal thread principale (~20 ms a finestra), al massimo una ogni 0,3 s.
    /// `source`: "testo" (il riconoscimento ha trascritto parole estranee) o "audio" (voce sopra il fondo,
    /// controllo periodico che non dipende dalla trascrizione).
    func bargeInIfOwner(source: String, seconds: Double = 3.0) {
        guard !voiceChecking, Date().timeIntervalSince(voiceCheckAt) > 0.3 else { return }
        voiceChecking = true
        voiceCheckAt = Date()
        let threshold = Float(JarvisConfig.load().voiceThreshold) // letta ogni volta: si regola senza riavviare
        voicePrint.verify(threshold: threshold, seconds: seconds) { [weak self] ok, score in
            guard let self else { return }
            self.voiceChecking = false
            if source == "audio" {
                self.speakChecks += 1
                self.speakCheckMax = max(self.speakCheckMax, score)
            }
            // I controlli sull'audio sono frequenti: nel registro solo quelli vicini alla soglia (gli altri nel riepilogo).
            if source == "testo" || score >= threshold - 0.15 {
                Log.write(String(format: "voce sopra Jarvis (%@): somiglianza all'impronta %.2f (soglia %.2f) → %@",
                                 source, score, threshold, ok ? "è l'utente, mi fermo" : "non è l'utente, continuo"))
            }
            if ok && self.hud.state == .speaking && !self.bargedIn { self.bargeIn() }
        }
    }

    /// Diagnostica: somiglianza all'impronta della voce dell'utente in una frase normale (Jarvis zitto), sullo stesso
    /// audio usato mentre parla. Se resta sotto la soglia l'impronta va rifatta ("registra la mia voce").
    /// Al massimo una riga ogni 60 s, verifica fuori dal thread principale: nessun effetto sulla latenza.
    func logOwnVoiceScore() {
        guard awake, voicePrint.isActive, !voicePrint.isEnrolling, hud.state != .speaking,
              Date().timeIntervalSince(ownVoiceLoggedAt) > 60 else { return }
        ownVoiceLoggedAt = Date()
        let threshold = Float(JarvisConfig.load().voiceThreshold)
        let echo = listener.echoCancelling
        voicePrint.verify(threshold: threshold, seconds: 3.0) { _, score in
            Log.write(String(format: "impronta sulla voce normale dell'utente: somiglianza %.2f (soglia %.2f, eco %@)",
                             score, threshold, echo ? "cancellata" : "non cancellata"))
        }
    }

    /// Mentre Jarvis parla: ogni 0,2 s, se il microfono (ripulito dall'eco) sente una voce, la confronta con l'impronta.
    /// Prima l'impronta si controllava solo dopo una parola trascritta, e con la propria voce negli altoparlanti
    /// il riconoscimento non trascriveva i richiami dell'utente.
    func startSpeakingChecks() {
        speakChecks = 0
        speakCheckMax = -1
        Log.write("parlo: sveglio=\(awake), ascolto=\(listener.isListening), impronta=\(voicePrint.isActive ? "attiva" : "assente"), "
                  + "eco=\(listener.echoCancelling ? "cancellata" : "non cancellata"), controllo sull'audio=\(config.voiceCheckWhileSpeaking ? "sì" : "no")")
        speakCheckTimer?.invalidate()
        guard config.voiceCheckWhileSpeaking, voicePrint.isActive else { return }
        speakCheckTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, self.hud.state == .speaking, !self.bargedIn, self.awake || self.awaitingAnswer,
                  self.speaker.isInterruptible, self.listener.voiceActive else { return }
            self.bargeInIfOwner(source: "audio", seconds: 1.6)
        }
    }

    func stopSpeakingChecks() {
        guard let t = speakCheckTimer else { return }
        t.invalidate()
        speakCheckTimer = nil
        if speakChecks > 0 {
            Log.write(String(format: "controlli dell'impronta mentre parlavo: %d, somiglianza massima %.2f", speakChecks, speakCheckMax))
        }
    }
}
