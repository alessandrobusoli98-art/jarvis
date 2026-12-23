import Foundation

// Voci «da rivedere» e «da approfondire» dei resoconti, con le loro spunte: quelle dell'utente (Mac e iPhone)
// e quelle messe da Jarvis a fine giro (ControlloVoci), che portano motivo e prova e si annullano.

/// Punto preso da un resoconto, spuntabile nel centro di controllo.
struct ReviewItem: Identifiable, Hashable {
    enum Kind: String { case rivedere, approfondire }
    let key: String
    let tag: String
    let text: String
    let date: Date
    /// Compito da cui viene il punto (assente per i punti sollevati dalla verifica finale).
    var agentId: String? = nil
    var kind: Kind = .rivedere
    var id: String { kind.rawValue + key }
}

extension BatchReport {
    /// Punti da rivedere (stessa logica del resoconto): compiti falliti, punti segnalati, verifiche non superate.
    var reviewItems: [ReviewItem] {
        var out: [(String, String, String?)] = []
        for a in agents where a.status != .cancelled {
            if a.status == .failed { out.append((a.title, "Non portato a termine: \(a.report?.sintesi ?? "")", a.id)) }
            for p in a.report?.daRivedere ?? [] { out.append((a.title, p, a.id)) }
            if let c = verification?.verifiche.first(where: { $0.id == a.id }), !c.verificato {
                out.append((a.title, "Verifica non superata: \(c.nota)", a.id))
            }
        }
        for p in verification?.daRivedere ?? [] { out.append(("Verifica", p, nil)) }
        return items(out, .rivedere)
    }

    var deepenItems: [ReviewItem] {
        var out: [(String, String, String?)] = []
        for a in agents where a.status != .cancelled {
            for p in a.report?.daApprofondire ?? [] { out.append((a.title, p, a.id)) }
        }
        for p in verification?.daApprofondire ?? [] { out.append(("Verifica", p, nil)) }
        return items(out, .approfondire)
    }

    /// La chiave "<fine in secondi>|<compito>|<testo>" è condivisa con il ponte dell'iPhone (cruscotto.py).
    private func items(_ list: [(String, String, String?)], _ kind: ReviewItem.Kind) -> [ReviewItem] {
        let stamp = Int(endedAt.timeIntervalSince1970)
        return list.map { ReviewItem(key: "\(stamp)|\($0.0)|\($0.1)", tag: $0.0, text: $0.1, date: endedAt, agentId: $0.2, kind: kind) }
    }

    /// Giorni per cui un punto resta negli elenchi.
    static let reviewDays = 7.0

    /// Resoconti dal più recente: tutti quelli degli ultimi 7 giorni e comunque gli ultimi `atLeast`.
    static func recent(atLeast: Int = 15) -> [(url: URL, report: BatchReport)] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: JarvisConfig.reportsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let since = Date().addingTimeInterval(-reviewDays * 86400)
        var out: [(url: URL, report: BatchReport)] = []
        for url in files {
            guard let d = try? Data(contentsOf: url), let r = try? dec.decode(BatchReport.self, from: d) else { continue }
            if out.count >= atLeast && r.endedAt < since { break }
            out.append((url, r))
        }
        return out
    }
}

/// Punti dello stesso compito nello stesso resoconto, nell'ordine in cui arrivano.
struct ReviewGroup: Identifiable {
    let tag: String
    let date: Date
    var items: [ReviewItem]
    var id: String { "\(date.timeIntervalSince1970)|\(tag)" }

    static func make(_ items: [ReviewItem]) -> [ReviewGroup] {
        var out: [ReviewGroup] = []
        for i in items {
            if let g = out.firstIndex(where: { $0.tag == i.tag && $0.date == i.date }) { out[g].items.append(i) }
            else { out.append(ReviewGroup(tag: i.tag, date: i.date, items: [i])) }
        }
        return out
    }
}

/// Voce chiusa da Jarvis. `riaperta`: l'utente ha annullato la chiusura, quindi non si richiude più da sola.
struct ChiusuraAutomatica: Codable, Equatable {
    var motivo: String
    var prova: String
    var quando: Date
    var riaperta = false
}

/// Spunte su disco. `rivisti.json` (elenco di chiavi) è condiviso con l'iPhone: si rilegge subito prima di scrivere,
/// così nessuna spunta va persa, e si scrive in modo atomico. `chiusure-automatiche.json` conserva i motivi.
/// Le voci più vecchie di 30 giorni si tolgono: i loro resoconti non compaiono più negli elenchi.
enum Spunte {
    static let rivistiURL = JarvisConfig.dir.appendingPathComponent("rivisti.json")
    static let chiusureURL = JarvisConfig.dir.appendingPathComponent("chiusure-automatiche.json")

    static func rivisti() -> Set<String> { leggiRivisti() ?? [] }

    /// nil = il file c'è ma non si legge: chi scrive deve fermarsi, altrimenti cancellerebbe tutte le spunte.
    private static func leggiRivisti() -> Set<String>? {
        guard FileManager.default.fileExists(atPath: rivistiURL.path) else { return [] }
        guard let d = try? Data(contentsOf: rivistiURL), let a = try? JSONDecoder().decode([String].self, from: d) else { return nil }
        return Set(a)
    }

    @discardableResult
    static func aggiorna(_ change: (inout Set<String>) -> Void) -> Set<String>? {
        guard var keys = leggiRivisti() else { Log.write("spunte non salvate: rivisti.json non si legge"); return nil }
        change(&keys)
        keys = keys.filter(recente)
        do {
            try JSONEncoder().encode(keys.sorted()).write(to: rivistiURL, options: .atomic)
            return keys
        } catch {
            Log.write("spunte non salvate: \(error.localizedDescription)")
            return nil
        }
    }

    static func chiusure() -> [String: ChiusuraAutomatica] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let d = try? Data(contentsOf: chiusureURL) else { return [:] }
        return (try? dec.decode([String: ChiusuraAutomatica].self, from: d)) ?? [:]
    }

    private static func salva(_ c: [String: ChiusuraAutomatica]) -> Bool {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(c.filter { recente($0.key) }) else { return false }
        return (try? d.write(to: chiusureURL, options: .atomic)) != nil
    }

    /// Spunta le voci con il loro motivo. Restituisce quante ne ha chiuse: salta quelle già spuntate e quelle
    /// che l'utente ha riaperto (dal Mac, o dal telefono: in quel caso il motivo c'è ma la spunta manca).
    @discardableResult
    static func chiudi(_ voci: [(key: String, chiusura: ChiusuraAutomatica)]) -> Int {
        guard let spuntate = leggiRivisti() else { return 0 }
        var c = chiusure()
        let nuove = voci.filter { c[$0.key] == nil && !spuntate.contains($0.key) }
        guard !nuove.isEmpty else { return 0 }
        for v in nuove { c[v.key] = v.chiusura }
        // Prima i motivi: una spunta senza spiegazione non deve mai comparire.
        guard salva(c), aggiorna({ $0.formUnion(nuove.map(\.key)) }) != nil else { return 0 }
        return nuove.count
    }

    /// L'utente annulla una chiusura automatica (o toglie una spunta sua).
    @discardableResult
    static func riapri(_ key: String) -> Set<String>? {
        var c = chiusure()
        if c[key] != nil { c[key]?.riaperta = true; _ = salva(c) }
        return aggiorna { $0.remove(key) }
    }

    private static func recente(_ key: String) -> Bool {
        (Double(key.split(separator: "|", maxSplits: 1).first ?? "") ?? 0) >= Date().addingTimeInterval(-30 * 86400).timeIntervalSince1970
    }
}
