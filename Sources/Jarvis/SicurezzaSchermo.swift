import Foundation

/// Quando un'azione sullo schermo chiede un sì a voce. Regole riprese dal filtro di sicurezza di Freefall
/// (`freefall/src/freefall/safety/gate.py` e `decide/local.py`, MIT), ridotte a ciò che l'utente ha scelto:
/// inviare, eliminare, pagare, inserire una password. Tutto il resto parte senza domande.
/// Nessuna dipendenza dall'interfaccia (provato da scripts/test.sh).
enum SicurezzaSchermo {
    // MARK: combinazioni di tasti

    /// Tasti nella sintassi di Freefall ("cmd", "shift", "delete", "return", "q"…). Nil = nessuna domanda.
    static func combinazione(_ tasti: [String]) -> String? {
        let s = Set(tasti)
        if [["cmd", "delete"], ["cmd", "shift", "delete"], ["cmd", "option", "delete"]].contains(where: { Set($0) == s }) {
            return "eliminare o spostare nel Cestino gli elementi selezionati"
        }
        if [["cmd", "return"], ["cmd", "shift", "d"]].contains(where: { Set($0) == s }) {
            return "inviare il messaggio con la scorciatoia da tastiera"
        }
        if [["cmd", "q"], ["cmd", "option", "q"]].contains(where: { Set($0) == s }) { return "chiudere l'applicazione" }
        return nil
    }

    // MARK: nomi di pulsanti e campi

    enum Categoria: String {
        case invio = "inviare", eliminazione = "eliminare", pagamento = "pagare", disdetta = "disdire"
    }

