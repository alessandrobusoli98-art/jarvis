import Foundation

/// Comandi istantanei: frasi brevi e inequivocabili eseguite sullo schermo in pochi millisecondi, senza passare
/// da Claude. Grammatica ripresa da Freefall (`freefall/src/freefall/instant.py`, MIT) e riscritta in italiano.
/// Solo corrispondenze esatte: "apri Safari" è istantaneo, "apri Safari e cerca il meteo" va a Claude.
/// Nessuna dipendenza dall'interfaccia (provato da scripts/test.sh).
enum Istantanei {
    enum Azione: Equatable {
        /// `tacche` da tre righe ciascuna.
        case scorri(giu: Bool, tacche: Int)
        /// Una pagina = 85% dell'altezza della finestra (resta un po' di contesto).
        case scorriPagine(giu: Bool, pagine: Double)
        /// "ancora" / "ancora un po'": ripete l'ultimo scorrimento (entro 15 s), `meta` = metà.
        case ripeti(meta: Bool)
        /// Combinazione nella sintassi di Freefall: "cmd+t", "control+shift+tab", "return".
        case tasti(String)
        case clic(doppio: Bool, destro: Bool)
        case digita(String)
        /// Nome di un'app o percorso di una cartella (`~/Desktop`).
        case apri(String)
    }

    static let finestraRipetizione: TimeInterval = 15
    static let tacchePredefinite = 3

    /// `browser`: l'app in primo piano è un browser (scorciatoie come ⌘T valgono solo lì).
    static func riconosci(_ testo: String, browser: Bool) -> Azione? {
        let grezzo = testo.trimmingCharacters(in: .whitespacesAndNewlines)
        if let t = digita(grezzo) { return .digita(t) }
        let n = pulisci(TextRules.normalize(grezzo))
        guard !n.isEmpty, n.split(separator: " ").count <= 7 else { return nil }

        if let a = scorrimento(n) { return a }
        if let a = ripetizione(n) { return a }
        if let a = scheda(n, browser: browser) { return a }
        if let a = clic(n) { return a }
        if let a = premi(n) { return a }
        if let a = apri(n) { return a }
        return nil
    }

    // MARK: pulizia

