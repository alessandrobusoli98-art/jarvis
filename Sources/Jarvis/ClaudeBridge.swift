import Foundation

/// Sessione persistente di Claude Code in modalità headless (stream-json in ingresso e in uscita).
/// Usa l'abbonamento con cui Claude Code è già autenticato: nessuna chiave API.
final class ClaudeBridge {
    /// Tempo concesso all'hook dei permessi. Deve superare l'attesa più lunga dello script (hooks/approve.py:
    /// 60 s di anticipo + 480 s di risposta): così è sempre lo script a decidere (e nel dubbio nega) e mai
    /// Claude Code a interromperlo, con un esito che dipenderebbe da come tratta un hook scaduto.
    static let hookTimeoutSeconds = 600

    var onReady: (() -> Void)?
    var onText: ((String) -> Void)?
    var onTextBlockEnd: (() -> Void)?
    var onToolUse: ((String) -> Void)?
    var onTurnComplete: ((Bool) -> Void)?
    var onExit: ((Int32) -> Void)?

    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var inTextBlock = false
    private var requestCounter = 0

    private let claudePath: String
    private let arguments: [String]
    private let environment: [String: String]

    init(claudePath: String, config: JarvisConfig, persona: String, hookCommand: String, port: UInt16, token: String) {
        self.claudePath = claudePath
        var args = [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--append-system-prompt", persona,
            "--settings", ClaudeBridge.settingsJSON(hookCommand: hookCommand, config: config),
            "--permission-mode", "manual",
            "--permission-prompts", "none",
            "--disable-slash-commands",
            // Occhi e mani sullo schermo (Freefall), serviti dall'app stessa sul canale dei permessi.
            "--mcp-config", ClaudeBridge.mcpConfig(port: port, token: token, agentId: ""),
        ]
        if !config.model.isEmpty { args += ["--model", config.model] }
        if !config.effort.isEmpty { args += ["--effort", config.effort] }
        arguments = args
        environment = ClaudeBridge.environment(port: port, token: token)
    }

    /// Impostazioni comuni a Jarvis e ai suoi agenti: hook dei permessi a voce e plugin spenti.
    /// Contesto più leggero per i limiti del piano: i plugin installati (Vercel, ecc.) restano spenti
    /// solo in queste sessioni; i connettori claude.ai (Gmail, Drive, ClickUp) restano disponibili.
    static func settingsJSON(hookCommand: String, config: JarvisConfig) -> String {
        var disabledPlugins: [String: Bool] = [:]
        let pluginsFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/plugins/installed_plugins.json")
        if let data = try? Data(contentsOf: pluginsFile),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let plugins = (obj["plugins"] as? [String: Any]) ?? obj
            for id in plugins.keys where id.contains("@") { disabledPlugins[id] = false }
        }
        let settings: [String: Any] = [
            "enabledPlugins": disabledPlugins,
            "hooks": [
                "PreToolUse": [[
                    "matcher": "*",
                    "hooks": [["type": "command", "command": hookCommand, "timeout": ClaudeBridge.hookTimeoutSeconds]]
                ]]
            ]
        ]
        return String(data: (try? JSONSerialization.data(withJSONObject: settings)) ?? Data(), encoding: .utf8) ?? "{}"
    }

    /// Server MCP `jarvis` (SchermoMCP) sul canale locale di Jarvis. `agentId` dice per quale compito
    /// le conferme a voce vengono chieste (vuoto = la sessione principale).
    static func mcpConfig(port: UInt16, token: String, agentId: String) -> String {
        var headers = ["X-Jarvis-Token": token]
        if !agentId.isEmpty { headers["X-Jarvis-Agent"] = agentId }
        let cfg: [String: Any] = ["mcpServers": [SchermoMCP.nomeServer: [
            "type": "http", "url": "http://127.0.0.1:\(port)/mcp", "headers": headers,
        ]]]
        return String(data: (try? JSONSerialization.data(withJSONObject: cfg)) ?? Data(), encoding: .utf8) ?? "{}"
    }

    static func environment(port: UInt16, token: String) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        env["JARVIS_PORT"] = String(port)
        env["JARVIS_TOKEN"] = token
        return env
    }

    func start() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claudePath)
        p.arguments = arguments
        p.environment = environment
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe

        let exit = ExitAfterOutput { [weak self] code in self?.onExit?(code) }
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                DispatchQueue.main.async { exit.outputDidClose() }
                return
            }
            DispatchQueue.main.async { self?.consume(d) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            if let s = String(data: d, encoding: .utf8) { Log.write("claude stderr: \(s.trimmingCharacters(in: .whitespacesAndNewlines))") }
        }
        p.terminationHandler = { proc in
            let code = proc.terminationStatus
            DispatchQueue.main.async { exit.processDidExit(code) }
        }
        try p.run()
        process = p
        stdin = inPipe.fileHandleForWriting
        Log.write("claude avviato (pid \(p.processIdentifier))")
    }

    func send(_ text: String) {
        write(["type": "user", "message": ["role": "user", "content": [["type": "text", "text": text]]]])
        Log.write("utente: \(text)")
    }

    /// Interrompe il turno in corso (stesso messaggio di controllo usato dall'Agent SDK).
    func interrupt() {
        requestCounter += 1
        write(["type": "control_request", "request_id": "jarvis-\(requestCounter)", "request": ["subtype": "interrupt"]])
    }

    func stop() {
        process?.terminationHandler = nil
        process?.terminate()
        process = nil
    }

    private func write(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        do { try stdin?.write(contentsOf: data + Data([0x0A])) } catch { Log.write("scrittura su claude fallita: \(error)") }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard !line.isEmpty, let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            handle(obj)
        }
    }

    private func handle(_ obj: [String: Any]) {
        switch obj["type"] as? String {
        case "system":
            if obj["subtype"] as? String == "init" { onReady?() }
        case "stream_event":
            // Ignora gli eventi dei subagenti: si legge solo l'agente principale.
            if let parent = obj["parent_tool_use_id"], !(parent is NSNull) { return }
            guard let ev = obj["event"] as? [String: Any] else { return }
            switch ev["type"] as? String {
            case "content_block_start":
                let block = ev["content_block"] as? [String: Any]
                let type = block?["type"] as? String
                inTextBlock = type == "text"
                if type == "tool_use", let name = block?["name"] as? String { onToolUse?(name) }
            case "content_block_delta":
                if let delta = ev["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String { onText?(text) }
            case "content_block_stop":
                if inTextBlock { onTextBlockEnd?() }
                inTextBlock = false
            default: break
            }
        case "result":
            let isError = obj["is_error"] as? Bool ?? false
            if let r = obj["result"] as? String { Log.write("jarvis: \(r)") }
            onTurnComplete?(isError)
        default: break
        }
    }
}
