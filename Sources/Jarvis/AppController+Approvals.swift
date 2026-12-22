import AppKit

/// Permessi a voce: le richieste dell'hook (di Jarvis o degli agenti) diventano domande sì/no, una alla volta.
extension AppController {
    // MARK: permessi a voce

    /// `messaggio`: invio di mail o messaggi. Regola dell'utente (16/12): aspetta sempre il suo sì, anche quando ha
    /// detto di non chiedere conferma per la richiesta.
    func enqueueApproval(_ action: String, agentId: String, messaggio: Bool = false, id: UUID = UUID(),
                         _ done: @escaping (Bool, String) -> Void) {
        // Sessioni esterne (VS Code, terminale): solo i pulsanti Sì / No, nessuna domanda a voce.
        if CanaleEsterno.èEsterno(agentId) {
            let sessione = String(agentId.dropFirst(CanaleEsterno.prefissoAgente.count))
            approvals.append(Approval(id: id, action: "Claude (\(sessione)) deve \(action)", voce: false, done: done))
            if approvals.count == 1 { askNextApproval() }
            return
        }
        let agent = agentId.isEmpty ? nil : crew.agent(agentId)
        if !messaggio, agent?.autoApprove ?? (agentId.isEmpty && autoApproveTurn) {
            Log.write("permesso concesso in automatico: \(action) — l'utente ha detto di non chiedere conferma")
            done(true, "L'utente ha già autorizzato a voce questa azione, senza conferma")
            return
        }
        // Le domande degli agenti dicono per quale compito servono.
        let phrase = agent.map { "per il compito \($0.title), devo \(action)" } ?? "devo \(action)"
        approvals.append(Approval(id: id, action: phrase, done: done))
        if approvals.count == 1 { askNextApproval() }
    }

    /// La richiesta non aspetta più (hook scaduto o agente fermato): l'azione è già stata negata dall'hook,
    /// quindi la domanda si toglie, così nessuna risposta finisce su un'azione già decisa.
    func dropApproval(_ id: UUID) {
        guard let i = approvals.firstIndex(where: { $0.id == id }) else { return }
        Log.write("richiesta di permesso ritirata (tempo scaduto): \(approvals[i].action)")
        if i > 0 { approvals.remove(at: i); return }
        approvalTimer?.invalidate()
        awaitingAnswer = false
        hud.conferma = false
        let voce = approvals.removeFirst().voce
        if voce { speaker.speak("Lascio perdere la domanda precedente, \(h): è scaduta.") }
        if !approvals.isEmpty { askNextApproval() } else { refreshIdleState() }
    }

    private func askNextApproval() {
        guard let a = approvals.first else { return }
        reasked = false
        showHUD()
        NSSound(named: "Purr")?.play()
        hud.caption = a.action.prefix(1).uppercased() + a.action.dropFirst() + "?"
        hud.conferma = true  // i pulsanti compaiono subito, anche mentre Jarvis sta ancora facendo la domanda
        guard a.voce else {
            hud.state = .approval
            approvalTimer?.invalidate()
            approvalTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in
                self?.resolveApproval(false, reason: "Nessuna risposta entro 5 minuti", ack: "")
            }
            return
        }
        speaker.speak("\(h), \(a.action). Procedo?") { [weak self] in self?.startWaitingForAnswer(a.id) }
    }

    private func startWaitingForAnswer(_ id: UUID) {
        // Già risolta con i pulsanti mentre Jarvis parlava: niente attesa né tempo limite.
        guard approvals.first?.id == id else { return }
        awaitingAnswer = true
        hud.state = .approval
        approvalTimer?.invalidate()
        approvalTimer = Timer.scheduledTimer(withTimeInterval: config.approvalTimeoutSeconds, repeats: false) { [weak self] _ in
            self?.resolveApproval(false, reason: "Nessuna risposta vocale entro il tempo limite", ack: "Nessuna risposta: annullo.")
        }
        refreshIdleState()
    }

    /// Clic su Sì o No nel reattore: vale come la risposta a voce, senza frasi di conferma.
    func answerApprovalButton(_ sì: Bool) {
        guard let a = approvals.first else { hud.conferma = false; return }
        if speaker.isBusy && a.voce { speaker.stop() }
        resolveApproval(sì, reason: sì ? "Confermato dall'utente con il pulsante Sì" : "L'utente ha premuto No", ack: "")
    }

    func answerApproval(_ n: String) {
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
                let id = approvals.first?.id ?? UUID()
                speaker.speak("Sì o no, \(h)?") { [weak self] in self?.startWaitingForAnswer(id) }
            }
        }
    }

    private func resolveApproval(_ allow: Bool, reason: String, ack: String) {
        approvalTimer?.invalidate()
        awaitingAnswer = false
        hud.conferma = false
        guard !approvals.isEmpty else { return }
        let a = approvals.removeFirst()
        Log.write("permesso \(allow ? "concesso" : "negato"): \(a.action) — \(reason)")
        a.done(allow, reason)
        if ack.isEmpty { NSSound(named: "Tink")?.play() } else { speaker.speak(ack) }
        if !approvals.isEmpty { askNextApproval() } else { refreshIdleState() }
    }
}
