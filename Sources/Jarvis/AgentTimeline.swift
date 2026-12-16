import Foundation

/// Un passaggio della cronologia di un agente: strumento usato, testo intermedio, sottoagente, cambio di stato.
struct AgentStep: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case status, tool, text, subagent, error }
    var id: Int
    var at: Date
    var kind: Kind
    var text: String

    /// Passaggi conservati per agente: oltre, si scartano i più vecchi.
    static let limit = 300
}

/// Toglie dai testi mostrati password, codici, chiavi e token.
enum Redact {
    static let mask = "•••"

    private static func rx(_ p: String) -> NSRegularExpression {
        // I pattern sono costanti: se uno non compila è un errore di programmazione.
        try! NSRegularExpression(pattern: p, options: [])
    }

    /// (pattern, sostituzione) applicati in ordine.
    private static let rules: [(NSRegularExpression, String)] = [
        // utente:password dentro un URL
        (rx(#"(?i)([a-z][a-z0-9+.-]*://)[^\s/@:]+:[^\s/@]+@"#), "$1\(mask)@"),
        // Authorization: Bearer/Basic/Token xxx
        (rx(#"(?i)\b(bearer|basic|token)\s+[A-Za-z0-9._~+/=-]{6,}"#), "$1 \(mask)"),
        // chiave=valore, chiave: valore, "chiave": "valore", ANCHE_KEY=valore
        (rx(#"(?i)\b([A-Za-z0-9_.-]*(?:pass(?:word|wd|phrase)?|pwd|secret|token|api[_-]?key|apikey|access[_-]?key|private[_-]?key|client[_-]?secret|_key|otp|pin|cvv|cvc|iban|codice|verification[_-]?code|auth[_-]?code)[A-Za-z0-9_]*)(["']?\s*[=:]\s*)(["']?)[^\s"'&;,}]+"#), "$1$2$3\(mask)"),
        // --password xxx, --token=xxx, -pass xxx
        (rx(#"(?i)(--?(?:password|passwd|pass|token|secret|api-key|apikey|key|otp|pin)(?:=|\s+))(["']?)[^\s"']+"#), "$1$2\(mask)"),
        // sudo -S con la password in pipe: echo xxx | sudo -S
        (rx(#"(?i)\b(echo|printf)\s+(["']?)[^|]{1,80}?\2\s*\|\s*sudo\s+-S"#), "$1 \(mask) | sudo -S"),
        // formati noti di chiavi
        (rx(#"\b(?:sk|pk|rk)[-_](?:live|test|ant|proj)?[-_]?[A-Za-z0-9_-]{12,}"#), mask),
        (rx(#"\b(?:ghp|gho|ghs|ghu|github_pat|glpat|xox[abprs]|whsec|AIza)[_-]?[A-Za-z0-9_-]{12,}"#), mask),
        (rx(#"\bAKIA[0-9A-Z]{16}\b"#), mask),
        (rx(#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#), mask),
        (rx(#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)"#), mask),
        // numeri di carta (13-19 cifre, anche a gruppi)
        (rx(#"\b(?:\d[ -]?){12,18}\d\b"#), mask),
        // codici di verifica isolati dopo parole come "codice", "code", "OTP"
        (rx(#"(?i)\b(codice|code|otp|pin)(\s+(?:di\s+verifica\s+|è\s+|is\s+)?)(\d{4,8})\b"#), "$1$2\(mask)"),
    ]

    /// Stringhe opache lunghe con lettere e cifre (token, chiavi esadecimali o base64).
    private static let opaque = rx(#"[A-Za-z0-9_+=]{32,}"#)

    static func clean(_ input: String) -> String {
        var s = input
        for (re, tpl) in rules {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: tpl)
        }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in opaque.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let piece = ns.substring(with: m.range)
            guard piece.contains(where: \.isNumber), piece.contains(where: \.isLetter) else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + mask
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}

/// Testi leggibili per la cronologia, ricavati dal flusso stream-json di Claude Code.
enum StepText {
    /// Riga breve, una sola, senza segreti.
    static func excerpt(_ s: String, max: Int = 240) -> String {
        let flat = s.replacingOccurrences(of: "\r", with: " ")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let clean = Redact.clean(flat)
        return clean.count > max ? String(clean.prefix(max - 1)) + "…" : clean
    }

    private static func shortPath(_ p: String) -> String {
        let parts = p.split(separator: "/")
        return parts.count <= 2 ? p : "…/" + parts.suffix(2).joined(separator: "/")
    }

    /// Descrizione di una chiamata a uno strumento, con il dettaglio utile e mai il contenuto dei comandi segreti.
    static func tool(_ name: String, _ input: [String: Any]) -> String {
        func str(_ k: String) -> String { (input[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let text: String
        switch name {
        case "Bash":
            let d = str("description"), c = str("command")
            text = "Eseguo: " + (d.isEmpty ? c : d)
        case "Read": text = "Leggo " + shortPath(str("file_path"))
        case "Write": text = "Scrivo " + shortPath(str("file_path"))
        case "Edit", "MultiEdit": text = "Modifico " + shortPath(str("file_path"))
        case "NotebookEdit": text = "Modifico " + shortPath(str("notebook_path"))
        case "Grep": text = "Cerco «\(str("pattern"))» nei file"
        case "Glob": text = "Cerco file \(str("pattern"))"
        case "WebSearch": text = "Cerco sul web: \(str("query"))"
        case "WebFetch":
            let host = URL(string: str("url"))?.host ?? str("url")
            text = "Leggo la pagina \(host)"
        case "Agent", "Task": text = "Avvio un sottoagente: \(str("description"))"
        case "TodoWrite": text = "Aggiorno la lista dei passi"
        case "ToolSearch": text = "Carico gli strumenti che servono"
        case "Skill": text = "Uso l'abilità \(str("skill"))"
        default:
            if name.hasPrefix("mcp__") {
                let bits = name.dropFirst(5).components(separatedBy: "__")
                let server = (bits.first ?? "").replacingOccurrences(of: "claude_ai_", with: "").replacingOccurrences(of: "_", with: " ")
                let action = (bits.count > 1 ? bits[1] : "").replacingOccurrences(of: "_", with: " ")
                if server == "jarvis" {
                    text = action == "guarda" ? "Guardo lo schermo" : "Agisco sullo schermo"
                } else if server.lowercased().contains("computer") {
                    let a = str("action")
                    text = "Agisco sullo schermo" + (a.isEmpty ? "" : ": \(a)")
                } else {
                    text = "\(server): \(action)"
                }
            } else {
                text = "Uso \(name)"
            }
        }
        return excerpt(text)
    }
}
