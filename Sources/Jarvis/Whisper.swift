import Foundation

/// Trascrizione definitiva con Whisper large-v3-turbo (whisper.cpp, MIT), in locale sulla GPU del Mac.
/// Il riconoscimento di Apple dà il testo in diretta; quando la frase si chiude, Whisper riascolta il suo audio
/// e il suo testo va a Claude. Sulle prove del 16/12 sbaglia il 3,5% delle parole contro il 9% di
/// SpeechTranscriber e il 15% del vecchio riconoscimento, in circa 0,4 s a frase.
/// Il server (`whisper-server`, da Homebrew: `brew install whisper-cpp`) tiene il modello in memoria (~820 MB).
final class Whisper {
    static let candidates = ["/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"]
    static let pidURL = JarvisConfig.dir.appendingPathComponent("whisper.pid")

    private let binary: String
    private let model: String
    private let prompt: String
    private var process: Process?
    private var port = 0
    private var restarts = 0
    private var stopping = false
    private let lock = NSLock()
    private var _ready = false
    var ready: Bool { lock.lock(); defer { lock.unlock() }; return _ready }

    /// Nil se manca il programma o il modello: Jarvis usa solo il riconoscimento di Apple.
    init?(modelPath: String, vocabulary: [String]) {
        let path = (modelPath as NSString).expandingTildeInPath
        guard let bin = Self.candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            Log.write("Whisper non installato (brew install whisper-cpp): trascrizione solo con Apple")
            return nil
        }
        guard FileManager.default.fileExists(atPath: path) else {
            Log.write("modello Whisper assente in \(path): trascrizione solo con Apple")
            return nil
        }
        binary = bin
        model = path
        // Il prompt iniziale orienta il modello sui nomi propri e sulle parole inglesi del lavoro.
        var p = "Conversazione con Jarvis, in italiano."
        for w in vocabulary where p.count + w.count < 700 { p += " " + w + "," }
        prompt = String(p.dropLast())
    }

    func start() {
        Self.killStale()
        port = Self.freePort()
        guard port > 0 else { Log.write("Whisper: nessuna porta libera"); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["-m", model, "-l", "it", "--host", "127.0.0.1", "--port", "\(port)", "-nt", "-sns",
                       "-t", "\(max(4, ProcessInfo.processInfo.activeProcessorCount / 2))", "--prompt", prompt]
        let logURL = JarvisConfig.logDir.appendingPathComponent("whisper.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let out = try? FileHandle(forWritingTo: logURL)
        p.standardOutput = out
        p.standardError = out
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.terminated(code: proc.terminationStatus) }
        }
        do { try p.run() } catch { Log.write("Whisper non avviato: \(error.localizedDescription)"); return }
        process = p
        try? "\(p.processIdentifier)".write(to: Self.pidURL, atomically: true, encoding: .utf8)
        let started = Date()
        waitReady(started: started)
    }

    func stop() {
        stopping = true
        process?.terminate()
        try? FileManager.default.removeItem(at: Self.pidURL)
    }

    private func terminated(code: Int32) {
        lock.lock(); _ready = false; lock.unlock()
        process = nil
        guard !stopping else { return }
        restarts += 1
        Log.write("Whisper terminato (codice \(code))" + (restarts <= 3 ? ": lo riavvio" : ": resto con Apple"))
        if restarts <= 3 { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.start() } }
    }

    private func waitReady(started: Date) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
        req.timeoutInterval = 1
        URLSession.shared.dataTask(with: req) { [weak self] _, resp, _ in
            guard let self else { return }
            if (resp as? HTTPURLResponse) != nil {
                self.lock.lock(); self._ready = true; self.lock.unlock()
                Log.write(String(format: "Whisper pronto in %.1f s (large-v3-turbo, GPU)", Date().timeIntervalSince(started)))
                return
            }
            guard Date().timeIntervalSince(started) < 60, self.process != nil else {
                Log.write("Whisper non risponde: trascrizione solo con Apple"); return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { self.waitReady(started: started) }
        }.resume()
    }

    /// Trascrive audio mono a 16 kHz. `done` arriva sul thread principale (nil = errore o tempo scaduto).
    func transcribe(_ samples: [Float], timeout: Double = 2.5, done: @escaping (String?) -> Void) {
        guard ready else { done(nil); return }
        let boundary = "jarvis-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("response_format", "json")
        field("temperature", "0")
        field("language", "it")
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"frase.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(Self.wav(samples))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/inference")!)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        URLSession.shared.dataTask(with: req) { data, _, error in
            var text: String?
            if error == nil, let data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                text = (obj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            DispatchQueue.main.async { done(text) }
        }.resume()
    }

    /// WAV PCM 16 bit, mono, 16 kHz.
    static func wav(_ samples: [Float]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append("RIFF".data(using: .ascii)!); u32(36 + bytes); d.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(bytes)
        var pcm = [Int16](repeating: 0, count: samples.count)
        for i in samples.indices { pcm[i] = Int16(max(-1, min(1, samples[i])) * 32767) }
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    /// Un server rimasto acceso da un'esecuzione precedente di Jarvis (chiusura brusca) va fermato.
    private static func killStale() {
        guard let s = try? String(contentsOf: pidURL, encoding: .utf8), let pid = pid_t(s.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else { return }
        var name = [CChar](repeating: 0, count: 1024)
        if proc_name(pid, &name, UInt32(name.count)) > 0, String(cString: name).hasPrefix("whisper-server") { kill(pid, SIGTERM) }
        try? FileManager.default.removeItem(at: pidURL)
    }

    private static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return 0 }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0
            }
        }
        return ok ? Int(UInt16(bigEndian: addr.sin_port)) : 0
    }
}
