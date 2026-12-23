import Foundation

/// Sorveglia l'ascolto: se il microfono non dà più audio o il controllo sulle altre app si è fermato, lo scrive nel
/// registro e rimette in moto ciò che è fermo. Nel registro finiscono solo tempi e stati, mai audio o parole.
extension AppController {
    func avviaSentinella() {
        sentinellaTimer?.invalidate()
        sentinellaTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.controllaAscolto() }
    }

    private func controllaAscolto() {
        guard greeted, !shuttingDown, !listener.microfonoSpento else { return }
        let audio = listener.secondiSenzaAudio
        let controllo = config.musicMode ? audioAltrui.secondiDallUltimoGiro : nil
        for azione in sentinella.valuta(audio: audio, controllo: controllo, now: Date()) {
            switch azione {
            case .riavviaMicrofono:
                Log.write("sentinella: nessun audio dal microfono da \(Int(audio)) s → lo riavvio (\(statoAscolto))")
                listener.riavviaMicrofono()
            case .riavviaControlloAudio:
                Log.write("sentinella: controllo sull'audio delle altre app fermo da \(Int(controllo ?? 0)) s → lo riavvio (\(statoAscolto))")
                audioAltrui.start()
            }
        }
        // A cancello chiuso Jarvis non sente chi lo chiama: una riga ogni 5 minuti dice perché.
        if listener.gateOpen { sordoDa = nil; return }
        let da = sordoDa ?? Date()
        if sordoDa == nil { sordoDa = da; sordoRegistrato = da }
        if Date().timeIntervalSince(sordoRegistrato) >= 300 {
            sordoRegistrato = Date()
            Log.write("riconoscimento fermo da \(Int(Date().timeIntervalSince(da) / 60)) minuti (\(statoAscolto))")
        }
    }

    private var statoAscolto: String {
        let chi = isCallMode ? audioAltrui.callApps : (audioAltrui.playing ? audioAltrui.apps : [])
        return "modalità \(micMode.rawValue), sveglio=\(awake), cancello=\(listener.gateOpen ? "aperto" : "chiuso"), "
            + "ascolto=\(listener.isListening), microfono=\(listener.microfonoAttivo ? "attivo" : "fermo"), "
            + "altre app: \(chi.isEmpty ? "nessuna" : chi.joined(separator: ", "))"
    }
}
