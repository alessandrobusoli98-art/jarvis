import Foundation

/// Schermo per le sessioni di Claude Code avviate fuori da Jarvis (VS Code, terminale), senza voce.
///
/// Attivo solo con `schermoEsterno: true` in ~/.jarvis/config.json. All'avvio Jarvis scrive
/// ~/.jarvis/schermo-esterno.json (permessi 600) con la porta e un token dedicato, diverso da quello delle sue
/// sessioni: vale solo sul percorso /mcp (guarda e agisci), mai per i permessi dell'hook. Il ponte
/// scripts/schermo-mcp.py, registrato in Claude Code come server MCP `schermo`, legge quel file a ogni richiesta.
/// Le azioni irreversibili chiedono un sì con i pulsanti Sì / No sul reattore, mai a voce. Esc due volte ferma tutto.
enum CanaleEsterno {
    static let prefissoAgente = "esterno:"

    static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".jarvis/schermo-esterno.json")
    }

    /// Scrive porta e token, leggibili solo dall'utente.
    static func pubblica(porta: UInt16, token: String) {
        let fm = FileManager.default
        let dir = file.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let dati: [String: Any] = ["port": Int(porta), "token": token, "pid": Int(ProcessInfo.processInfo.processIdentifier)]
        guard let json = try? JSONSerialization.data(withJSONObject: dati) else { return }
        try? fm.removeItem(at: file)
        if fm.createFile(atPath: file.path, contents: json, attributes: [.posixPermissions: 0o600]) {
            Log.write("schermo esterno: canale pubblicato sulla porta \(porta)")
        } else {
            Log.write("schermo esterno: impossibile scrivere \(file.path)")
        }
    }

    static func ritira() {
        try? FileManager.default.removeItem(at: file)
    }

    /// Nome leggibile della sessione che chiede (dall'intestazione del ponte), senza caratteri di controllo.
    static func agente(sessione: String?) -> String {
        let pulito = (sessione ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let nome = String(String.UnicodeScalarView(pulito)).trimmingCharacters(in: .whitespaces)
        return prefissoAgente + (nome.isEmpty ? "Claude Code" : String(nome.prefix(60)))
    }

    static func èEsterno(_ agente: String) -> Bool { agente.hasPrefix(prefissoAgente) }
}
