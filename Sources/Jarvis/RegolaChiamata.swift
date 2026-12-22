import Foundation

/// Decide quali processi col microfono aperto sono davvero in chiamata. Una chiamata ha anche l'altra voce, cioè
/// audio in uscita. Un processo che tiene il microfono per `limit` secondi senza che nessuna app suoni (un servizio
/// di sistema, un registratore dimenticato) smette di contare: altrimenti Jarvis a riposo resterebbe sordo per ore,
/// come il 21/12 con historicalaudiod. Torna a contare se riproduce audio lui stesso o se chiude e riapre il microfono.
struct RegolaChiamata {
    let limit: TimeInterval
    private var silentSince: [Int32: Date] = [:]
    private var excluded: Set<Int32> = []

    init(limit: TimeInterval = 300) { self.limit = limit }

    /// `calls`: i processi da considerare in chiamata; `dropped`: quelli appena esclusi (per il registro).
    mutating func update(mic: Set<Int32>, output: Set<Int32>, now: Date) -> (calls: Set<Int32>, dropped: Set<Int32>) {
        excluded = excluded.intersection(mic).subtracting(output)
        silentSince = silentSince.filter { mic.contains($0.key) }
        var dropped: Set<Int32> = []
        for pid in mic where !excluded.contains(pid) {
            guard output.isEmpty else { silentSince[pid] = nil; continue }
            let since = silentSince[pid] ?? now
            silentSince[pid] = since
            if now.timeIntervalSince(since) >= limit { dropped.insert(pid) }
        }
        excluded.formUnion(dropped)
        return (mic.subtracting(excluded), dropped)
    }
}
