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
        let n = unifyName(n)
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
            || shortNames.contains(w) || wakeOnlyShortNames.contains(w)
    }

    /// "J" (detto "gei"): l'utente lo usa come "Jarvis" dal 2026-12-11. Il riconoscimento italiano lo scrive
    /// J, Jay, Gei, Jei… Solo forme che in italiano non sono parole comuni, così non scatta nel parlato normale.
    static let shortNames: Set<String> = ["j", "jay", "jey", "jei", "gei", "gey"]
    /// Forme ambigue ("gay", "g"), valide solo accanto a "sveglia": da sole sono parole qualsiasi.
    private static let wakeOnlyShortNames: Set<String> = ["gay", "g"]

    /// Sostituisce "J" e le varianti strette del nome con "jarvis", per le frasi fatte ("spegni J", "J stop").
    static func unifyName(_ n: String) -> String {
        n.split(separator: " ").map { isNameCall(String($0)) ? "jarvis" : String($0) }.joined(separator: " ")
    }

    /// Vale solo se la frase è il congedo stesso (con al più qualche cortesia): "rimandalo a dopo" resta una richiesta.
    static func isSleepRequest(_ n: String) -> Bool {
        let n = unifyName(n)
        let courtesy: Set<String> = ["jarvis", "ok", "okay", "grazie", "adesso", "ora", "pure", "bene", "perfetto"]
        let core = n.split(separator: " ").map(String.init).filter { !courtesy.contains($0) }.joined(separator: " ")
        return ["dormi", "vai a dormire", "torna a dormire", "riposo", "a riposo", "torna a riposo", "vai a riposo",
                "a dopo", "basta cosi", "puoi andare", "va basta"].contains(core)
    }

    /// "Vai in stand-by", "No Jarvis, standby", "J stand by"…: stesso effetto di ⌥⌘J (a riposo).
    /// Vale solo se la frase è il comando stesso: "il Mac va in stand-by da solo" resta una richiesta.
    static func isStandbyRequest(_ n: String) -> Bool {
        let courtesy: Set<String> = ["jarvis", "no", "ok", "okay", "ehi", "hey", "allora", "dai", "grazie", "adesso",
                                     "ora", "pure", "bene", "perfetto", "si", "subito", "per", "favore", "piacere"]
        var words = unifyName(n).split(separator: " ").map(String.init)
        while let w = words.first, courtesy.contains(w) { words.removeFirst() }
        while let w = words.last, courtesy.contains(w) { words.removeLast() }
        // Verbo e preposizione facoltativi davanti: "vai in", "mettiti in", "torna in modalità"…
        let verbs: Set<String> = ["vai", "va", "mettiti", "metti", "torna", "passa", "entra", "resta", "rimani"]
        if let w = words.first, verbs.contains(w) { words.removeFirst() }
        if let w = words.first, ["in", "a", "nel", "nella"].contains(w) { words.removeFirst() }
        if let w = words.first, ["modalita", "modo"].contains(w) { words.removeFirst() }
        guard (1...3).contains(words.count) else { return false }
        // "standby", "stand by", "stand bye", "stend bai", "stanbai", "stand-by" (normalizzato "stand by")…
        let joined = words.joined()
        return joined.range(of: #"^st[ae]n[dt]?(by|bye|bai|bay|bi)$"#, options: .regularExpression) != nil
    }

    // MARK: interruzione a voce
    // Mentre Jarvis parla il microfono sente anche lui: contano solo le parole che Jarvis non sta dicendo.

    private static let bargeWords: Set<String> = ["jarvis", "stop", "fermati", "fermo", "aspetta", "basta", "zitto", "silenzio"]

    static func words(_ s: String) -> [String] { normalize(s).split(separator: " ").map(String.init) }

    /// Una parola di stop, oppure tre parole estranee tra le ultime cinque.
    static func isBargeIn(heard: String, spoken: Set<String>) -> Bool {
        let tail = words(heard).suffix(5)
        if tail.contains(where: { (bargeWords.contains($0) || isNameCall($0)) && !spoken.contains($0) }) { return true }
        return tail.filter { $0.count > 2 && !spoken.contains($0) && !$0.contains(where: \.isNumber) }.count >= 3
    }

    /// Il nome detto per chiamarlo: varianti strette (isJarvisWord accetta anche "servizio", "osservi"…), più "J".
    static func isNameCall(_ w: String) -> Bool {
        ["jarvis", "jarvi", "giarvis", "giarvi", "jervis", "gervis", "jarvas", "garvis", "jarbis", "giarbis"].contains(w)
            || w.hasPrefix("jarv") || w.hasPrefix("giarv") || shortNames.contains(w)
    }

    /// Richiamo mentre Jarvis parla: una delle `keywords` ("jarvis", "basta", "fermati") tra le ultime parole sentite
    /// che Jarvis non sta pronunciando in questo momento (`recentSpoken` = frase in corso e quella prima, dove può
    /// stare l'eco). Restituisce la parola trovata: basta da sola a fermarlo, senza impronta.
    static func stopKeyword(heard: String, recentSpoken: Set<String>, keywords: [String]) -> String? {
        let keys = Set(keywords.map(normalize))
        let callsName = keys.contains("jarvis") && !recentSpoken.contains(where: isNameCall)
        for w in words(heard).suffix(4).reversed() {
            if isNameCall(w) { if callsName { return w } else { continue } }
            if keys.contains(w) && !recentSpoken.contains(w) { return w }
        }
        return nil
    }

    /// Toglie dall'inizio della frase l'eco di Jarvis rimasta nella trascrizione.
    static func stripEcho(_ heard: String, spoken: Set<String>) -> String {
        heard.split(separator: " ").drop { token in
            words(String(token)).allSatisfy { spoken.contains($0) && !bargeWords.contains($0) && !isNameCall($0) }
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
        ["stop", "basta", "fermati", "silenzio", "zitto", "annulla", "lascia stare", "jarvis stop", "jarvis basta"].contains(unifyName(n))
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
        // "Adesso", "No aspetta", "Ok quindi": solo un attacco, il resto deve ancora arrivare (registro 13/12 20:31).
        if !expectingAnswer && isOpenerOnly(n) { return base * 1.8 }
        if expectingAnswer && count <= 4 && parseYesNo(n) != nil { return min(base, 0.8) }
        if wakeCommand(t) == "" && count <= 4 { return min(base, 1.2) }
        if count <= 3 && (isStop(n) || isSleepRequest(n) || isStandbyRequest(n) || quickReplies.contains(n)) { return min(base, 1.2) }
        if t.hasSuffix("?") && count >= 3 { return min(base, 2.0) }
        return base
    }

    /// Frase che può partire in anticipo verso Claude durante una breve pausa (risposta preparata in silenzio,
    /// detta solo se la frase si chiude identica). Esclusi i comandi gestiti dall'app e le frasi a metà.
    static func canSpeculate(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = normalize(t)
        guard n.split(separator: " ").count >= 2, !isUnfinished(t), !isOpenerOnly(n) else { return false }
        if isDeactivation(n) || isSleepRequest(n) || isStandbyRequest(n) || isStop(n) || waivesConfirmation(n) { return false }
        if wakeCommand(t, atStart: true) != nil { return false }
        return true
    }

    /// La frase finale è la stessa inviata in anticipo (punteggiatura e maiuscole a parte).
    static func sameUtterance(_ a: String, _ b: String) -> Bool { normalize(a) == normalize(b) }

    /// Parole che aprono un discorso senza dire ancora nulla ("adesso", "aspetta", "allora", "senti").
    private static let openers: Set<String> = [
        "adesso", "ora", "allora", "aspetta", "aspetti", "ascolta", "ascolti", "senti", "senta", "guarda", "guardi",
        "dunque", "quindi", "cioe", "ehm", "mmm", "beh", "praticamente", "comunque", "inoltre", "poi", "intanto",
    ]
    /// Parole che possono accompagnare un attacco senza aggiungere contenuto ("no aspetta", "ok allora", "Jarvis senti").
    private static let fillers: Set<String> = [
        "no", "si", "ok", "okay", "ma", "e", "ed", "pero", "allora", "jarvis", "j", "jay", "gei", "signore", "un", "attimo",
        "momento", "secondo", "aspetta", "anzi", "invece",
    ]

    /// Frase breve fatta solo di attacchi e riempitivi: l'utente sta ancora pensando a cosa dire.
    /// Normalizzata (`normalize`). Le risposte brevi a una domanda di Jarvis non passano di qui (vedi `silenceWait`).
    static func isOpenerOnly(_ n: String) -> Bool {
        let words = n.split(separator: " ").map(String.init)
        guard !words.isEmpty, words.count <= 4 else { return false }
        return words.contains { openers.contains($0) } && words.allSatisfy { openers.contains($0) || fillers.contains($0) }
    }

    // MARK: correzioni della trascrizione

    /// Errori ricorrenti del riconoscimento italiano su nomi e termini inglesi dell'utente, visti nel registro.
    /// Solo sostituzioni senza ambiguità: le parole che possono essere giuste ("cloud", "cuochi") restano,
    /// e le chiarisce Claude col glossario del prompt (Persona).
    private static let corrections: [(pattern: String, replacement: String)] = [
        // "V sud code", "via Sea code", "in via code", "via e scode" (registro 13/12) → VS Code
        (#"\b(?:v|vi|via|ve|vs)\s*(?:e\s+)?(?:sud|sea|es|esse|s)?\s*s?code\b"#, "VS Code"),
        // "cloud code", "cload code", "clod code" → Claude Code
        (#"\b(?:cloud|cload|clod|clode|claud|clau)\s+code\b"#, "Claude Code"),
        // "Raia", "Raya" → RYA (Raise Your Audience)
        (#"\b(?:raia|raya|rya)\b"#, "RYA"),
        // "Rai Radio audience", "Rain Audience" → Raise Your Audience
        (#"\b(?:(?:raise|rais|rain|reis|reise)\s+(?:(?:your|you|ior|iour|radio)\s+)?|rai\s+(?:your|you|ior|iour|radio)\s+)audience\b"#, "Raise Your Audience"),
        // "TC io", "T C io", "TCI O", "ti ci io" → TCIO
        (#"\b(?:t\s*c\s*i\s*o|t\s*c\s+io|ti\s+ci\s+io|tci\s+o)\b"#, "TCIO"),
        // "Comit", "comitta" → commit
        (#"\bcomit(?=\b|ta|tare|tato|to)"#, "commit"),
        // "Highfield", "Ibfield" → Higgsfield
        (#"\b(?:high|ib|hig|higs|hicks|ix)\s*field\b"#, "Higgsfield"),
    ]

    /// "cartella … TCO / Ticino io": vale TCIO solo se si parla di una cartella.
    private static let folderTCIO = #"\b(?:tco|ticino,?\s+io)\b"#

    static func fixTranscript(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var s = text
        for c in corrections {
            s = s.replacingOccurrences(of: c.pattern, with: c.replacement, options: [.regularExpression, .caseInsensitive])
        }
        if s.range(of: #"\bcartell[ae]\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            s = s.replacingOccurrences(of: folderTCIO, with: "TCIO", options: [.regularExpression, .caseInsensitive])
        }
        return s
    }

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
