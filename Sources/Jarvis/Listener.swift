import AVFoundation
import CoreMedia
import Speech

/// Audio del microfono a 16 kHz mono degli ultimi `seconds` secondi, con indice assoluto dei campioni.
/// Non è protetto da solo: lo usa il Listener sotto il suo lock.
final class AudioRing {
    static let rate = 16_000
    private var buf: [Float]
    private(set) var total = 0

    init(seconds: Int) { buf = [Float](repeating: 0, count: seconds * Self.rate) }

    var oldest: Int { max(0, total - buf.count) }

    func append(_ p: UnsafePointer<Float>, _ n: Int) {
        for i in 0..<n { buf[(total + i) % buf.count] = p[i] }
        total += n
    }

    func read(from: Int, to: Int) -> [Float] {
        let a = max(from, oldest), b = min(to, total)
        guard b > a else { return [] }
        return (a..<b).map { buf[$0 % buf.count] }
    }
}

/// Riferimento debole da passare ai Task della sessione Apple.
private struct WeakListener: @unchecked Sendable {
    weak var value: Listener?
    init(_ v: Listener) { value = v }
}

/// Ascolto continuo. Due motori:
/// - "apple" (macOS 26+): SpeechTranscriber, il modello di trascrizione nuovo di Apple, sul dispositivo, in una
///   sessione continua che non riparte tra una frase e l'altra. Le parole hanno il loro istante nell'audio: una
///   frase si chiude spostando il punto da cui contano le parole, quindi niente va perso tra due frasi.
/// - "classico": SFSpeechRecognizer, il riconoscimento di prima, se il modello nuovo non c'è.
/// Quando la frase si chiude (dopo `silenceSeconds` senza parole nuove), Whisper riascolta il suo audio e il suo
/// testo, se coerente, prende il posto di quello di Apple.
final class Listener {
    var onPartial: ((String) -> Void)?
    var onUtterance: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?
    /// Audio grezzo del microfono, sul thread del tap (per l'impronta vocale). Va impostato prima di `startEngine`.
    var onAudio: ((AVAudioPCMBuffer) -> Void)?
    /// Jarvis aspetta un sì o un no: la risposta breve si chiude dopo una pausa corta.
    var expectingAnswer: (() -> Bool)?
    /// Jarvis è a riposo e il nome da solo lo sveglia: il richiamo si chiude dopo una pausa corta.
    var awaitingWake: (() -> Bool)?
    /// Breve pausa a frase non ancora chiusa: il testo può partire in anticipo verso Claude.
    var onPause: ((String) -> Void)?
    /// Secondi di pausa che fanno scattare `onPause` (0 = mai).
    var pauseSeconds: Double = 0
    /// Trascrizione definitiva (nil = solo Apple).
    var whisper: Whisper?

    /// Motore audio condiviso con Speaker: con la cancellazione dell'eco la voce di Jarvis che esce da qui
    /// viene tolta dal microfono, così il riconoscimento e l'impronta sentono l'utente anche mentre Jarvis parla.
    let engine = AVAudioEngine()
    /// Cancellazione dell'eco (voice processing di macOS) da attivare in `startEngine`.
    var echoCancellation = false
    /// Quanto macOS abbassa le altre app mentre la cancellazione dell'eco è attiva.
    var ducking: AVAudioVoiceProcessingOtherAudioDuckingConfiguration.Level = .min
    /// La cancellazione dell'eco è davvero attiva.
    private(set) var echoCancelling = false
    private var monoFormat: AVAudioFormat?
    private var configObserver: NSObjectProtocol?
    private var lastEngineRestart = Date.distantPast
    private let lock = NSLock()

    enum Motore: String { case attesa, apple, classico }
    private(set) var motore = Motore.attesa
    /// Cancello: chiuso, il riconoscimento è fermo anche se l'app vuole ascoltare (modalità musica).
    private(set) var gateOpen = true

    // Audio a 16 kHz (tap → anello → sessione Apple)
    private let ring = AudioRing(seconds: 90)
    private let ringFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var to16k: AVAudioConverter?
    private var to16kFrom: AVAudioFormat?
    private var analyzerFormat: AVAudioFormat?
    private var toAnalyzer: AVAudioConverter?
    private var feed: ((AVAudioPCMBuffer) -> Void)?  // sotto lock: dove va l'audio della sessione Apple

    // Sessione Apple (oggetto di tipo Sessione, solo macOS 26)
    private var sessione: AnyObject?
    private var sessionGen = 0
    private var sessionStartRing = 0
    private var sessionStarted = Date()
    private var finals: [Parola] = []
    private var volatile: [Parola] = []
    /// Istante (secondi nella sessione) da cui le parole contano per la frase corrente.
    private var consumedUntil: Double = 0
    private var utteranceFloor: Double = 0
    private var currentWords: [Parola] = []
    private var lastTokens: [String] = []
    /// Eco delle ultime parole di Jarvis da togliere all'inizio della frase (fine della sua voce).
    private var echoCut: Double?
    private var echoTail: [String] = []

    // Motore classico
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "it-IT"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Istante del primo segmento della trascrizione corrente: se salta in avanti il riconoscimento è ripartito.
    private var firstSegmentAt: Double = 0
    /// Pezzi già chiusi dal riconoscimento durante le pause: la frase continua finché non c'è vero silenzio.
    private var committed = ""
    private var startedAt = Date()
    private var legacyFloorRing = 0
    private var legacyStartRing: Int?

