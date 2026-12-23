import Foundation

/// Controllo periodico dell'ascolto. Il 22/12 un'eccezione dell'audio di macOS ha ucciso il timer che segue l'audio
/// delle altre app: Jarvis è rimasto in modalità musica per 14 minuti, con il microfono acceso e il riconoscimento fermo.
/// Una misura vale solo se si ripete due volte di fila: dopo un blocco breve o uno stop del Mac i timer sono in ritardo.
struct RegolaSentinella {
    enum Azione: Equatable { case riavviaMicrofono, riavviaControlloAudio }

    /// Secondi senza notizie oltre i quali qualcosa è fermo.
    let limite: TimeInterval
    /// Dopo tre riavvii inutili del microfono si riprova più di rado.
    let pausaLunga: TimeInterval
    private var microfonoFermo = 0
    private var controlloFermo = 0
    private var riavvii = 0
    private var ultimoRiavvio = Date.distantPast

    init(limite: TimeInterval = 5, pausaLunga: TimeInterval = 60) {
        self.limite = limite
        self.pausaLunga = pausaLunga
    }

    /// `audio`: secondi dall'ultimo buffer del microfono; `controllo`: dall'ultimo giro sull'audio delle altre app
    /// (nil = non attivo).
    mutating func valuta(audio: TimeInterval, controllo: TimeInterval?, now: Date) -> [Azione] {
        var azioni: [Azione] = []
        if audio > limite {
            microfonoFermo += 1
            if microfonoFermo >= 2, riavvii < 3 || now.timeIntervalSince(ultimoRiavvio) >= pausaLunga {
                azioni.append(.riavviaMicrofono)
                microfonoFermo = 0
                riavvii += 1
                ultimoRiavvio = now
            }
        } else {
            microfonoFermo = 0
            // Il riavvio azzera il conto dei secondi: è guarito solo se l'audio arriva ancora dopo un po'.
            if now.timeIntervalSince(ultimoRiavvio) > limite * 4 { riavvii = 0 }
        }
        controlloFermo = (controllo ?? 0) > limite ? controlloFermo + 1 : 0
        if controlloFermo >= 2 {
            azioni.append(.riavviaControlloAudio)
            controlloFermo = 0
        }
        return azioni
    }
}

/// Quando si apre e si chiude da solo l'ascolto in modalità musica.
enum RegolaAscoltoMusica {
    /// Dopo che Jarvis ha parlato. Una domanda sì/no apre il microfono anche a riposo: le conferme degli agenti
    /// arrivano spesso lì, e la risposta a voce andava persa (registro 22/12 11:58: «Nessuna risposta»).
    static func riapre(sveglio: Bool, attendeConferma: Bool, haChiesto: Bool, secondiDallAscolto: TimeInterval) -> Bool {
        attendeConferma || (sveglio && haChiesto && secondiDallAscolto < 120)
    }

    /// Senza parole si chiude dopo 8 s, ma una conferma resta aperta finché scade la domanda.
    static func chiudeSenzaParole(secondi: TimeInterval, attendeConferma: Bool) -> Bool {
        secondi > 8 && !attendeConferma
    }
}