    private static let regole: [(Categoria, String)] = [
        (.invio, #"invia|inviare|inviala|invialo|invio messaggio|spedisci|spedire|manda|mandare|pubblica|pubblicare|posta ora|"#
            + #"send|sending|submit|publish|post|tweet|resend"#),
        (.eliminazione, #"elimina|eliminare|eliminalo|eliminala|elimina definitivamente|cancella|cancellare|rimuovi|rimuovere|"#
            + #"sposta nel cestino|svuota(?: il)? cestino|butta|delete|deleting|remove|erase|trash|move to trash|empty trash|"#
            + #"permanently|uninstall|disinstalla"#),
        (.pagamento, #"paga|pagare|paga ora|pagamento|acquista|acquistare|compra|comprare|ordina ora|conferma ordine|"#
            + #"conferma l ordine|conferma e paga|procedi al pagamento|procedi all acquisto|completa l acquisto|checkout|"#
            + #"buy|buy now|purchase|pay|pay now|place order|order now|complete purchase|transfer|bonifico|"#
            + #"invia denaro|send money|abbonati|sottoscrivi|subscribe"#),
        (.disdetta, #"disdici|annulla (?:l |il |la )?(?:abbonamento|iscrizione|ordine|account|piano)|disiscriviti|"#
            + #"cancella (?:l |il )?account|elimina (?:l |il )?account|unsubscribe|cancel subscription|cancel (?:my |the )?(?:plan|order|account)"#),
    ]

    /// Pulsanti che tornano indietro: in un dialogo dal testo rischioso ("Eliminare il file?") non chiedono nulla.
    private static let indietro = #"annulla|no|non ora|chiudi|indietro|mantieni|tieni|non eliminare|non inviare|"#
        + #"cancel|no thanks|not now|close|back|dismiss|keep|never mind|don t .*"#

    static func normalizza(_ s: String) -> String {
        s.lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "it_IT"))
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(.whitespaces).inverted).joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
    }

    private static func trova(_ pattern: String, in s: String, intero: Bool = false) -> Bool {
        let p = intero ? "^(?:\(pattern))$" : "\\b(?:\(pattern))\\b"
        return s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// La categoria di un nome di pulsante, link o voce di menu, se è rischioso.
    static func categoria(_ nome: String) -> Categoria? {
        let n = normalizza(nome)
        guard !n.isEmpty else { return nil }
        // "Disdici abbonamento" prima di "elimina": la frase più specifica vince.
        for (c, p) in regole.reversed() where trova(p, in: n) { return c }
        return nil
    }

    static func tornaIndietro(_ nome: String) -> Bool { trova(indietro, in: normalizza(nome), intero: true) }

    /// Premere un elemento: chiede se il suo nome è rischioso, oppure se sta in un dialogo dal testo rischioso
    /// e non è un pulsante che torna indietro. `app` serve solo alla frase.
    static func premere(nome: String, dialogo: String?, app: String?) -> String? {
        let dove = app.map { " in \($0)" } ?? ""
        let etichetta = nome.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = categoria(etichetta) {
            return "\(verbo(c)), premendo «\(corto(etichetta))»\(dove)"
        }
        if let d = dialogo, let c = categoria(d), !tornaIndietro(etichetta) {
            let cosa = etichetta.isEmpty ? "il pulsante" : "«\(corto(etichetta))»"
            return "\(verbo(c)): premo \(cosa) nel dialogo «\(corto(d, 70))»\(dove)"
        }
        return nil
    }

    /// Scrivere in un campo: password sempre; testo con un a capo fuori da un'area di testo (equivale a Invio).
    static func scrivere(testo: String, campoPassword: Bool, areaDiTesto: Bool, nomeCampo: String, app: String?) -> String? {
        let dove = app.map { " in \($0)" } ?? ""
        if campoPassword { return "inserire una password\(nomeCampo.isEmpty ? "" : " nel campo «\(corto(nomeCampo))»")\(dove)" }
        if !areaDiTesto, testo.contains("\n") || testo.contains("\r") {
            return "scrivere un testo che va a capo, cioè preme Invio e può inviarlo\(dove)"
        }
        return nil
    }

    /// Regola dell'utente (16/12): un prompt o un comando da dare a uno strumento di sviluppo si incolla e si
    /// invia subito. Valgono le app di sviluppo (terminali, editor, Xcode, Claude, ChatGPT, Codex) e, nel browser,
    /// le pagine degli assistenti e degli strumenti di sviluppo riconosciute dal titolo della finestra.
    static let appSviluppo: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "org.alacritty",
        "net.kovidgoyal.kitty", "com.github.wez.wezterm", "co.zeit.hyper", "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.Zed",
        "com.apple.dt.Xcode", "com.anthropic.claudefordesktop", "com.openai.chat", "com.openai.codex",
        "com.sublimetext.4", "com.panic.Nova", "com.google.android.studio",
    ]

    static func sviluppo(bundle: String?, app: String?, titolo: String?) -> Bool {
        if let b = bundle, appSviluppo.contains(b) || b.hasPrefix("com.jetbrains.") { return true }
        guard Istantanei.isBrowser(app), let t = titolo?.lowercased() else { return false }
        return t.range(of: #"\b(claude|chatgpt|codex|lovable|bolt|v0|replit|github|gitlab|cursor|gemini|ai studio|perplexity|vercel|supabase|localhost)\b"#,
                       options: .regularExpression) != nil
    }

    /// Nelle app di sviluppo l'invio di un prompt (Invio, ⌘Invio, pulsante «Invia», testo che va a capo) non chiede;
    /// password, eliminazioni e pagamenti sì.
    static func filtra(_ rischio: String?, sviluppo: Bool) -> String? {
        guard let r = rischio, sviluppo else { return rischio }
        return r.hasPrefix("inviare") || r.hasPrefix("scrivere un testo che va a capo") ? nil : r
    }

    /// Mail e messaggi: la conferma non si salta mai, nemmeno con "senza chiedere conferma".
    static func èMessaggio(_ azione: String) -> Bool { azione.hasPrefix("inviare") }

    static func verbo(_ c: Categoria) -> String {
        switch c {
        case .invio: return "inviare"
        case .eliminazione: return "eliminare"
        case .pagamento: return "pagare o acquistare"
        case .disdetta: return "disdire un abbonamento o un account"
        }
    }

    static func corto(_ s: String, _ n: Int = 40) -> String {
        let t = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return t.count <= n ? t : String(t.prefix(n - 1)) + "…"
    }
}
