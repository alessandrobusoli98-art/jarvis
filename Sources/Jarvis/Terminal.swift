import AppKit

// MARK: Terminale

enum Terminal {
    /// Riapre la sessione dell'agente in Terminale, per approfondire con Claude Code.
    static func resume(sessionId: String, cwd: String? = nil) {
        let safe = sessionId.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        run("cd \(cwd.map(shellQuote) ?? "~") && claude --resume \(safe)")
    }

    /// Si collega a una sessione in sottofondo (`claude --bg`).
    static func attach(id: String) {
        run("claude attach \(id.filter { $0.isLetter || $0.isNumber || $0 == "-" })")
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func run(_ command: String) {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if let err { Log.write("Terminale non aperto: \(err)") }
    }
}
