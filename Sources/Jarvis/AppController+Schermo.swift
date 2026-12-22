import AppKit

/// Schermo (Freefall): conferme a voce per le azioni irreversibili, Esc due volte, comandi istantanei.
extension AppController {
    func wireSchermo() {
        schermo.chiediConferma = { [weak self] azione, agente, done in
            guard let self else { done(false, "Jarvis non disponibile"); return }
            self.enqueueApproval(azione, agentId: agente, messaggio: SicurezzaSchermo.èMessaggio(azione), done)
        }
        schermo.onFermaTutto = { [weak self] in self?.fermaSchermo() }
    }

    /// Esc due volte (o lo stop sul cursore compagno): si ferma tutto ciò che sta usando lo schermo.
    func fermaSchermo() {
        speaker.stop()
        if busy {
            muteTurn = true
            turnInterrupted = true
            bridge?.interrupt()
        }
        let usano = crew.agents.filter { $0.usesScreen && $0.status == .running }.map(\.id)
        if !usano.isEmpty { crew.cancel(usano) }
        speaker.speak("Fermo, \(h).")
    }

    /// Frasi come "scorri giù", "nuova scheda", "apri Safari": eseguite subito, senza Claude. True se gestita.
    func tryInstant(_ text: String) -> Bool {
        guard let azione = Istantanei.riconosci(text, browser: Schermo.browserInPrimoPiano), schermo.eseguibile(azione) else {
            return false
        }
        Log.write("comando istantaneo: «\(text)» → \(azione)")
        hud.caption = text
        schermo.istantaneo(azione) { [weak self] ok, errore in
            guard let self else { return }
            if let errore { self.speaker.speak(errore) }
            else if !ok { Log.write("comando istantaneo non eseguito: \(text)") }
        }
        if !busy { refreshIdleState() }
        scheduleSleep()
        return true
    }
}