    // Comuni
    private var silenceTimer: Timer?
    private var pauseTimer: Timer?
    private var lastWordAt = Date()
    private var voicedBuffers = 0
    /// Rumore di fondo stimato: la voce è ciò che lo supera di un margine, qualunque sia il microfono o la stanza.
    private var noiseFloor: Float = 0.25
    private var lastText = ""
    private let silenceSeconds: Double
    private(set) var isListening = false
    /// Pausa di silenzio usata per chiudere l'ultima frase consegnata (per il registro dei tempi).
    private(set) var lastWait: Double = 0
    /// Ultima parola nuova della frase consegnata: da qui si misura l'attesa percepita dall'utente.
    private(set) var lastUtteranceWordAt = Date()
    private var currentWait: Double = 0
    /// Testo definitivo già calcolato all'anticipo, per le stesse parole.
    private var specCache: (tokens: [String], text: String)?
    /// Le frasi escono nell'ordine in cui sono state dette, anche se Whisper risponde in ordine diverso.
    private var deliverySeq = 0
    private var deliveryNext = 0
    private var deliveryReady: [Int: String] = [:]

    static let debug = ProcessInfo.processInfo.environment["JARVIS_DEBUG_ASR"] != nil

    struct Parola { var text: String; let start: Double; let end: Double }

    init(silenceSeconds: Double) { self.silenceSeconds = silenceSeconds }

    /// Parole che il riconoscimento deve aspettarsi (nomi propri, app, termini del web, progetti e clienti).
    /// Apple consiglia al massimo 100 voci: oltre, le ultime possono essere ignorate. Le voci personali
    /// (clienti, progetti, persone, cartelle) stanno fuori dal repository, in ~/.jarvis/vocabolario.txt
    /// (una per riga, # per i commenti), e vengono dopo quelle generali. Gli errori che il vocabolario
    /// non basta a evitare li corregge TextRules.fixTranscript.
    static let vocabulary: [String] = Array((generalVocabulary + personalVocabulary()).prefix(100))

    static func personalVocabulary() -> [String] {
        let url = JarvisConfig.dir.appendingPathComponent("vocabolario.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    static let generalVocabulary = [
        // Comandi e nome
        "Jarvis", "sveglia Jarvis", "J", "sveglia J", "Signore", "dormi", "stand-by", "vai in stand-by", "procedi", "annulla",
        "disattivati", "mandala direttamente", "senza chiedere conferma",
        // Mac, app e web
        "Safari", "Chrome", "Gmail", "Google", "Drive", "ClickUp", "Finder", "Spotify", "WhatsApp", "Telegram", "YouTube",
        "Instagram", "Calendario", "Note", "Promemoria", "Scrivania", "screenshot", "link", "download", "cookie", "banner",
        "accetta i cookie", "Keynote", "Xcode", "Terminale",
        // Lavoro con il codice (parole inglesi che il modello italiano storpia)
        "Claude", "Claude Code", "VS Code", "prompt", "commit", "push", "deploy", "branch", "GitHub", "Vercel", "Supabase",
        "Stripe", "Next.js", "agente", "task", "coach", "pull request",
        // Servizi
        "fish.audio", "ElevenLabs", "Higgsfield", "Wispr Flow", "IONOS", "Twilio", "GetResponse",
    ]

    // MARK: motore audio

    /// L'ultimo avvio del microfono è riuscito. `engine.isRunning` non basta: la voce di Jarvis può riavviare il motore
    /// da sola, e allora gira con il microfono aperto ma senza nessuno che ne legga l'audio.
    private(set) var microfonoAttivo = false
    private var riprovaTimer: Timer?
    private var avviiFalliti = 0
    private var ultimoAudio = Date()  // sotto lock: ultimo buffer arrivato dal microfono
    /// Per le prove senza microfono: prende il posto dell'avvio vero.
    var avvioDiProva: (() throws -> Void)?

    /// Secondi dall'ultimo buffer del microfono (per la sentinella).
    var secondiSenzaAudio: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(ultimoAudio)
    }

    func startEngine() throws {
        riprovaTimer?.invalidate()
        riprovaTimer = nil
        microfonoAttivo = false
        if let avvioDiProva { try avvioDiProva() } else { try avviaMotore() }
        lock.lock(); ultimoAudio = Date(); lock.unlock()
        microfonoAttivo = true
        avviiFalliti = 0
    }

    /// Avvia il microfono; se macOS rifiuta riprova da solo dopo 0,3 s, poi 1, 2 e ogni 5 s. Durante un cambio di
    /// dispositivo il formato annunciato può essere quello vecchio per qualche decimo di secondo (22/12, 11:46).
    func riavviaMicrofono() {
        guard !microfonoSpento else { return }
        lastEngineRestart = Date() // il riavvio genera un avviso di configurazione: è questo
        do {
            let falliti = avviiFalliti
            try startEngine()
            if falliti > 0 { Log.write("microfono ripartito dopo \(falliti) tentativi falliti") }
        } catch {
            avviiFalliti += 1
            let attesa: TimeInterval = avviiFalliti > 3 ? 5 : [0.3, 1, 2][avviiFalliti - 1]
            Log.write("microfono non avviato (tentativo \(avviiFalliti)): \(error.localizedDescription); riprovo tra \(attesa) s")
            riprovaTimer = Timer.scheduledTimer(withTimeInterval: attesa, repeats: false) { [weak self] _ in self?.riavviaMicrofono() }
        }
    }

