import Foundation

/// Regole sul testo riconosciuto, senza dipendenze dall'interfaccia (provate da scripts/test.sh).
enum TextRules {
    static func normalize(_ s: String) -> String {
        s.lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "it_IT"))
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(.whitespaces).inverted).joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
    }

    static func isDeactivation(_ n: String) -> Bool {
        let words = n.split(separator: " ")
        guard words.count <= 5 else { return false }
        return ["disattivati", "disattivarti", "disattiva jarvis", "spegniti", "spegni jarvis", "chiudi jarvis", "jarvis spegni", "jarvis disattiva", "buonanotte jarvis"]
            .contains { n.contains($0) }
    }

    /// "mandala direttamente", "senza chiedere conferma", "non chiedermi conferma"…
    static func waivesConfirmation(_ n: String) -> Bool {
        ["senza chiedere conferma", "senza chiedermi conferma", "senza conferma", "non chiedermi conferma",
         "non chiedere conferma", "non serve conferma", "mandala direttamente", "inviala direttamente",
         "mandalo direttamente", "invialo direttamente", "manda direttamente", "invia direttamente",
         "procedi direttamente", "fallo direttamente", "senza chiedermi niente", "non chiedermi niente"]
            .contains { n.contains($0) }
    }

    /// "Sveglia Jarvis" (anche "svegliati Jarvis", "Jarvis sveglia"): restituisce la richiesta che segue,
    /// con maiuscole, accenti e punteggiatura originali, o "" se non c'è.
    /// Con `atStart` il richiamo vale solo in testa alla frase: a metà discorso sono parole come le altre.
    static func wakeCommand(_ text: String, atStart: Bool = false) -> String? {
        var words: [(norm: String, end: String.Index)] = []
        var i = text.startIndex
        while i < text.endIndex {
            guard text[i].isLetter || text[i].isNumber else { i = text.index(after: i); continue }
            var j = i
            while j < text.endIndex, text[j].isLetter || text[j].isNumber { j = text.index(after: j) }
            words.append((normalize(String(text[i..<j])), j))
            i = j
        }
        guard let v = words.firstIndex(where: { $0.norm.hasPrefix("svegli") }), !atStart || words[..<v].allSatisfy({ ["ok","okay","ehi","hey","allora","jarvis"].contains($0.norm) || isJarvisWord($0.norm) }) else { return nil }
        let lo = max(0, v - 1), hi = min(words.count - 1, v + 2)
        guard let name = (lo...hi).last(where: { isJarvisWord(words[$0].norm) }) else { return nil }
        let rest = text[words[max(name, v)].end...]
        return String(rest.drop(while: { !$0.isLetter && !$0.isNumber })).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isJarvisWord(_ w: String) -> Bool {
        ["jarvis", "jarvi", "giarvis", "jervis", "gervis", "jarvas", "garvis", "jarbis", "giarvi"].contains(w)
            || (w.count >= 5 && (w.contains("arvi") || w.contains("ervi")))
    }

    /// Vale solo se la frase è il congedo stesso (con al più qualche cortesia): "rimandalo a dopo" resta una richiesta.
    static func isSleepRequest(_ n: String) -> Bool {
        let courtesy: Set<String> = ["jarvis", "ok", "okay", "grazie", "adesso", "ora", "pure", "bene", "perfetto"]
        let core = n.split(separator: " ").map(String.init).filter { !courtesy.contains($0) }.joined(separator: " ")
        return ["dormi", "vai a dormire", "torna a dormire", "riposo", "a riposo", "torna a riposo", "vai a riposo",
                "a dopo", "basta cosi", "puoi andare", "va basta"].contains(core)
    }

    // MARK: interruzione a voce
    // Mentre Jarvis parla il microfono sente anche lui: contano solo le parole che Jarvis non sta dicendo.

    private static let bargeWords: Set<String> = ["jarvis", "stop", "fermati", "fermo", "aspetta", "basta", "zitto", "silenzio"]

    static func words(_ s: String) -> [String] { normalize(s).split(separator: " ").map(String.init) }

    /// Una parola di stop, oppure tre parole estranee tra le ultime cinque.
    static func isBargeIn(heard: String, spoken: Set<String>) -> Bool {
        let tail = words(heard).suffix(5)
        if tail.contains(where: { bargeWords.contains($0) && !spoken.contains($0) }) { return true }
        return tail.filter { $0.count > 2 && !spoken.contains($0) && !$0.contains(where: \.isNumber) }.count >= 3
    }

    /// Toglie dall'inizio della frase l'eco di Jarvis rimasta nella trascrizione.
    static func stripEcho(_ heard: String, spoken: Set<String>) -> String {
        heard.split(separator: " ").drop { token in
            words(String(token)).allSatisfy { spoken.contains($0) && !bargeWords.contains($0) }
        }.joined(separator: " ")
    }

    // MARK: trascrizione che riparte
    // Il riconoscimento on-device, dopo una breve pausa, a volte ricomincia da zero: il testo nuovo sostituisce
    // il vecchio invece di allungarlo. Quel testo va tenuto, altrimenti la frase dell'utente sparisce a metà.

    /// `previousStart`/`currentStart`: istante del primo segmento riconosciuto (secondi dall'inizio dell'ascolto).
    static func isRestart(previous: String, current: String, previousStart: Double, currentStart: Double) -> Bool {
        let p = words(previous), c = words(current)
        guard !p.isEmpty, !c.isEmpty else { return false }
        // Stesso inizio: è la stessa trascrizione che si corregge o si allunga.
        let pHead = Array(p.prefix(4))
        if c.prefix(2).allSatisfy(pHead.contains) { return false }
        if currentStart > previousStart + 0.8 { return true }
        return c.count * 2 < p.count
    }

    // MARK: compiti dettati
    // Il coordinatore chiude la risposta con blocchi <task titolo="…">istruzioni</task> e <annulla>t2</annulla>:
    // l'interfaccia li toglie dalla voce e avvia (o ferma) gli agenti.

    struct DictatedTask: Equatable {
        let title: String
        let brief: String
        /// Usa schermo, mouse o browser: questi compiti lavorano uno alla volta.
        var usesScreen = false
    }

    static func parseTasks(_ s: String) -> (tasks: [DictatedTask], cancel: [String]) {
        var tasks: [DictatedTask] = []
        var cancel: [String] = []
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)
        let attr = { (name: String, tag: String) -> String? in
            guard let re = try? NSRegularExpression(pattern: name + "\\s*=\\s*[\"“”']([^\"“”']*)[\"“”']", options: [.caseInsensitive]),
                  let m = re.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length)) else { return nil }
            return (tag as NSString).substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let re = try? NSRegularExpression(pattern: "<task(\\s[^>]*)?>([\\s\\S]*?)</task\\s*>", options: [.caseInsensitive]) {
            for m in re.matches(in: s, range: full) {
                let tag = m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1))
                let title = attr("titolo", tag) ?? ""
                let screen = TextRules.normalize(attr("schermo", tag) ?? "")
                let brief = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !brief.isEmpty else { continue }
                tasks.append(DictatedTask(title: title.isEmpty ? String(brief.prefix(40)) : title, brief: brief,
                                          usesScreen: ["si", "yes", "true", "1"].contains(screen)))
            }
        }
        if let re = try? NSRegularExpression(pattern: "<annulla\\s*>([^<]*)</annulla\\s*>", options: [.caseInsensitive]) {
            for m in re.matches(in: s, range: full) {
                cancel += ns.substring(with: m.range(at: 1)).lowercased()
                    .split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init).filter { !$0.isEmpty }
            }
        }
        return (tasks, cancel)
    }

    /// Nasconde alla voce i blocchi <task>…</task> e <annulla>…</annulla> mentre la risposta arriva a pezzi.
    struct MarkupFilter {
        private static let openers = [("<task", "</task>"), ("<annulla", "</annulla>")]
        private var pending = ""
        private var closing: String?

        mutating func feed(_ chunk: String) -> String {
            pending += chunk
            var out = ""
            while true {
                if let close = closing {
                    if let r = pending.range(of: close, options: .caseInsensitive) {
                        pending = String(pending[r.upperBound...])
                        closing = nil
                        continue
                    }
                    pending = String(pending.suffix(close.count - 1)) // può contenere l'inizio del tag di chiusura
                    return out
                }
                let hits = Self.openers.compactMap { o in pending.range(of: o.0, options: .caseInsensitive).map { ($0, o.1) } }
                if let (r, close) = hits.min(by: { $0.0.lowerBound < $1.0.lowerBound }) {
                    out += pending[..<r.lowerBound]
                    pending = String(pending[r.upperBound...])
                    closing = close
                    continue
                }
                // Un "<" in coda potrebbe essere l'inizio di un blocco: lo trattengo finché non si capisce.
                if let lt = pending.range(of: "<", options: .backwards) {
                    let tail = pending[lt.lowerBound...].lowercased()
                    if Self.openers.contains(where: { $0.0.hasPrefix(tail) }) {
                        out += pending[..<lt.lowerBound]
                        pending = String(pending[lt.lowerBound...])
                        return out
                    }
                }
                out += pending
                pending = ""
                return out
            }
        }

        mutating func finish() -> String {
            let rest = closing == nil ? pending : ""
            pending = ""
            closing = nil
            return rest
        }
    }

    static func isStop(_ n: String) -> Bool {
        ["stop", "basta", "fermati", "silenzio", "zitto", "annulla", "lascia stare", "jarvis stop", "jarvis basta"].contains(n)
    }

    /// Frase detta dopo la risposta a una conferma. Dopo un sì nessuna: l'azione parte e basta, senza
    /// ripetere per cosa è stato dato il consenso. Dopo un no resta "Annullato.".
    static func approvalAck(allowed: Bool) -> String { allowed ? "" : "Annullato." }

    static func parseYesNo(_ n: String) -> Bool? {
        let words = Set(n.split(separator: " ").map(String.init))
        let no: Set<String> = ["no", "non", "annulla", "negativo", "fermo", "fermati", "aspetta", "stop", "nego", "lascia"]
        let yes: Set<String> = ["si", "certo", "procedi", "vai", "ok", "okay", "confermo", "conferma", "affermativo", "fallo", "esatto", "perfetto", "assolutamente", "prego", "sicuro", "va"]
        if !words.isDisjoint(with: no) { return false }
        if !words.isDisjoint(with: yes) { return true }
        return nil
    }

    private static let danglingWords: Set<String> = [
        "e", "ed", "o", "ma", "pero", "che", "quando", "mentre", "se", "perche", "come", "cioe", "quindi", "poi", "allora",
        "esempio", "tipo", "di", "a", "da", "in", "con", "su", "per", "tra", "fra", "il", "lo", "la", "i", "gli", "le",
        "un", "uno", "una", "del", "della", "dei", "delle", "al", "alla", "nel", "nella", "sul", "sulla", "ehm", "mmm",
    ]

    /// Frase lasciata a metà: congiunzione, preposizione o articolo in coda, virgola, due punti, puntini.
    static func isUnfinished(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix(",") || t.hasSuffix(":") || t.hasSuffix("...") || t.hasSuffix("…") { return true }
        return danglingWords.contains(normalize(t).split(separator: " ").last.map(String.init) ?? "")
    }

    /// Secondi di silenzio dopo i quali la frase si chiude. La pausa lunga (`base`, scelta dall'utente per avere
    /// il tempo di pensare) resta per il parlato libero; si chiude prima solo quando la frase è chiaramente finita:
    /// un sì o un no atteso, "sveglia Jarvis" da solo, un comando breve e chiuso, una domanda compiuta.
    static func silenceWait(for text: String, base: Double, expectingAnswer: Bool) -> Double {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return base }
        if isUnfinished(t) { return base * 1.8 }
        let n = normalize(t)
        let count = n.split(separator: " ").count
        if expectingAnswer && count <= 4 && parseYesNo(n) != nil { return min(base, 0.8) }
        if wakeCommand(t) == "" && count <= 4 { return min(base, 1.2) }
        if count <= 3 && (isStop(n) || isSleepRequest(n) || quickReplies.contains(n)) { return min(base, 1.2) }
        if t.hasSuffix("?") && count >= 3 { return min(base, 2.0) }
        return base
    }

    /// Frase che può partire in anticipo verso Claude durante una breve pausa (risposta preparata in silenzio,
    /// detta solo se la frase si chiude identica). Esclusi i comandi gestiti dall'app e le frasi a metà.
    static func canSpeculate(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = normalize(t)
        guard n.split(separator: " ").count >= 2, !isUnfinished(t) else { return false }
        if isDeactivation(n) || isSleepRequest(n) || isStop(n) || waivesConfirmation(n) { return false }
        if wakeCommand(t, atStart: true) != nil { return false }
        return true
    }

    /// La frase finale è la stessa inviata in anticipo (punteggiatura e maiuscole a parte).
    static func sameUtterance(_ a: String, _ b: String) -> Bool { normalize(a) == normalize(b) }

    private static let quickReplies: Set<String> = [
        "si", "no", "ok", "okay", "grazie", "grazie mille", "perfetto", "va bene", "certo", "esatto", "si grazie",
        "no grazie", "si procedi", "procedi", "ok grazie", "perfetto grazie",
    ]

    /// Fine frase: . ! ? … ; : seguiti da spazio, oppure a capo. Le frasi troppo lunghe si spezzano alla virgola.
    static func sentenceBoundary(in s: String) -> String.Index? {
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            let next = s.index(after: i)
            if c == "\n" { return next }
            if ".!?…;:".contains(c), next < s.endIndex, s[next] == " " || s[next] == "\n" {
                if s.distance(from: s.startIndex, to: i) >= 3 { return next }
            }
            i = next
        }
        if s.count > 240, let comma = s.range(of: ", ", options: .backwards) { return comma.upperBound }
        return nil
    }
}
