import Foundation

/// Segnala la fine di un processo solo dopo che il suo stdout è stato letto tutto.
///
/// La chiusura del processo e gli ultimi dati dello stdout arrivano su code diverse: senza questo, l'avviso di
/// uscita può precedere l'ultima riga (il `result` con il resoconto), che andrebbe persa. Se lo stdout resta aperto
/// perché lo tiene un processo figlio, dopo `grace` secondi dall'uscita si segnala comunque.
/// Va usato solo dal thread principale.
final class ExitAfterOutput {
    private var outputClosed = false
    private var status: Int32?
    private var fired = false
    private let grace: TimeInterval
    private let onExit: (Int32) -> Void

    init(grace: TimeInterval = 2, onExit: @escaping (Int32) -> Void) {
        self.grace = grace
        self.onExit = onExit
    }

    /// Lo stdout è arrivato in fondo (tutti i dati precedenti sono già stati consegnati sul thread principale).
    func outputDidClose() {
        outputClosed = true
        fireIfReady()
    }

    func processDidExit(_ code: Int32) {
        status = code
        fireIfReady()
        if !fired {
            DispatchQueue.main.asyncAfter(deadline: .now() + grace) { [weak self] in self?.fire() }
        }
    }

    private func fireIfReady() {
        if outputClosed, status != nil { fire() }
    }

    private func fire() {
        guard !fired, let status else { return }
        fired = true
        onExit(status)
    }
}