    /// Collega la lettura dell'audio a un nodo. Con il formato sbagliato la chiamata classica lancia un'eccezione
    /// Objective-C che Swift non può intercettare: attraversa il codice in corso e, dentro un timer, lo spegne per sempre.
    /// Da macOS 27 c'è la versione che restituisce un errore; prima si controlla il formato a mano.
    static func collegaTap(_ node: AVAudioNode, format: AVAudioFormat, hardware: AVAudioFormat?,
                           _ block: @escaping AVAudioNodeTapBlock) throws {
        guard format.sampleRate > 0, format.channelCount > 0 else { throw ErroreMicrofono.formato("nessun formato audio") }
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            try node.__installTap(onBus: 0, bufferSize: 1024, format: format, error: (), block: block)
            return
        }
        #endif
        if let hardware, hardware.sampleRate != format.sampleRate {
            throw ErroreMicrofono.formato("formato \(Int(format.sampleRate)) Hz, dispositivo a \(Int(hardware.sampleRate)) Hz")
        }
        node.installTap(onBus: 0, bufferSize: 1024, format: format, block: block)
    }

    enum ErroreMicrofono: LocalizedError {
        case formato(String)
        var errorDescription: String? { if case .formato(let s) = self { return s }; return nil }
    }

    private func avviaMotore() throws {
        if engine.isRunning { engine.stop() } // la voce di Jarvis può averlo già avviato: il voice processing va acceso a motore fermo
        let input = engine.inputNode
        echoCancelling = false
        if echoCancellation {
            do {
                if !input.isVoiceProcessingEnabled { try input.setVoiceProcessingEnabled(true) }
                if #available(macOS 14.0, *) {
                    input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: ducking)
                }
                echoCancelling = input.isVoiceProcessingEnabled
            } catch {
                Log.write("cancellazione dell'eco non disponibile (\(error.localizedDescription)): ascolto senza")
            }
        } else if input.isVoiceProcessingEnabled {
            try? input.setVoiceProcessingEnabled(false)
        }
        let format = input.outputFormat(forBus: 0)
        // Col voice processing macOS dà più canali: il primo è quello ripulito dall'eco, gli altri non servono.
        monoFormat = format.channelCount > 1
            ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false)
            : nil
        input.removeTap(onBus: 0)
        try Self.collegaTap(input, format: format, hardware: input.inputFormat(forBus: 0)) { [weak self] raw, _ in
            self?.tap(raw)
        }
        _ = engine.mainMixerNode // con il voice processing ingresso e uscita sono la stessa unità: l'uscita va collegata
        engine.prepare()
        try engine.start()
        if configObserver == nil {
            configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                                    object: engine, queue: .main) { [weak self] _ in
                self?.engineConfigurationChanged()
            }
        }
        if motore == .attesa { chooseEngine() }
        Log.write("microfono attivo (\(format.channelCount) canali, \(Int(format.sampleRate)) Hz); cancellazione dell'eco: "
                  + (echoCancelling ? "attiva, altre app abbassate: \(Self.nome(ducking))" : "spenta"))
    }

    /// Microfono chiuso per non tenere sveglio il Mac a batteria (Alimentazione.swift): finché resta chiuso
    /// nessun cambio di modalità o di dispositivo lo riaccende.
    private(set) var microfonoSpento = false

    func spegniMicrofono() {
        microfonoSpento = true
        microfonoAttivo = false
        riprovaTimer?.invalidate()
        riprovaTimer = nil
        pause()
        engine.stop()
        Log.write("microfono spento")
    }

    func riaccendiMicrofono() throws {
        microfonoSpento = false
        try startEngine()
        resume()
    }

    /// Cancellazione dell'eco e abbassamento delle altre app cambiati al volo (modalità musica).
    func reconfigure(echoCancellation: Bool, ducking: AVAudioVoiceProcessingOtherAudioDuckingConfiguration.Level) {
        guard echoCancellation != self.echoCancellation || ducking != self.ducking || !engine.isRunning || !microfonoAttivo else { return }
        self.echoCancellation = echoCancellation
        self.ducking = ducking
        guard !microfonoSpento else { return } // si applica alla riaccensione
        riavviaMicrofono()
    }

    static func nome(_ l: AVAudioVoiceProcessingOtherAudioDuckingConfiguration.Level) -> String {
        switch l {
        case .min: return "minimo"
        case .mid: return "medio"
        case .max: return "massimo"
        default: return "standard"
        }
    }

    /// Un buffer del microfono (dal tap; le prove lo chiamano direttamente con audio da file).
    func tap(_ raw: AVAudioPCMBuffer) {
        let buffer = mono(raw)
        onAudio?(buffer)
        if let ch = buffer.floatChannelData?[0] {
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += ch[i] * ch[i] }
            let rms = sqrt(sum / Float(max(n, 1)))
            let level = max(0, min(1, (20 * log10(max(rms, 1e-6)) + 50) / 40))
            DispatchQueue.main.async { if self.isListening && self.gateOpen { self.onLevel?(level); self.holdIfSpeaking(level) } }
        }
        let b16 = resample(buffer)
        lock.lock()
        ultimoAudio = Date()
        if let b16, let ch = b16.floatChannelData?[0] { ring.append(ch, Int(b16.frameLength)) }
        if let b16 { feed?(b16) }
        let req = request
        lock.unlock()
        req?.append(buffer)
    }

    /// Primo canale in un buffer mono (riconoscimento e impronta vogliono un solo canale).
    private func mono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard let monoFormat, let src = buffer.floatChannelData,
              let out = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dst = out.floatChannelData else { return buffer }
        out.frameLength = buffer.frameLength
        dst[0].update(from: src[0], count: Int(buffer.frameLength))
        return out
    }

    /// Mono a 16 kHz (sul thread del tap: il convertitore tiene lo stato tra un buffer e l'altro).
    private func resample(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if to16kFrom != buffer.format {
            to16k = AVAudioConverter(from: buffer.format, to: ringFormat)
            to16kFrom = buffer.format
        }
        guard let conv = to16k,
              let out = AVAudioPCMBuffer(pcmFormat: ringFormat,
                                         frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate) + 32)
        else { return nil }
        var given = false
        let status = conv.convert(to: out, error: nil) { _, s in
            if given { s.pointee = .noDataNow; return nil }
            given = true
            s.pointee = .haveData
            return buffer
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }

    /// Microfono o uscita cambiati (cuffie, AirPods): il motore si ferma da solo. Lo riaccendo con il formato nuovo.
    private func engineConfigurationChanged() {
        guard !microfonoSpento else { return }
        // Il riavvio stesso può generare un altro avviso: uno ogni 2 s basta.
        guard Date().timeIntervalSince(lastEngineRestart) > 2 else { return }
        Log.write("dispositivo audio cambiato: riavvio il microfono")
        riavviaMicrofono()
        if isListening && motore == .classico { pause(); resume() }
    }

    // MARK: scelta del motore

    /// Per le prove senza microfono: sceglie il motore come farebbe `startEngine`.
    func prepareWithoutMicrophone() { if motore == .attesa { chooseEngine() } }

    private func chooseEngine() {
        guard #available(macOS 26.0, *) else { setEngine(.classico, why: "macOS precedente al 26"); return }
        Task {
            let it = Locale(identifier: "it-IT")
            let installed = await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == "it-IT" }
            let probe = SpeechTranscriber(locale: it, preset: .progressiveTranscription)
            let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe])
            await MainActor.run {
                if installed, let fmt {
                    self.analyzerFormat = fmt
                    self.setEngine(.apple, why: "SpeechTranscriber, sul dispositivo")
                } else {
                    self.setEngine(.classico, why: installed ? "formato audio non disponibile" : "modello italiano in download")
                }
            }
            if !installed, let req = try? await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                do { try await req.downloadAndInstall(); Log.write("modello italiano di SpeechTranscriber scaricato: attivo dal prossimo avvio") }
                catch { Log.write("download del modello italiano non riuscito: \(error.localizedDescription)") }
            }
        }
    }

    private func setEngine(_ m: Motore, why: String) {
        motore = m
        Log.write("riconoscimento: \(m == .apple ? "Apple SpeechTranscriber" : "SFSpeechRecognizer (classico)") — \(why)"
                  + (whisper != nil ? "; testo definitivo con Whisper" : ""))
        if isListening && gateOpen { startRecognition(preRoll: 0) }
    }

    // MARK: ascolto

    /// Voce sopra il rumore di fondo in questo momento (sul segnale già ripulito dall'eco, se attiva).
    var voiceActive: Bool { isListening && gateOpen && voicedBuffers >= 3 }

    /// C'è una frase dell'utente in corso, non ancora consegnata.
    var hasPendingSpeech: Bool { isListening && !(committed.isEmpty && lastText.isEmpty) }

    func resume() {
        guard !isListening else { return }
        isListening = true
        lastText = ""
        currentWords = []
        lastTokens = []
        guard gateOpen else { return }
        if motore == .apple, sessione != nil {
            moveCut(to: now, keepLast: 0)
        } else {
            startRecognition(preRoll: 0)
        }
    }

    func pause() {
        guard isListening else { return }
        isListening = false
        clearUtterance()
        if motore == .classico { end() }
        onLevel?(0)
    }

    /// Butta via quanto sentito finora (l'eco della voce di Jarvis) e riparte da una trascrizione pulita.
    /// `keepLast`: secondi finali da tenere, perché l'utente comincia spesso a parlare sulla coda di Jarvis;
    /// le parole lì dentro uguali alle ultime di `echoTail` (ciò che Jarvis stava dicendo) vengono tolte.
    func reset(keepLast: Double = 0, echoTail tail: [String] = []) {
        guard motore == .apple, sessione != nil, isListening, gateOpen else {
            pause()
            resume()
            return
        }
        clearUtterance()
        // Con keepLast niente chiusura: chiudere su un istante passato scarta ciò che Apple ha sentito dopo
        // (prova del 16/12: «Nuova» detto sulla coda spariva). Il blocco si chiude da sé, con i tempi delle parole.
        moveCut(to: now, keepLast: keepLast, finalizeNow: keepLast == 0)
        echoCut = keepLast > 0 ? now : nil
        echoTail = keepLast > 0 ? tail : []
        update()
    }

    /// Apre o chiude il cancello (modalità musica). Aprendo, `preRoll` secondi di audio già registrato
    /// entrano nella trascrizione: le parole dette mentre il microfono si riconfigura non vanno perse.
    func setGate(_ open: Bool, preRoll: Double = 0) {
        guard open != gateOpen else { return }
        gateOpen = open
        if open {
            if isListening { startRecognition(preRoll: preRoll) }
        } else {
            clearUtterance()
            stopRecognition()
            onLevel?(0)
        }
    }

    private func clearUtterance() {
        silenceTimer?.invalidate(); silenceTimer = nil
        deliverCut = nil
        deliverRetries = 0
        pauseTimer?.invalidate(); pauseTimer = nil
        committed = ""
        lastText = ""
        currentWords = []
        lastTokens = []
        echoCut = nil
        echoTail = []
        specCache = nil
        legacyStartRing = nil
    }

    private func startRecognition(preRoll: Double) {
        switch motore {
        case .attesa: return
        case .classico: if request == nil { begin() }
        case .apple:
            if #available(macOS 26.0, *) {
                if sessione == nil { startSession(preRoll: preRoll) } else { moveCut(to: now, keepLast: preRoll, finalizeNow: preRoll == 0) }
            }
        }
    }

    private func stopRecognition() {
        if motore == .classico { end() }
        if #available(macOS 26.0, *) { endSession() }
    }

    // MARK: sessione Apple

    @available(macOS 26.0, *)
    private final class Sessione {
        let analyzer: SpeechAnalyzer
        let cont: AsyncStream<AnalyzerInput>.Continuation
        var task: Task<Void, Never>?
        init(analyzer: SpeechAnalyzer, cont: AsyncStream<AnalyzerInput>.Continuation) {
            self.analyzer = analyzer
            self.cont = cont
        }
    }

    /// Secondi trascorsi nella sessione Apple corrente (tempo dell'audio, non dell'orologio).
    private var now: Double {
        lock.lock(); defer { lock.unlock() }
        return Double(ring.total - sessionStartRing) / Double(AudioRing.rate)
    }

    private func ringIndex(_ t: Double) -> Int { sessionStartRing + Int(t * Double(AudioRing.rate)) }

    @available(macOS 26.0, *)
    private func startSession(preRoll: Double) {
        guard let fmt = analyzerFormat else { return }
        let transcriber = SpeechTranscriber(locale: Locale(identifier: "it-IT"), transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [.audioTimeRange])
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        let s = Sessione(analyzer: analyzer, cont: cont)
        sessionGen += 1
        let gen = sessionGen
        sessione = s
        sessionStarted = Date()
        finals = []
        volatile = []
        consumedUntil = 0
        utteranceFloor = 0
        let ctx = AnalysisContext()
        ctx.contextualStrings[.general] = Listener.vocabulary
        Task {
            try? await analyzer.setContext(ctx)
            do { try await analyzer.start(inputSequence: stream) } catch {
                Log.write("riconoscimento Apple non avviato: \(error.localizedDescription)")
            }
        }
        let me = WeakListener(self)
        s.task = Task {
            do {
                for try await r in transcriber.results {
                    let words = Listener.parole(r)
                    let final = r.isFinal
                    let end = r.range.end.seconds
                    await MainActor.run { me.value?.result(words, final: final, end: end, gen: gen) }
                }
            } catch {
                await MainActor.run { me.value?.sessionFailed(error, gen: gen) }
            }
        }
        // Avvio atomico rispetto al tap: l'audio già nell'anello (pre-roll) e poi quello in arrivo, senza buchi.
        let conv = fmt == ringFormat ? nil : AVAudioConverter(from: ringFormat, to: fmt)
        let live = conv.map { _ in AVAudioConverter(from: ringFormat, to: fmt) } ?? nil
        lock.lock()
        sessionStartRing = max(ring.oldest, ring.total - Int(preRoll * Double(AudioRing.rate)))
        let pre = ring.read(from: sessionStartRing, to: ring.total)
        if !pre.isEmpty, let b = Self.buffer(pre, format: ringFormat), let x = Self.convert(b, with: conv, to: fmt) {
            cont.yield(AnalyzerInput(buffer: x))
        }
        feed = { b in if let x = Self.convert(b, with: live, to: fmt) { cont.yield(AnalyzerInput(buffer: x)) } }
        lock.unlock()
    }

    @available(macOS 26.0, *)
    private func endSession() {
        guard let s = sessione as? Sessione else { return }
        lock.lock(); feed = nil; lock.unlock()
        sessione = nil
        sessionGen += 1
        s.cont.finish()
        s.task?.cancel()
        Task { await s.analyzer.cancelAndFinishNow() }
        finals = []
        volatile = []
    }

    @available(macOS 26.0, *)
    private func sessionFailed(_ error: Error, gen: Int) {
        guard gen == sessionGen else { return }
        Log.write("riconoscimento Apple interrotto (\(error.localizedDescription)): riparto")
        endSession()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if self.isListening && self.gateOpen && self.sessione == nil { self.startSession(preRoll: 0.5) }
        }
    }

    /// Le parole contano da `t - keepLast`. Con `finalizeNow` quelle fino a `t` si chiudono subito, così hanno
    /// il loro istante esatto (va chiuso solo l'istante presente: chiudere nel passato perde l'audio seguente).
    private func moveCut(to t: Double, keepLast: Double, finalizeNow: Bool = true) {
        consumedUntil = max(consumedUntil, t - keepLast)
        utteranceFloor = consumedUntil
        if finalizeNow { finalize(through: t) }
    }

    private func finalize(through t: Double) {
        guard #available(macOS 26.0, *), let s = sessione as? Sessione else { return }
        let time = CMTime(seconds: max(0, t), preferredTimescale: 16_000)
        Task { try? await s.analyzer.finalize(through: time) }
    }

    @available(macOS 26.0, *)
    private static func parole(_ r: SpeechTranscriber.Result) -> [Parola] {
        var out: [Parola] = []
        for run in r.text.runs {
            let s = String(r.text[run.range].characters)
            if let tr = run.audioTimeRange {
                out.append(Parola(text: s, start: tr.start.seconds, end: tr.end.seconds))
            } else if !out.isEmpty {
                out[out.count - 1].text += s
            } else {
                out.append(Parola(text: s, start: r.range.start.seconds, end: r.range.start.seconds))
            }
        }
        return out
    }

    private func result(_ words: [Parola], final: Bool, end: Double, gen: Int) {
        guard gen == sessionGen else { return }
        if Listener.debug {
            let w = words.map { String(format: "%@[%.2f-%.2f]", $0.text, $0.start, $0.end) }.joined()
            print(String(format: "      %@ taglio=%.2f ora=%.2f %@", final ? "FINALE" : "volat.", consumedUntil, now, w))
        }
        if final {
            finals.append(contentsOf: words)
            volatile.removeAll { $0.start < end }
            finals.removeAll { $0.end < consumedUntil - 3 }
        } else {
            volatile = words
        }
        update()
        // Sessione lunga: la rinnovo in un momento di quiete (nessuna frase in corso, nessuna voce).
        if #available(macOS 26.0, *), Date().timeIntervalSince(sessionStarted) > 900, lastText.isEmpty, voicedBuffers == 0,
           silenceTimer == nil {
            endSession()
            if isListening && gateOpen { startSession(preRoll: 0) }
        }
    }

    /// Testo della frase corrente: parole chiuse e provvisorie dal punto di taglio in poi.
    private func update() {
        guard isListening, gateOpen, motore == .apple else { return }
        // Conta la fine della parola: l'inizio, nei risultati di Apple, ingloba il silenzio che la precede.
        var ws = finals.filter { $0.end > consumedUntil + 0.1 && (deliverCut == nil || $0.start < deliverCut!) }
        // Un blocco provvisorio non ha i tempi delle singole parole: conta se arriva oltre il taglio. Se lo scavalca
        // (comincia prima), il testo è provvisorio finché Apple non lo chiude; alla consegna si aspetta la chiusura.
        ws += volatile.filter { $0.end > consumedUntil + 0.05 }
        var text = Self.clean(ws.map(\.text).joined())
        if let cut = echoCut, !echoTail.isEmpty, let first = ws.first, first.start < cut {
            let k = TextRules.echoTailCount(heard: TextRules.words(text), spokenTail: echoTail)
            if k > 0 { text = TextRules.dropLeadingWords(text, k) }
        }
        let tokens = TextRules.words(text)
        if tokens.isEmpty {
            if !lastText.isEmpty { lastText = ""; currentWords = []; lastTokens = [] }
            return
        }
        if lastText.isEmpty { utteranceFloor = consumedUntil }
        currentWords = ws
        // Parole nuove = il testo si allunga o cambia l'ultima parola. Se si accorcia è Apple che corregge
        // (la chiusura toglie l'eco iniziale): non è voce, il silenzio continua a contare.
        let fresh = tokens.count > lastTokens.count || (tokens.count == lastTokens.count && tokens.last != lastTokens.last)
        lastTokens = tokens
        guard text != lastText else { return }
        lastText = text
        onPartial?(TextRules.fixTranscript(text))
        // In attesa dei risultati finali per la consegna il testo cambia senza parole nuove: il timer resta quello.
        guard deliverCut == nil else { return }
        if fresh { lastWordAt = Date() }
        if fresh || silenceTimer == nil { armSilenceTimer() }
    }

    static func clean(_ s: String) -> String {
        s.split(whereSeparator: { $0 == " " || $0 == "\n" }).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func buffer(_ samples: [Float], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        b.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return b
    }

    private static func convert(_ b: AVAudioPCMBuffer, with conv: AVAudioConverter?, to fmt: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let conv else { return b }
        guard let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * fmt.sampleRate / b.format.sampleRate) + 32)
        else { return nil }
        var given = false
        let status = conv.convert(to: out, error: nil) { _, s in
            if given { s.pointee = .noDataNow; return nil }
            given = true
            s.pointee = .haveData
            return b
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }

    // MARK: motore classico (SFSpeechRecognizer)

    private func begin() {
        guard let recognizer, recognizer.isAvailable else {
            Log.write("riconoscimento vocale non disponibile, riprovo")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.isListening && self.gateOpen { self.begin() } }
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        req.taskHint = .dictation
        req.contextualStrings = Listener.vocabulary
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        lock.lock(); request = req; legacyFloorRing = ring.total; lock.unlock()
        lastText = ""
        firstSegmentAt = 0
        startedAt = Date()
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async { self?.handle(result: result, error: error, for: req) }
        }
    }

    private func end() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        pauseTimer?.invalidate()
        pauseTimer = nil
        stopClassic()
    }

    private func stopClassic() {
        lock.lock(); let req = request; request = nil; lock.unlock()
        req?.endAudio()
        task?.cancel()
        task = nil
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?, for req: SFSpeechAudioBufferRecognitionRequest) {
        lock.lock(); let isCurrent = req === request; let total = ring.total; lock.unlock()
        guard isCurrent else { return }
        if let result {
            let text = result.bestTranscription.formattedString
            let start = result.bestTranscription.segments.first?.timestamp ?? 0
            if text != lastText {
                if committed.isEmpty && lastText.isEmpty {
                    legacyStartRing = max(legacyFloorRing, total - 2 * AudioRing.rate)
                }
                // Ripartito da zero dopo una pausa: quanto detto prima resta nella frase.
                if TextRules.isRestart(previous: lastText, current: text, previousStart: firstSegmentAt, currentStart: start) {
                    Log.write("riconoscimento ripartito: tengo \(lastText.count) caratteri")
                    committed = Listener.join(committed, lastText)
                }
                firstSegmentAt = start
                lastText = text
                lastWordAt = Date()
                onPartial?(TextRules.fixTranscript(Listener.join(committed, text)))
                armSilenceTimer()
            }
            // Il riconoscimento chiude il pezzo da solo durante una pausa: lo tengo e continuo ad ascoltare.
            if result.isFinal { continueUtterance(); return }
        }
        if error != nil {
            if !lastText.isEmpty || !committed.isEmpty { continueUtterance(); return }
            // Nessuna parola (silenzio prolungato o limite di durata): ricomincia, con una pausa se l'errore è immediato.
            let quick = Date().timeIntervalSince(startedAt) < 1
            end()
            DispatchQueue.main.asyncAfter(deadline: .now() + (quick ? 1.5 : 0.05)) {
                if self.isListening && self.gateOpen && self.request == nil { self.begin() }
            }
        }
    }

    /// Chiude il pezzo corrente senza consegnare la frase: la consegna resta al timer del silenzio.
    private func continueUtterance() {
        committed = Listener.join(committed, lastText)
        lastText = ""
        stopClassic()
        if silenceTimer == nil { armSilenceTimer() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if self.isListening && self.gateOpen && self.request == nil { self.begin() }
        }
    }

    // MARK: fine della frase

    private func armSilenceTimer() {
        silenceTimer?.invalidate()
        // Frase a metà: aspetto di più. Frase chiaramente finita (sì/no atteso, richiamo, domanda): chiudo prima.
        let wait = TextRules.silenceWait(for: Listener.join(committed, lastText), base: silenceSeconds,
                                         expectingAnswer: expectingAnswer?() ?? false, awaitingWake: awaitingWake?() ?? false)
        currentWait = wait
        silenceTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in self?.deliver() }
        pauseTimer?.invalidate()
        pauseTimer = nil
        if pauseSeconds > 0, wait > pauseSeconds + 0.3, !(expectingAnswer?() ?? false) {
            pauseTimer = Timer.scheduledTimer(withTimeInterval: pauseSeconds, repeats: false) { [weak self] _ in
                self?.pauseReached()
            }
        }
    }

    /// Pausa breve: il testo parte in anticipo, già con la trascrizione definitiva di Whisper.
    private func pauseReached() {
        guard isListening, voicedBuffers == 0 else { return }
        let text = Listener.join(committed, lastText)
        guard !text.isEmpty else { return }
        let tokens = TextRules.words(text)
        finalText(text, clip: clipRange(), tail: currentEchoTail, short: false) { [weak self] final in
            guard let self, self.isListening, TextRules.words(Listener.join(self.committed, self.lastText)) == tokens else { return }
            self.specCache = (tokens, final)
            self.onPause?(TextRules.fixTranscript(final))
        }
    }

    /// Il richiamo dell'eco vale solo per la frase che è cominciata sulla coda della voce di Jarvis.
    private var currentEchoTail: [String] {
        guard let cut = echoCut, let first = currentWords.first, first.start < cut else { return [] }
        return echoTail
    }

    /// Campioni dell'anello che contengono la frase corrente, con un margine prima della prima parola
    /// (Apple può perderla, Whisper no) e dopo l'ultima.
    private func clipRange() -> (Int, Int) {
        lock.lock(); let total = ring.total; lock.unlock()
        if motore == .apple, let first = currentWords.first, let last = currentWords.last {
            let from = ringIndex(max(utteranceFloor, first.start - 0.8))
            return (from, min(total, ringIndex(last.end + 0.35)))
        }
        return (legacyStartRing ?? max(legacyFloorRing, total - 4 * AudioRing.rate), total)
    }

    /// Blocco provvisorio che comincia prima del taglio: le sue parole non si possono ancora separare.
    private var straddling: Bool {
        currentWords.contains { w in w.start < consumedUntil - 0.15 && !finals.contains { $0.start == w.start && $0.end == w.end } }
    }
    private var deliverRetries = 0
    /// Istante in cui è scattato il silenzio che chiude la frase: da qui comincia la prossima.
    private var deliverCut: Double?

    private func deliver() {
        if motore == .apple {
            // Dopo il silenzio si può chiudere fino a ora senza perdere nulla.
            if deliverCut == nil { deliverCut = now; finalize(through: deliverCut!) }
            // Senza Whisper il testo è quello di Apple: un blocco che comincia prima del taglio va prima chiuso,
            // così le parole hanno il loro istante (al massimo 1,25 s di attesa).
            if straddling, !(whisper?.ready ?? false), deliverRetries < 5 {
                deliverRetries += 1
                silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in self?.deliver() }
                return
            }
        }
        deliverRetries = 0
        let cut = deliverCut
        deliverCut = nil
        lastWait = currentWait
        lastUtteranceWordAt = lastWordAt
        let text = Listener.join(committed, lastText)
        let clip = clipRange()
        let tail = currentEchoTail
        let tokens = TextRules.words(text)
        let cached = specCache?.tokens == tokens ? specCache?.text : nil
        let short = (expectingAnswer?() ?? false) && tokens.count <= 2
        if motore == .apple {
            consumedUntil = max(consumedUntil, cut ?? now)
            finals.removeAll { $0.end <= consumedUntil + 0.1 }
            clearUtterance()
        } else {
            clearUtterance()
            end()
            if isListening && gateOpen { begin() }
        }
        guard !text.isEmpty else { return }
        let seq = deliverySeq
        deliverySeq += 1
        let emit: (String) -> Void = { [weak self] final in
            guard let self else { return }
            self.deliveryReady[seq] = final
            while let t = self.deliveryReady.removeValue(forKey: self.deliveryNext) {
                self.deliveryNext += 1
                self.onUtterance?(TextRules.fixTranscript(t))
            }
        }
        if let cached { emit(cached); return }
        finalText(text, clip: clip, tail: tail, short: short, done: emit)
    }

    /// Chiude subito la frase in corso (fine dell'ascolto a scorciatoia, quando l'audio di fondo non lascia mai silenzio).
    /// Restituisce false se non c'era nulla da consegnare.
    @discardableResult
    func flush() -> Bool {
        guard hasPendingSpeech else { return false }
        silenceTimer?.invalidate(); silenceTimer = nil
        pauseTimer?.invalidate(); pauseTimer = nil
        deliverRetries = 5 // niente attese: il testo si prende com'è (Whisper lo rifà sull'audio)
        deliver()
        return true
    }

    /// Testo definitivo: Whisper sull'audio della frase se pronto e coerente con Apple, altrimenti Apple.
    private func finalText(_ apple: String, clip: (Int, Int), tail: [String], short: Bool, done: @escaping (String) -> Void) {
        guard let whisper, whisper.ready, !short else { done(apple); return }
        lock.lock(); let samples = ring.read(from: clip.0, to: clip.1); lock.unlock()
        guard samples.count > AudioRing.rate * 3 / 10 else { done(apple); return }
        let t0 = Date()
        whisper.transcribe(samples) { w in
            guard let w, TextRules.preferWhisper(apple: apple, whisper: w) else {
                if let w, let merged = TextRules.mergeWake(apple: apple, whisper: w) {
                    Log.write("trascrizione: richiamo di Apple e richiesta di Whisper «\(merged)» — Apple: «\(apple)»")
                    done(merged)
                    return
                }
                if let w, !w.isEmpty { Log.write("trascrizione: tengo Apple «\(apple)» (Whisper: «\(w)»)") }
                done(apple)
                return
            }
            var text = w
            let k = TextRules.echoTailCount(heard: TextRules.words(w), spokenTail: tail)
            if k > 0 { text = TextRules.dropLeadingWords(w, k) }
            if TextRules.words(text) != TextRules.words(apple) {
                Log.write(String(format: "trascrizione (Whisper, %.2f s): «%@» — Apple: «%@»", Date().timeIntervalSince(t0), text, apple))
            }
            done(text.isEmpty ? apple : text)
        }
    }

    /// Il riconoscimento può restare indietro o ripartire mentre si parla: finché il microfono sente la voce
    /// la frase resta aperta. Il limite di 20 s senza parole nuove evita che un rumore costante la blocchi.
    private func holdIfSpeaking(_ level: Float) {
        // Il fondo scende in fretta verso i momenti quieti e sale piano, così la voce non lo trascina su.
        noiseFloor += (level - noiseFloor) * (level < noiseFloor ? 0.05 : 0.0015)
        voicedBuffers = level > noiseFloor + 0.12 ? voicedBuffers + 1 : 0
        guard voicedBuffers >= 4, silenceTimer?.isValid == true, Date().timeIntervalSince(lastWordAt) < 20 else { return }
        armSilenceTimer()
    }

    static func join(_ a: String, _ b: String) -> String {
        let a = a.trimmingCharacters(in: .whitespacesAndNewlines), b = b.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? b : (b.isEmpty ? a : a + " " + b)
    }
}
