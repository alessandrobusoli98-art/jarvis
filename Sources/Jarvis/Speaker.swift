import AVFoundation
import CryptoKit

/// Coda di frasi da pronunciare. ElevenLabs o fish.audio (voci neurali, scaricate frase per frase in anticipo)
/// con ripiego sulla voce di sistema se la chiave manca o una richiesta fallisce.
/// L'mp3 si riproduce mentre arriva (MP3StreamDecoder + AVAudioEngine): la voce parte al primo pezzo
/// scaricato invece di aspettare il file intero. Le frasi brevi e ricorrenti restano in cache.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    var onStart: (() -> Void)?
    var onIdle: (() -> Void)?
    var onLevel: ((Float) -> Void)?

    private final class Item {
        let text: String
        /// mp3 completo: dalla cache, oppure a download finito (ripiego se il flusso non si decodifica).
        var audio: Data?
        /// Audio già decodificato mentre arriva.
        var pcm: [AVAudioPCMBuffer] = []
        var bufferedSeconds: Double = 0
        var downloaded = false
        var fromCache = false
        var ready = false
        var scheduled = 0
        var played = 0
        var task: Task<Void, Never>?
        var onDone: (() -> Void)?
        let createdAt = Date()
        init(_ text: String) { self.text = text }
    }

    private let config: JarvisConfig
    private let elevenKey: String?
    private let fishKey: String?
    private let synth = AVSpeechSynthesizer()
    private let systemVoice: AVSpeechSynthesisVoice?
    private var queue: [Item] = []
    private var current: Item?
    private var player: AVAudioPlayer?
    private var meter: Timer?
    private var generation = 0

    // Download in coda: fish.audio rifiuta (429) oltre poche richieste simultanee.
    private struct DownloadJob { let item: Item; let decode: Bool; let gen: Int; let prefetch: Bool; let attempt: Int }
    private var pendingDownloads: [DownloadJob] = []
    private var activeDownloads = 0
    private static let maxDownloads = 3

    // Riproduzione in flusso
    private let engine: AVAudioEngine
    /// Il motore è quello del microfono (cancellazione dell'eco): anche i file interi passano da lì.
    private let sharedEngine: Bool
    private let node = AVAudioPlayerNode()
    private var engineReady = false
    private var nodeFormat: AVAudioFormat?
    private var streaming = false
    private var engineLevel: Float = 0
    /// Audio sufficiente per partire senza vuoti: la rete scarica più in fretta del parlato.
    private let streamStartSeconds = 0.3

    // Cache delle frasi brevi (conferme, risvegli, congedi)
    private var memoryCache: [String: Data] = [:]
    private static let cacheMaxChars = 60
    private static let cacheDir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("com.raiseyouraudience.jarvis/tts", isDirectory: true)
    }()

    /// Frase in riproduzione; le frasi con un seguito (conferme, congedi) vanno dette fino in fondo.
    var currentText: String { current?.text ?? "" }
    var isInterruptible: Bool { current?.onDone == nil && !queue.contains { $0.onDone != nil } }
    var isBusy: Bool { current != nil || !queue.isEmpty }
    /// Mentre l'utente sta dettando le frasi restano in coda (già scaricate) e partono quando ha finito.
    var held = false { didSet { if !held && oldValue { pump() } } }
    /// Volume d'uscita (0 nelle prove automatiche, per non farsi sentire dal microfono).
    var outputVolume: Float = 1
    var usesFish: Bool { config.ttsProvider == "fish" && fishKey != nil && !config.fishVoiceId.isEmpty }
    /// ElevenLabs anche come ripiego quando è scelta fish.audio ma la sua chiave manca.
    var usesElevenLabs: Bool {
        (config.ttsProvider == "elevenlabs" || (config.ttsProvider == "fish" && !usesFish))
            && elevenKey != nil && !config.elevenLabsVoiceId.isEmpty
    }

    /// `engine`: motore audio del microfono, così la cancellazione dell'eco conosce la voce di Jarvis e la toglie.
    init(config: JarvisConfig, engine: AVAudioEngine? = nil) {
        self.config = config
        self.engine = engine ?? AVAudioEngine()
        self.sharedEngine = engine != nil
        self.elevenKey = JarvisConfig.elevenLabsKey()
        self.fishKey = JarvisConfig.fishKey()
        self.systemVoice = Speaker.pickSystemVoice(config.systemVoice)
        super.init()
        synth.delegate = self
        let desc = usesFish ? "fish.audio \(config.fishModel) \(config.fishVoiceId)"
            : usesElevenLabs ? "ElevenLabs \(config.elevenLabsVoiceId)"
            : "sistema \(systemVoice?.name ?? "?")"
        if config.ttsProvider == "fish" && fishKey == nil { Log.write("fish.audio: chiave mancante in ~/.jarvis/fish_key") }
        Log.write("voce: \(desc)\(config.streamTTS ? " (in flusso)" : "")")
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.engineConfigurationChanged()
        }
    }

    func speak(_ raw: String, onDone: (() -> Void)? = nil) {
        let text = Speaker.clean(raw)
        guard !text.isEmpty else { onDone?(); return }
        let item = Item(text)
        item.onDone = onDone
        queue.append(item)
        if let cached = cachedAudio(text) {
            item.audio = cached
            item.downloaded = true
            item.fromCache = true
            item.ready = true
        } else if usesFish || usesElevenLabs {
            download(item, decode: config.streamTTS)
        } else {
            item.ready = true
        }
        pump()
    }

    /// Scarica in anticipo le frasi fisse (risveglio, conferme) così partono senza attesa.
    func prefetch(_ texts: [String]) {
        guard usesFish || usesElevenLabs else { return }
        for raw in texts {
            let text = Speaker.clean(raw)
            guard !text.isEmpty, text.count <= Speaker.cacheMaxChars, cachedAudio(text) == nil else { continue }
            download(Item(text), decode: false, prefetch: true)
        }
    }

    func stop() {
        generation += 1
        for item in queue { item.task?.cancel() }
        current?.task?.cancel()
        queue.removeAll()
        current = nil
        synth.stopSpeaking(at: .immediate)
        player?.stop()
        player = nil
        if streaming { streaming = false; node.stop() }
        stopMeter()
        onIdle?()
    }

    private func pump() {
        guard current == nil else { return }
        guard let next = queue.first else { stopMeter(); onIdle?(); return }
        guard next.ready, !held else { return }
        queue.removeFirst()
        current = next
        Log.write(String(format: "voce: parte dopo %.2f s%@ «%@»", Date().timeIntervalSince(next.createdAt),
                         next.fromCache ? " (cache)" : next.pcm.isEmpty ? "" : " (flusso)",
                         String(next.text.prefix(40))))
        onStart?()
        // Frase già intera (cache o download finito): con il motore condiviso la decodifico e la suono da lì,
        // altrimenti AVAudioPlayer la farebbe uscire fuori dalla cancellazione dell'eco.
        if next.pcm.isEmpty, sharedEngine, let data = next.audio {
            let dec = MP3StreamDecoder()
            let bufs = dec.feed(data) + dec.finish()
            if !dec.failed { next.pcm = bufs }
        }
        if !next.pcm.isEmpty, startStream(next) {
            startMeter()
        } else if let data = next.audio, let p = try? AVAudioPlayer(data: data) {
            player = p
            p.delegate = self
            p.isMeteringEnabled = true
            p.volume = outputVolume
            p.play()
            startMeter()
        } else {
            let u = AVSpeechUtterance(string: next.text)
            u.voice = systemVoice
            u.rate = config.systemSpeechRate
            u.pitchMultiplier = 0.92
            u.volume = outputVolume
            synth.speak(u)
            startMeter()
        }
    }

    private func finishCurrent() {
        let item = current
        current = nil
        player = nil
        streaming = false
        item?.onDone?()
        pump()
    }

    // MARK: riproduzione in flusso

    private func startStream(_ item: Item) -> Bool {
        guard let fmt = item.pcm.first?.format else { return false }
        do {
            if !engineReady {
                engine.attach(node)
                let mixer = engine.mainMixerNode
                mixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buf, _ in
                    guard let ch = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
                    var sum: Float = 0
                    for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
                    let rms = sqrt(sum / Float(buf.frameLength))
                    let level = max(0, min(1, (20 * log10(max(rms, 1e-6)) + 45) / 45))
                    DispatchQueue.main.async { self?.engineLevel = level }
                }
                engineReady = true
            }
            if nodeFormat.map({ $0.sampleRate != fmt.sampleRate || $0.channelCount != fmt.channelCount }) ?? true {
                node.stop()
                engine.disconnectNodeOutput(node)
                engine.connect(node, to: engine.mainMixerNode, format: fmt)
                nodeFormat = fmt
            }
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }
        } catch {
            Log.write("voce in flusso non disponibile (\(error.localizedDescription)): uso il file intero")
            return false
        }
        node.volume = outputVolume
        streaming = true
        item.scheduled = 0
        item.played = 0
        for b in item.pcm { schedule(b, for: item) }
        node.play()
        return true
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, for item: Item) {
        item.scheduled += 1
        let gen = generation
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, gen == self.generation, item === self.current, self.streaming else { return }
                item.played += 1
                self.finishStreamIfDone(item)
            }
        }
    }

    private func finishStreamIfDone(_ item: Item) {
        guard item === current, streaming, item.downloaded, item.played >= item.scheduled else { return }
        finishCurrent()
    }

    /// Cuffie collegate, uscita cambiata: il motore si ferma. La frase in corso si chiude, la prossima lo riavvia.
    private func engineConfigurationChanged() {
        Log.write("uscita audio cambiata: riavvio la voce in flusso")
        nodeFormat = nil
        guard streaming, current != nil else { return }
        streaming = false
        node.stop()
        finishCurrent()
    }

    // MARK: rete

    /// Le frasi da dire passano davanti a quelle scaricate in anticipo; un nuovo tentativo dopo un 429 va in testa.
    private func download(_ item: Item, decode: Bool, prefetch: Bool = false, attempt: Int = 0, gen: Int? = nil) {
        let job = DownloadJob(item: item, decode: decode, gen: gen ?? generation, prefetch: prefetch, attempt: attempt)
        if prefetch { pendingDownloads.append(job) }
        else if attempt > 0 { pendingDownloads.insert(job, at: 0) }
        else { pendingDownloads.insert(job, at: pendingDownloads.firstIndex { $0.prefetch } ?? pendingDownloads.count) }
        startDownloads()
    }

    private func startDownloads() {
        while activeDownloads < Speaker.maxDownloads, !pendingDownloads.isEmpty {
            let job = pendingDownloads.removeFirst()
            // Frase scartata da stop() mentre aspettava il suo turno.
            if !job.prefetch && job.gen != generation { continue }
            activeDownloads += 1
            launch(job)
        }
    }

    private func downloadSlotFreed() {
        activeDownloads = max(0, activeDownloads - 1)
        startDownloads()
    }

    private func launch(_ job: DownloadJob) {
        let item = job.item, decode = job.decode, gen = job.gen
        let req: URLRequest?
        let label: String
        if usesFish { req = fishRequest(item.text); label = "fish.audio" }
        else { req = elevenRequest(item.text); label = "ElevenLabs" }
        guard let req else { item.ready = true; downloadSlotFreed(); pump(); return }
        item.task = Task.detached { [weak self] in
            defer { DispatchQueue.main.async { self?.downloadSlotFreed() } }
            let decoder = decode ? MP3StreamDecoder() : nil
            var all = Data()
            var chunk = Data()
            chunk.reserveCapacity(4096)
            var status = 0
            var failure = ""
            func deliver(_ bufs: [AVAudioPCMBuffer]) {
                guard !bufs.isEmpty else { return }
                DispatchQueue.main.async { self?.received(bufs, item: item, gen: gen) }
            }
            do {
                let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                for try await b in bytes {
                    chunk.append(b)
                    if chunk.count >= 2048 {
                        all.append(chunk)
                        if status == 200, let decoder { deliver(decoder.feed(chunk)) }
                        chunk.removeAll(keepingCapacity: true)
                    }
                }
                all.append(chunk)
                if status == 200, let decoder { deliver(decoder.feed(chunk) + decoder.finish()) }
            } catch {
                if Task.isCancelled { return }
                failure = error.localizedDescription
            }
            if Task.isCancelled { return }
            if status == 429 && job.attempt < 3 {
                let delay = 0.4 * Double(job.attempt + 1)
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard let self, job.prefetch || job.gen == self.generation else { return }
                    self.download(item, decode: decode, prefetch: job.prefetch, attempt: job.attempt + 1, gen: job.gen)
                }
                return
            }
            let ok = status == 200 && !all.isEmpty
            let message = ok ? "" : (String(data: all.prefix(300), encoding: .utf8) ?? failure)
            let decodeFailed = decoder?.failed ?? false
            DispatchQueue.main.async {
                self?.downloadFinished(item, data: ok ? all : nil, gen: gen, label: label,
                                       status: status, message: message.isEmpty ? failure : message, decodeFailed: decodeFailed)
            }
        }
    }

    private func received(_ bufs: [AVAudioPCMBuffer], item: Item, gen: Int) {
        guard gen == generation else { return }
        for b in bufs {
            item.pcm.append(b)
            item.bufferedSeconds += Double(b.frameLength) / b.format.sampleRate
            if item === current && streaming { schedule(b, for: item) }
        }
        if !item.ready && item.bufferedSeconds >= streamStartSeconds {
            item.ready = true
            pump()
        }
    }

    private func downloadFinished(_ item: Item, data: Data?, gen: Int, label: String, status: Int, message: String, decodeFailed: Bool) {
        item.task = nil
        if let data { storeCache(item.text, data) }
        guard gen == generation else { return }
        item.downloaded = true
        if let data {
            item.audio = data
            if decodeFailed { Log.write("\(label): mp3 non decodificabile in flusso, uso il file intero") }
        } else {
            Log.write("\(label) \(status): \(message.prefix(300)) — uso la voce di sistema")
        }
        if !item.ready {
            item.ready = true
            pump()
        } else {
            finishStreamIfDone(item)
        }
    }

    private func elevenRequest(_ text: String) -> URLRequest? {
        guard let key = elevenKey,
              var comps = URLComponents(string: "https://api.elevenlabs.io/v1/text-to-speech/\(config.elevenLabsVoiceId)") else { return nil }
        comps.queryItems = [URLQueryItem(name: "output_format", value: "mp3_44100_128")]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        let body: [String: Any] = [
            "text": text,
            "model_id": config.elevenLabsModel,
            "language_code": "it",
            "voice_settings": [
                "stability": config.elevenLabsStability,
                "similarity_boost": config.elevenLabsSimilarity,
                "style": config.elevenLabsStyle,
                "speed": config.elevenLabsSpeed,
                "use_speaker_boost": true,
            ],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    /// fish.audio: POST /v1/tts con il modello vocale come reference_id, risposta = mp3 grezzo (inviato a pezzi).
    private func fishRequest(_ text: String) -> URLRequest? {
        guard let key = fishKey, let url = URL(string: "https://api.fish.audio/v1/tts") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(config.fishModel, forHTTPHeaderField: "model")
        let body: [String: Any] = [
            "text": text,
            "reference_id": config.fishVoiceId,
            "format": "mp3",
            "mp3_bitrate": 128,
            "latency": config.fishLatency,
            "normalize": true,
            "language": "it",
            "temperature": config.fishTemperature,
            "top_p": config.fishTopP,
            "prosody": ["speed": config.fishSpeed, "volume": 0],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    // MARK: cache delle frasi brevi

    /// La chiave cambia con voce e parametri: cambiando impostazioni non si sente mai la voce vecchia.
    private func cacheKey(_ text: String) -> String {
        let voice = usesFish
            ? "fish|\(config.fishVoiceId)|\(config.fishModel)|\(config.fishSpeed)|\(config.fishTemperature)|\(config.fishTopP)|\(config.fishLatency)"
            : "eleven|\(config.elevenLabsVoiceId)|\(config.elevenLabsModel)|\(config.elevenLabsStability)|\(config.elevenLabsSimilarity)|\(config.elevenLabsStyle)|\(config.elevenLabsSpeed)"
        let digest = SHA256.hash(data: Data("\(voice)|\(text)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func cachedAudio(_ text: String) -> Data? {
        guard text.count <= Speaker.cacheMaxChars, usesFish || usesElevenLabs else { return nil }
        let key = cacheKey(text)
        if let d = memoryCache[key] { return d }
        guard let d = try? Data(contentsOf: Speaker.cacheDir.appendingPathComponent(key + ".mp3")), !d.isEmpty else { return nil }
        memoryCache[key] = d
        return d
    }

    private func storeCache(_ text: String, _ data: Data) {
        guard text.count <= Speaker.cacheMaxChars, usesFish || usesElevenLabs else { return }
        let key = cacheKey(text)
        memoryCache[key] = data
        try? FileManager.default.createDirectory(at: Speaker.cacheDir, withIntermediateDirectories: true)
        try? data.write(to: Speaker.cacheDir.appendingPathComponent(key + ".mp3"), options: .atomic)
    }

    // MARK: livello audio per l'animazione del HUD

    private func startMeter() {
        meter?.invalidate()
        meter = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.streaming {
                self.onLevel?(self.engineLevel)
            } else if let p = self.player {
                p.updateMeters()
                let db = p.averagePower(forChannel: 0)
                self.onLevel?(max(0, min(1, (db + 45) / 45)))
            } else if self.synth.isSpeaking {
                self.onLevel?(Float.random(in: 0.35...0.8))
            }
        }
    }

    private func stopMeter() {
        meter?.invalidate()
        meter = nil
        onLevel?(0)
    }

    // MARK: delegati

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.finishCurrent() }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { if player === self.player { self.finishCurrent() } }
    }

    // MARK: utilità

    /// Toglie markdown e URL: tutto ciò che resta deve poter essere letto ad alta voce.
    static func clean(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "https?://\\S+", with: "il link", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "[*_#`>|~]", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?m)^\\s*[-•]\\s+", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func pickSystemVoice(_ id: String) -> AVSpeechSynthesisVoice? {
        if !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        let italian = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "it-IT" }
        func q(_ v: AVSpeechSynthesisVoice) -> Int { v.quality.rawValue }
        if let luca = italian.filter({ $0.name.hasPrefix("Luca") }).max(by: { q($0) < q($1) }) { return luca }
        let natural = italian.filter { $0.gender == .male && !$0.identifier.contains("eloquence") }
        if let v = natural.max(by: { q($0) < q($1) }) { return v }
        return italian.first { $0.identifier.hasSuffix("Reed") } ?? AVSpeechSynthesisVoice(language: "it-IT")
    }
}
