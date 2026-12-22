import Foundation
import Network

/// Piccolo server HTTP su 127.0.0.1: l'hook PreToolUse di Claude Code gli chiede il permesso,
/// Jarvis lo domanda a voce e risponde con la decisione. Su `/mcp` risponde anche come server MCP
/// (strumenti dello schermo, SchermoMCP), con lo stesso token.
final class ApprovalServer {
    let token = UUID().uuidString
    /// Token delle sessioni esterne (CanaleEsterno): vale solo su /mcp e solo se `esternoAttivo`.
    let tokenEsterno = UUID().uuidString
    var esternoAttivo = false
    var onReady: ((UInt16) -> Void)?
    /// `agentId` vuoto = la sessione principale di Jarvis; altrimenti l'agente che chiede il permesso.
    /// `id` identifica la richiesta: se l'hook chiude la connessione prima della risposta (tempo scaduto,
    /// agente fermato) arriva `onCancel(id)` e la domanda va tolta dalla coda.
    var onRequest: ((_ id: UUID, _ action: String, _ tool: String, _ agentId: String, _ kind: String,
                     _ done: @escaping (Bool, String) -> Void) -> Void)?
    var onCancel: ((UUID) -> Void)?
    /// Richiesta JSON-RPC sul percorso /mcp: (richiesta, agente che chiama, risposta; nil = notifica).
    var onMCP: ((_ request: [String: Any], _ agentId: String, _ reply: @escaping ([String: Any]?) -> Void) -> Void)?
    private var listener: NWListener?

    func start() throws {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.acceptLocalOnly = true
        let l = try NWListener(using: params, on: .any)
        l.stateUpdateHandler = { [weak self, weak l] state in
            switch state {
            case .ready:
                if let port = l?.port?.rawValue { DispatchQueue.main.async { self?.onReady?(port) } }
            case .failed(let err):
                Log.write("approval server failed: \(err)")
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] conn in
            conn.start(queue: .main)
            self?.receive(conn, buffer: Data())
        }
        l.start(queue: .main)
        listener = l
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let (headers, body) = Self.parse(buf) {
                if (headers[":path"] ?? "").hasPrefix("/mcp") {
                    self.handleMCP(conn, headers: headers, body: body)
                } else {
                    self.handle(conn, headers: headers, body: body)
                }
            } else if isComplete || error != nil || buf.count > 1_000_000 {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    private static func parse(_ buf: Data) -> ([String: String], Data)? {
        guard let range = buf.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: buf.subdata(in: buf.startIndex..<range.lowerBound), encoding: .utf8) else { return nil }
        var headers: [String: String] = [:]
        let requestLine = head.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
        if requestLine.count >= 2 { headers[":method"] = String(requestLine[0]); headers[":path"] = String(requestLine[1]) }
        for line in head.components(separatedBy: "\r\n").dropFirst() {
            if let i = line.firstIndex(of: ":") {
                headers[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = buf.subdata(in: range.upperBound..<buf.endIndex)
        guard body.count >= length else { return nil }
        return (headers, body.prefix(length))
    }

    private func handle(_ conn: NWConnection, headers: [String: String], body: Data) {
        guard headers["x-jarvis-token"] == token else { respond(conn, status: "403 Forbidden", json: ["allow": false, "reason": "token"]); return }
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let action = obj["action"] as? String ?? "eseguire un'azione"
        let tool = obj["tool"] as? String ?? ""
        let agentId = obj["agent_id"] as? String ?? ""
        let kind = obj["kind"] as? String ?? ""
        guard let onRequest else { respond(conn, status: "200 OK", json: ["allow": false, "reason": "Jarvis non pronto"]); return }
        let id = UUID()
        var answered = false
        onRequest(id, action, tool, agentId, kind) { [weak self] allow, reason in
            guard !answered else { return }
            answered = true
            self?.respond(conn, status: "200 OK", json: ["allow": allow, "reason": reason])
        }
        if !answered { watchClose(conn) { [weak self] in if !answered { answered = true; self?.onCancel?(id) } } }
    }

    private func handleMCP(_ conn: NWConnection, headers: [String: String], body: Data) {
        let esterno = esternoAttivo && headers["x-jarvis-esterno"] == tokenEsterno
        guard esterno || headers["x-jarvis-token"] == token else {
            respond(conn, status: "403 Forbidden", json: ["error": "token"]); return
        }
        guard headers[":method"] == "POST" else {
            // Nessun flusso SSE aperto dal server: solo richieste e risposte JSON.
            respond(conn, status: "405 Method Not Allowed", json: [:]); return
        }
        guard let req = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], let onMCP else {
            respond(conn, status: "400 Bad Request", json: ["jsonrpc": "2.0", "id": NSNull(),
                                                             "error": ["code": -32700, "message": "richiesta non valida"]])
            return
        }
        let agente = esterno ? CanaleEsterno.agente(sessione: headers["x-jarvis-sessione"]) : (headers["x-jarvis-agent"] ?? "")
        onMCP(req, agente) { [weak self] reply in
            guard let self else { return }
            if let reply { self.respond(conn, status: "200 OK", json: reply) } else { self.respondEmpty(conn, status: "202 Accepted") }
        }
    }

    private func respondEmpty(_ conn: NWConnection, status: String) {
        let resp = Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
    }

    /// L'hook non manda altro dopo la richiesta: una lettura che si chiude vuol dire che se n'è andato.
    private func watchClose(_ conn: NWConnection, _ gone: @escaping () -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, isComplete, error in
            if isComplete || error != nil { gone(); return }
            if data != nil { self?.watchClose(conn, gone) }
        }
    }

    private func respond(_ conn: NWConnection, status: String, json: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        var resp = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        resp.append(body)
        conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
    }
}
