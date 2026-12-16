import AppKit

/// Permessi a voce: le richieste dell'hook (di Jarvis o degli agenti) diventano domande sì/no, una alla volta.
extension AppController {
    // MARK: permessi a voce

    func enqueueApproval(_ action: String, agentId: String, id: UUID = UUID(), _ done: @escaping (Bool, String) -> Void) {
        let agent = agentId.isEmpty ? nil : crew.agent(agentId)
        if agent?.autoApprove ?? (agentId.isEmpty && autoApproveTurn) {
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
        approvals.removeFirst()
        speaker.speak("Lascio perdere la domanda precedente, \(h): è scaduta.")
        if !approvals.isEmpty { askNextApproval() } else { refreshIdleState() }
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
}
