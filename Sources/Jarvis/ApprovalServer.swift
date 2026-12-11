import Foundation
import Network

/// Piccolo server HTTP su 127.0.0.1: l'hook PreToolUse di Claude Code gli chiede il permesso,
/// Jarvis lo domanda a voce e risponde con la decisione.
final class ApprovalServer {
    let token = UUID().uuidString
    var onReady: ((UInt16) -> Void)?
    /// `agentId` vuoto = la sessione principale di Jarvis; altrimenti l'agente che chiede il permesso.
    var onRequest: ((_ action: String, _ tool: String, _ agentId: String, _ done: @escaping (Bool, String) -> Void) -> Void)?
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
                self.handle(conn, headers: headers, body: body)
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
        guard let onRequest else { respond(conn, status: "200 OK", json: ["allow": false, "reason": "Jarvis non pronto"]); return }
        onRequest(action, tool, agentId) { [weak self] allow, reason in
            self?.respond(conn, status: "200 OK", json: ["allow": allow, "reason": reason])
        }
    }

    private func respond(_ conn: NWConnection, status: String, json: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        var resp = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        resp.append(body)
        conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
    }
}