    /// Toglie il nome ("Jarvis", "J"), le cortesie e i riempitivi in testa e in coda.
    static func pulisci(_ n: String) -> String {
        var w = n.split(separator: " ").map(String.init)
        let testa: Set<String> = ["jarvis", "j", "jay", "gei", "jey", "jei", "ok", "okay", "allora", "ehi", "dai"]
        while let f = w.first, testa.contains(f) { w.removeFirst() }
        var s = w.joined(separator: " ")
        for p in ["per favore ", "per piacere ", "puoi ", "potresti ", "riesci a "] where s.hasPrefix(p) {
            s = String(s.dropFirst(p.count))
        }
        for p in [" per favore", " per piacere", " grazie", " jarvis", " j"] where s.hasSuffix(p) {
            s = String(s.dropLast(p.count))
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static func match(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$"),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : (Range(r, in: s).map { String(s[$0]) } ?? "")
        }
    }

    private static let numeri: [String: Int] = [
        "un": 1, "una": 1, "uno": 1, "due": 2, "tre": 3, "quattro": 4, "cinque": 5, "sei": 6, "sette": 7,
        "otto": 8, "nove": 9, "dieci": 10,
    ]

    private static func numero(_ s: String) -> Int? { Int(s) ?? numeri[s] }

    // MARK: scorrimento

    private static let giu = "giu|basso|sotto"
    private static let su = "su|alto|sopra"

    static func scorrimento(_ n: String) -> Azione? {
        let dir = "(?:(?:in|verso il|verso l|piu) )?(\(giu)|\(su))"
        // "scorri giù di due pagine", "pagina giù", "mezza pagina su"
        if let m = match(n, "(?:scorri|vai|spostati|scendi|sali)? ?\(dir) di (mezza|una|un|due|tre|quattro|cinque|\\d{1,2}) pagin[ae]") {
            let p = m[2] == "mezza" ? 0.5 : Double(numero(m[2]) ?? 1)
            return .scorriPagine(giu: verso(m[1]), pagine: min(p, 10))
        }
        if let m = match(n, "(mezza )?pagina (giu|su|sotto|sopra)") {
            return .scorriPagine(giu: verso(m[2]), pagine: m[1].isEmpty ? 1 : 0.5)
        }
        // "scorri giù", "scorri verso l'alto di cinque", "vai giù un po'"
        let quanto = "(?: (un po|un pochino|un pochettino|poco|tanto|molto|parecchio|di (\\d{1,2}|un|una|due|tre|quattro|cinque|sei|sette|otto|nove|dieci)(?: volte| tacche| righe| scatti)?))?"
        if let m = match(n, "(?:scorri|vai|spostati|torna) \(dir)\(quanto)") {
            return .scorri(giu: verso(m[1]), tacche: tacche(m[2], m[3]))
        }
        if let m = match(n, "(scendi|sali)(?: (?:giu|su))?\(quanto)") {
            return .scorri(giu: m[1] == "scendi", tacche: tacche(m[2], m[3]))
        }
        return nil
    }

    private static func verso(_ w: String) -> Bool { ["giu", "basso", "sotto"].contains(w) }

    private static func tacche(_ quanto: String, _ n: String) -> Int {
        if !n.isEmpty { return min(max(numero(n) ?? tacchePredefinite, 1), 30) }
        switch quanto {
        case "un po", "un pochino", "un pochettino", "poco": return 1
        case "tanto", "molto", "parecchio": return 8
        default: return tacchePredefinite
        }
    }

    static func ripetizione(_ n: String) -> Azione? {
        if match(n, "ancora|ancora una volta|di piu|ancora di piu|un altro|un altra volta|altro") != nil { return .ripeti(meta: false) }
        if match(n, "ancora un po|ancora un pochino|un altro po|un altro pochino|un pochino|un po di piu") != nil { return .ripeti(meta: true) }
        return nil
    }

    // MARK: schede e scorciatoie

    static func scheda(_ n: String, browser: Bool) -> Azione? {
        let tab = "(?:scheda|tab)"
        if match(n, "(?:(?:vai|passa) alla )?(?:\(tab) (?:successiva|seguente|dopo)|(?:prossima|successiva) \(tab))") != nil {
            return .tasti("control+tab")
        }
        if match(n, "(?:(?:vai|passa|torna) alla )?(?:scheda|tab) precedente") != nil { return .tasti("control+shift+tab") }
        if match(n, "zoom (?:avanti|in|piu)|ingrandisci(?: la pagina| il testo)?|aumenta lo zoom") != nil { return .tasti("cmd++") }
        if match(n, "zoom (?:indietro|out|meno)|rimpicciolisci(?: la pagina| il testo)?|riduci lo zoom|diminuisci lo zoom") != nil {
            return .tasti("cmd+-")
        }
        guard browser else { return nil }
        if match(n, "(?:apri )?(?:una )?nuova (?:scheda|tab)") != nil { return .tasti("cmd+t") }
        if match(n, "(?:torna |vai )?indietro|(?:torna alla )?pagina precedente") != nil { return .tasti("cmd+left") }
        if match(n, "(?:vai alla )?pagina successiva|vai avanti di una pagina") != nil { return .tasti("cmd+right") }
        if match(n, "ricarica(?: la pagina)?|aggiorna la pagina") != nil { return .tasti("cmd+r") }
        if match(n, "(?:torna |vai |scorri )?(?:in cima|all inizio)(?: della pagina| alla pagina)?") != nil { return .tasti("cmd+up") }
        if match(n, "(?:vai |scorri )?(?:in fondo|alla fine)(?: della pagina| alla pagina)?") != nil { return .tasti("cmd+down") }
        if match(n, "(?:cerca|trova) (?:nella|in questa|sulla) pagina") != nil { return .tasti("cmd+f") }
        return nil
    }

    // MARK: clic e tasti

    static func clic(_ n: String) -> Azione? {
        if match(n, "(?:fai )?(?:un )?(?:clic|click|clicca|clicca qui|clicca li|clicca la)") != nil { return .clic(doppio: false, destro: false) }
        if match(n, "(?:fai )?(?:un )?doppio (?:clic|click)|clicca due volte") != nil { return .clic(doppio: true, destro: false) }
        if match(n, "(?:fai )?(?:un )?(?:clic|click|clicca) (?:con il )?(?:tasto )?destro|tasto destro") != nil {
            return .clic(doppio: false, destro: true)
        }
        return nil
    }

    private static let modificatori: [String: String] = [
        "comando": "cmd", "command": "cmd", "cmd": "cmd", "mela": "cmd",
        "control": "control", "controllo": "control", "ctrl": "control", "contrl": "control",
        "opzione": "option", "option": "option", "alt": "option",
        "maiuscolo": "shift", "maiuscole": "shift", "maiusc": "shift", "shift": "shift", "fn": "fn",
    ]
    private static let tastiNome: [String: String] = [
        "invio": "return", "enter": "return", "return": "return", "esc": "escape", "escape": "escape",
        "tab": "tab", "tabulazione": "tab", "spazio": "space", "cancella": "delete", "backspace": "delete",
        "home": "home", "fine": "end", "su": "up", "giu": "down", "destra": "right", "sinistra": "left",
    ]
    /// Lettere come le scrive il riconoscimento quando vengono pronunciate ("comando ti" = ⌘T).
    private static let lettere: [String: String] = [
        "bi": "b", "ci": "c", "di": "d", "effe": "f", "gi": "g", "acca": "h", "elle": "l", "emme": "m",
        "enne": "n", "pi": "p", "qu": "q", "cu": "q", "erre": "r", "esse": "s", "ti": "t", "vu": "v",
        "zeta": "z", "ics": "x", "ipsilon": "y", "cappa": "k", "kappa": "k",
    ]

    static func premi(_ n: String) -> Azione? {
        // Tasti da soli, senza "premi": solo quelli che non sono anche parole d'uso comune.
        if match(n, "invio|premi invio|a capo|vai a capo") != nil { return .tasti("return") }
        guard n.hasPrefix("premi ") || n.hasPrefix("tasto ") else { return nil }
        var w = n.split(separator: " ").map(String.init).dropFirst()
        if w.first == "il" || w.first == "tasto" { w = w.dropFirst() }
        if w.first == "tasto" { w = w.dropFirst() }
        var tasti: [String] = []
        var i = w.startIndex
        while i < w.endIndex {
            let t = w[i]
            i += 1
            if t == "piu" || t == "e" || t == "insieme" { continue }
            if t == "freccia" || t == "pagina" {
                guard i < w.endIndex else { return nil }
                let d = w[i]
                i += 1
                switch (t, d) {
                case ("freccia", "su"), ("freccia", "alto"): tasti.append("up")
                case ("freccia", "giu"), ("freccia", "basso"): tasti.append("down")
                case ("freccia", "destra"): tasti.append("right")
                case ("freccia", "sinistra"): tasti.append("left")
                case ("pagina", "su"): tasti.append("pageup")
                case ("pagina", "giu"): tasti.append("pagedown")
                default: return nil
                }
                continue
            }
            if let m = modificatori[t] { tasti.append(m); continue }
            if let k = tastiNome[t] { tasti.append(k); continue }
            if let l = lettere[t] { tasti.append(l); continue }
            if t.count == 1, let c = t.first, c.isLetter || c.isNumber { tasti.append(t); continue }
            return nil
        }
        let principali = tasti.filter { !["cmd", "control", "option", "shift", "fn"].contains($0) }
        guard principali.count == 1 else { return nil }
        return .tasti(tasti.joined(separator: "+"))
    }

    /// "digita ciao a tutti": il testo resta com'è stato detto (maiuscole comprese). "Scrivi" resta a Claude:
    /// "scrivi una mail ad Anna" è un compito, non un testo da battere.
    static func digita(_ grezzo: String) -> String? {
        let low = grezzo.lowercased()
        var corpo = grezzo
        var trovato = false
        for p in ["jarvis, ", "jarvis ", "j, ", "j "] where low.hasPrefix(p) { corpo = String(grezzo.dropFirst(p.count)); break }
        for p in ["digita ", "digita: ", "batti "] where corpo.lowercased().hasPrefix(p) {
            corpo = String(corpo.dropFirst(p.count))
            trovato = true
            break
        }
        guard trovato else { return nil }
        var t = corpo.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, let f = t.first, let l = t.last, "\"«“'".contains(f), "\"»”'".contains(l) { t = String(t.dropFirst().dropLast()) }
        if t.hasSuffix(".") && !t.hasSuffix("..") { t.removeLast() }
        t = t.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.count > 500 ? nil : t
    }

    // MARK: apri

    private static let cartelle: [String: String] = [
        "scrivania": "~/Desktop", "desktop": "~/Desktop", "download": "~/Downloads", "downloads": "~/Downloads",
        "documenti": "~/Documents", "immagini": "~/Pictures", "musica": "~/Music", "filmati": "~/Movies",
        "applicazioni": "/Applications", "home": "~", "inizio": "~",
    ]
    /// Parole che rendono "apri X" un compito: "apri la mail di Anna", "apri Safari e cerca".
    private static let compito: Set<String> = [
        "e", "poi", "di", "del", "della", "dello", "dei", "degli", "delle", "da", "dal", "con", "per", "su", "sul",
        "sulla", "in", "nel", "nella", "a", "al", "alla", "che", "dove", "quando", "se", "ultima", "ultimo",
    ]

    static func apri(_ n: String) -> Azione? {
        guard let m = match(n, "apri (?:(l|il|lo|la|i|gli|le) )?(?:cartella |app |applicazione )?(.+)") else { return nil }
        let articolo = m[1], nome = m[2]
        let parole = nome.split(separator: " ").map(String.init)
        guard !parole.isEmpty, parole.count <= 3, !parole.contains(where: { compito.contains($0) }) else { return nil }
        if let c = cartelle[nome] { return .apri(c) }
        // "la mail", "le note", "il calendario" con l'articolo sono quasi sempre cose da cercare, non app:
        // restano a Claude, salvo i nomi d'app che si dicono sempre con l'articolo.
        if !articolo.isEmpty && !["finder", "calendario", "terminale", "app store", "browser"].contains(nome) { return nil }
        return .apri(nome)
    }

    // MARK: browser

    private static let browserNomi: Set<String> = [
        "safari", "google chrome", "chrome", "firefox", "arc", "brave browser", "brave", "microsoft edge", "opera",
        "vivaldi", "orion", "zen", "zen browser", "dia", "comet", "chromium", "duckduckgo", "safari technology preview",
    ]

    static func isBrowser(_ appName: String?) -> Bool {
        guard let a = appName?.lowercased().trimmingCharacters(in: .whitespaces) else { return false }
        return browserNomi.contains(a) || a.hasPrefix("google chrome") || a.hasPrefix("firefox")
    }
}
