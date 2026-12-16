import AVFoundation
import CoreML

/// Impronta vocale dell'utente, tutta in locale: mentre Jarvis parla si ferma solo se a parlargli sopra è
/// l'utente (TV, altre persone e la voce stessa di Jarvis dagli altoparlanti non lo interrompono più).
///
/// Modello: ECAPA-TDNN di SpeechBrain convertito in Core ML da scripts/speaker_model.py in
/// ~/.jarvis/voce/ecapa.mlmodelc (audio 16 kHz mono → 192 valori). Impronta: ~/.jarvis/voce/impronta.json.
/// Senza modello o senza impronta il controllo è spento e l'interruzione funziona come prima.
final class VoicePrint {
    static let dir = JarvisConfig.dir.appendingPathComponent("voce")
    static let modelURL = dir.appendingPathComponent("ecapa.mlmodelc")
    static let printURL = dir.appendingPathComponent("impronta.json")
    static let sampleRate = 16_000.0

    private let lock = NSLock()
    /// Ultimi secondi del microfono a 16 kHz (anello).
    private var ring = [Float](repeating: 0, count: 16_000 * 4)
    private var ringPos = 0
    private var ringFilled = 0
    private var converter: AVAudioConverter?
    private var converterFormat: AVAudioFormat?
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: VoicePrint.sampleRate, channels: 1, interleaved: false)!
    private var enrollment: [Float]?

    private var model: MLModel?
    private var reference: [Float]?
    private let queue = DispatchQueue(label: "jarvis.voiceprint", qos: .userInitiated)

    /// `background`: il modello (~0,2 s a freddo) si carica fuori dal thread principale per non ritardare l'avvio.
    init(background: Bool = true) {
        if background { queue.async { self.loadModel() } } else { loadModel() }
    }

    var hasModel: Bool { lock.lock(); defer { lock.unlock() }; return model != nil }
    /// Il controllo della voce vale solo con modello e impronta registrata.
    var isActive: Bool { lock.lock(); defer { lock.unlock() }; return model != nil && reference != nil }
    var isEnrolling: Bool { lock.lock(); defer { lock.unlock() }; return enrollment != nil }

    private func loadModel() {
        let ref = VoicePrint.loadReference()
        guard FileManager.default.fileExists(atPath: VoicePrint.modelURL.path) else { return }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly // con forme variabili il Neural Engine rifiuta il modello; su CPU ~6 ms a finestra
        do {
            let m = try MLModel(contentsOf: VoicePrint.modelURL, configuration: cfg)
            lock.lock(); model = m; reference = ref; lock.unlock()
            Log.write(ref == nil ? "impronta vocale: modello pronto, impronta non registrata (interruzione libera)"
                                 : "impronta vocale: attiva, mentre parlo mi fermo solo per la voce dell'utente")
        } catch { Log.write("impronta vocale: modello non caricato (\(error.localizedDescription))") }
    }

    // MARK: audio dal microfono (thread del tap)

    func append(_ buffer: AVAudioPCMBuffer) {
        guard hasModel else { return }
        if converterFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: outFormat)
            converterFormat = buffer.format
        }
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * VoicePrint.sampleRate / buffer.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var given = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard err == nil, let ch = out.floatChannelData?[0], out.frameLength > 0 else { return }
        let samples = UnsafeBufferPointer(start: ch, count: Int(out.frameLength))
        lock.lock()
        for s in samples {
            ring[ringPos] = s
            ringPos = (ringPos + 1) % ring.count
        }
        ringFilled = min(ring.count, ringFilled + samples.count)
        enrollment?.append(contentsOf: samples)
        lock.unlock()
    }

    private func recent(_ seconds: Double) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let n = min(ringFilled, Int(seconds * VoicePrint.sampleRate))
        var out = [Float](repeating: 0, count: n)
        let start = (ringPos - n + ring.count) % ring.count
        for i in 0..<n { out[i] = ring[(start + i) % ring.count] }
        return out
    }

    // MARK: confronto

    func embedding(_ samples: [Float]) -> [Float]? {
        lock.lock(); let model = self.model; lock.unlock()
        guard let model, samples.count >= Int(VoicePrint.sampleRate / 2),
              let arr = try? MLMultiArray(shape: [1, NSNumber(value: samples.count)], dataType: .float32) else { return nil }
        samples.withUnsafeBufferPointer { src in
            arr.dataPointer.bindMemory(to: Float.self, capacity: samples.count).update(from: src.baseAddress!, count: samples.count)
        }
        guard let input = try? MLDictionaryFeatureProvider(dictionary: ["audio": MLFeatureValue(multiArray: arr)]),
              let out = try? model.prediction(from: input),
              let e = out.featureValue(for: "embedding")?.multiArrayValue else { return nil }
        return VoicePrint.normalized((0..<e.count).map { e[$0].floatValue })
    }

    static func normalized(_ v: [Float]) -> [Float] {
        let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return n > 0 ? v.map { $0 / n } : v
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return -1 }
        return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// Somiglianza fra gli ultimi secondi di microfono e l'impronta: il massimo su finestre da 1,2 s negli
    /// ultimi `seconds` (3 s quando parte dal testo, che arriva in ritardo; meno per i controlli sull'audio,
    /// che girano spesso). Un "stop" dura mezzo secondo: le finestre si sovrappongono ogni 0,4 s.
    func score(seconds: Double = 3.0) -> Float? {
        lock.lock(); let ref = reference; lock.unlock()
        guard let ref else { return nil }
        let audio = recent(seconds)
        let win = Int(1.2 * VoicePrint.sampleRate), hop = Int(0.4 * VoicePrint.sampleRate)
        guard audio.count >= win else { return embedding(audio).map { VoicePrint.cosine($0, ref) } }
        var best: Float = -1
        var end = audio.count
        while end - win >= 0 {
            if let e = embedding(Array(audio[(end - win)..<end])) { best = max(best, VoicePrint.cosine(e, ref)) }
            end -= hop
        }
        return best
    }

    /// Verifica asincrona (circa 40 ms fuori dal thread principale); il risultato torna sul thread principale.
    func verify(threshold: Float, seconds: Double = 3.0, completion: @escaping (Bool, Float) -> Void) {
        queue.async {
            let s = self.score(seconds: seconds) ?? -1
            DispatchQueue.main.async { completion(s >= threshold, s) }
        }
    }

    // MARK: registrazione dell'impronta

    func startEnrollment() {
        lock.lock(); enrollment = []; lock.unlock()
    }

    func cancelEnrollment() {
        lock.lock(); enrollment = nil; lock.unlock()
    }

    struct EnrollResult { let ok: Bool; let voicedSeconds: Double; let consistency: Float }

    /// Chiude la registrazione: tiene solo i tratti con voce, calcola un'impronta per ogni blocco da 3 s e ne fa la media.
    func finishEnrollment(completion: @escaping (EnrollResult) -> Void) {
        lock.lock(); let audio = enrollment ?? []; enrollment = nil; lock.unlock()
        queue.async {
            let voiced = VoicePrint.voicedOnly(audio)
            let secs = Double(voiced.count) / VoicePrint.sampleRate
            let block = Int(3 * VoicePrint.sampleRate)
            var embs: [[Float]] = []
            var i = 0
            while i + block <= voiced.count {
                if let e = self.embedding(Array(voiced[i..<(i + block)])) { embs.append(e) }
                i += block
            }
            var result = EnrollResult(ok: false, voicedSeconds: secs, consistency: 0)
            if secs >= 8, embs.count >= 2 {
                var mean = [Float](repeating: 0, count: embs[0].count)
                for e in embs { for k in 0..<e.count { mean[k] += e[k] } }
                let ref = VoicePrint.normalized(mean)
                let consistency = embs.map { VoicePrint.cosine($0, ref) }.reduce(0, +) / Float(embs.count)
                // Blocchi poco coerenti fra loro = più voci o troppo rumore durante la registrazione.
                if consistency >= 0.6 {
                    VoicePrint.saveReference(ref, seconds: secs, consistency: consistency)
                    self.lock.lock(); self.reference = ref; self.lock.unlock()
                    result = EnrollResult(ok: true, voicedSeconds: secs, consistency: consistency)
                } else {
                    result = EnrollResult(ok: false, voicedSeconds: secs, consistency: consistency)
                }
            }
            Log.write(String(format: "impronta vocale: %.1f s di voce, %d blocchi, coerenza %.2f → %@",
                             secs, embs.count, result.consistency, result.ok ? "salvata" : "scartata"))
            DispatchQueue.main.async { completion(result) }
        }
    }

    func forget() {
        try? FileManager.default.removeItem(at: VoicePrint.printURL)
        lock.lock(); reference = nil; lock.unlock()
        Log.write("impronta vocale: cancellata, interruzione libera")
    }

    /// Tratti da 100 ms sopra il rumore di fondo (stimato come 20° percentile) di almeno 10 dB.
    static func voicedOnly(_ x: [Float]) -> [Float] {
        let frame = Int(sampleRate / 10)
        guard x.count >= frame * 10 else { return [] }
        let frames = stride(from: 0, to: x.count - frame + 1, by: frame).map { Array(x[$0..<($0 + frame)]) }
        let db = frames.map { f -> Float in
            let rms = sqrt(f.reduce(0) { $0 + $1 * $1 } / Float(f.count))
            return 20 * log10(max(rms, 1e-6))
        }
        let floor = db.sorted()[db.count / 5]
        return zip(frames, db).filter { $0.1 > floor + 10 && $0.1 > -55 }.flatMap { $0.0 }
    }

    // MARK: file

    private struct Stored: Codable { let embedding: [Float]; let voicedSeconds: Double; let consistency: Float; let created: Date }

    static func loadReference() -> [Float]? {
        guard let data = try? Data(contentsOf: printURL) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(Stored.self, from: data))?.embedding
    }

    private static func saveReference(_ e: [Float], seconds: Double, consistency: Float) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(Stored(embedding: e, voicedSeconds: seconds, consistency: consistency, created: Date())) else { return }
        try? data.write(to: printURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: printURL.path)
    }

    // MARK: comandi a voce (testo già normalizzato da TextRules.normalize)

    static func isEnrollCommand(_ n: String) -> Bool {
        guard n.split(separator: " ").count <= 9 else { return false }
        let verbs = ["registra", "impara", "memorizza", "salva", "aggiorna", "rifai"]
        let objects = ["la mia voce", "mia voce", "impronta vocale", "firma vocale", "impronta della mia voce"]
        return verbs.contains { n.contains($0) } && objects.contains { n.contains($0) }
    }

    static func isForgetCommand(_ n: String) -> Bool {
        guard n.split(separator: " ").count <= 9 else { return false }
        let verbs = ["dimentica", "cancella", "elimina", "togli"]
        let objects = ["la mia voce", "mia voce", "impronta vocale", "firma vocale"]
        return verbs.contains { n.contains($0) } && objects.contains { n.contains($0) }
    }
}
