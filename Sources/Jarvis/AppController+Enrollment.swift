import AppKit

/// Registrazione e cancellazione dell'impronta vocale dell'utente.
extension AppController {
    // MARK: impronta vocale

    /// "Registra la mia voce": dopo il segnale ascolta l'utente per qualche secondo e salva l'impronta in locale.
    func enrollVoice() {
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

    func forgetVoice() {
        voicePrint.forget()
        speaker.speak("Impronta vocale cancellata, \(h). Ora mi fermo per qualunque voce, come prima.")
    }
}
