import AVFoundation
import Speech

/// Ascolto continuo con il riconoscimento vocale di Apple (sul dispositivo quando disponibile).
/// Una frase si chiude dopo `silenceSeconds` senza nuove parole.
final class Listener {
    var onPartial: ((String) -> Void)?
    var onUtterance: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?
    /// Audio grezzo del microfono, sul thread del tap (per l'impronta vocale). Va impostato prima di `startEngine`.
    var onAudio: ((AVAudioPCMBuffer) -> Void)?
    /// Jarvis aspetta un sì o un no: la risposta breve si chiude dopo una pausa corta.
    var expectingAnswer: (() -> Bool)?
    /// Breve pausa a frase non ancora chiusa: il testo può partire in anticipo verso Claude.
    var onPause: ((String) -> Void)?
    /// Secondi di pausa che fanno scattare `onPause` (0 = mai).
    var pauseSeconds: Double = 0

    /// Motore audio condiviso con Speaker: con la cancellazione dell'eco la voce di Jarvis che esce da qui
    /// viene tolta dal microfono, così il riconoscimento e l'impronta sentono l'utente anche mentre Jarvis parla.
    let engine = AVAudioEngine()
    /// Cancellazione dell'eco (voice processing di macOS) da attivare in `startEngine`.
    var echoCancellation = false
    /// La cancellazione dell'eco è davvero attiva.
    private(set) var echoCancelling = false
    private var monoFormat: AVAudioFormat?
    private var configObserver: NSObjectProtocol?
    private var lastEngineRestart = Date.distantPast
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "it-IT"))
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var pauseTimer: Timer?
    private var lastWordAt = Date()
    private var voicedBuffers = 0
    /// Rumore di fondo stimato: la voce è ciò che lo supera di un margine, qualunque sia il microfono o la stanza.
    private var noiseFloor: Float = 0.25
    /// Istante del primo segmento della trascrizione corrente: se salta in avanti il riconoscimento è ripartito.
    private var firstSegmentAt: Double = 0
    /// Pezzi già chiusi dal riconoscimento durante le pause: la frase continua finché non c'è vero silenzio.
    private var committed = ""
    private var lastText = ""
    private var startedAt = Date()
    private let silenceSeconds: Double
    private(set) var isListening = false
    /// Pausa di silenzio usata per chiudere l'ultima frase consegnata (per il registro dei tempi).
    private(set) var lastWait: Double = 0
    /// Ultima parola nuova della frase consegnata: da qui si misura l'attesa percepita dall'utente.
    private(set) var lastUtteranceWordAt = Date()
    private var currentWait: Double = 0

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
        "Stripe", "Next.js", "agente", "task", "coach",
        // Servizi
        "fish.audio", "ElevenLabs", "Higgsfield", "Wispr Flow", "IONOS", "Twilio", "GetResponse",
    ]

    func startEngine() throws {
        if engine.isRunning { engine.stop() } // la voce di Jarvis può averlo già avviato: il voice processing va acceso a motore fermo
        let input = engine.inputNode
        echoCancelling = false
        if echoCancellation {
            do {
                if !input.isVoiceProcessingEnabled { try input.setVoiceProcessingEnabled(true) }
                // Niente abbassamento della musica o delle altre app mentre Jarvis ascolta.
                if #available(macOS 14.0, *) {
                    input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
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
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] raw, _ in
            guard let self else { return }
            let buffer = self.mono(raw)
            self.lock.lock(); let req = self.request; self.lock.unlock()
            req?.append(buffer)
            self.onAudio?(buffer)
            if let ch = buffer.floatChannelData?[0] {
                let n = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<n { sum += ch[i] * ch[i] }
                let rms = sqrt(sum / Float(max(n, 1)))
                let level = max(0, min(1, (20 * log10(max(rms, 1e-6)) + 50) / 40))
                DispatchQueue.main.async { if self.isListening { self.onLevel?(level); self.holdIfSpeaking(level) } }
            }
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
        Log.write("microfono attivo (\(format.channelCount) canali, \(Int(format.sampleRate)) Hz); cancellazione dell'eco: "
                  + "\(echoCancelling ? "attiva" : "spenta"); riconoscimento on-device: \(recognizer?.supportsOnDeviceRecognition == true)")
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

    /// Microfono o uscita cambiati (cuffie, AirPods): il motore si ferma da solo. Lo riaccendo con il formato nuovo.
    private func engineConfigurationChanged() {
        // Il riavvio stesso può generare un altro avviso: uno ogni 2 s basta.
        guard Date().timeIntervalSince(lastEngineRestart) > 2 else { return }
        lastEngineRestart = Date()
        Log.write("dispositivo audio cambiato: riavvio il microfono")
        do { try startEngine() } catch { Log.write("microfono non ripartito: \(error.localizedDescription)") }
        if isListening { pause(); resume() }
    }

    /// Voce sopra il rumore di fondo in questo momento (sul segnale già ripulito dall'eco, se attiva).
    var voiceActive: Bool { isListening && voicedBuffers >= 3 }

    func resume() {
        guard !isListening else { return }
        isListening = true
        begin()
    }

    /// C'è una frase dell'utente in corso, non ancora consegnata.
    var hasPendingSpeech: Bool { isListening && !(committed.isEmpty && lastText.isEmpty) }

    func pause() {
        guard isListening else { return }
        isListening = false
        committed = ""
        end()
        onLevel?(0)
    }

    /// Butta via quanto sentito finora e riparte da una trascrizione pulita.
    func reset() {
        pause()
        resume()
    }

    private func begin() {
        guard let recognizer, recognizer.isAvailable else {
            Log.write("riconoscimento vocale non disponibile, riprovo")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.isListening { self.begin() } }
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        req.taskHint = .dictation
        req.contextualStrings = Listener.vocabulary
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        lock.lock(); request = req; lock.unlock()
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
        stopRecognition()
    }

    private func stopRecognition() {
        lock.lock(); let req = request; request = nil; lock.unlock()
        req?.endAudio()
        task?.cancel()
        task = nil
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?, for req: SFSpeechAudioBufferRecognitionRequest) {
        lock.lock(); let isCurrent = req === request; lock.unlock()
        guard isCurrent else { return }
        if let result {
            let text = result.bestTranscription.formattedString
            let start = result.bestTranscription.segments.first?.timestamp ?? 0
            if text != lastText {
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
                if self.isListening && self.request == nil { self.begin() }
            }
        }
    }

    private func armSilenceTimer() {
        silenceTimer?.invalidate()
        // Frase a metà: aspetto di più. Frase chiaramente finita (sì/no atteso, richiamo, domanda): chiudo prima.
        let wait = TextRules.silenceWait(for: Listener.join(committed, lastText), base: silenceSeconds,
                                         expectingAnswer: expectingAnswer?() ?? false)
        currentWait = wait
        silenceTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in self?.deliver() }
        pauseTimer?.invalidate()
        pauseTimer = nil
        if pauseSeconds > 0, wait > pauseSeconds + 0.3, !(expectingAnswer?() ?? false) {
            pauseTimer = Timer.scheduledTimer(withTimeInterval: pauseSeconds, repeats: false) { [weak self] _ in
                guard let self, self.isListening, self.voicedBuffers == 0 else { return }
                let text = Listener.join(self.committed, self.lastText)
                if !text.isEmpty { self.onPause?(TextRules.fixTranscript(text)) }
            }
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

    /// Chiude il pezzo corrente senza consegnare la frase: la consegna resta al timer del silenzio.
    private func continueUtterance() {
        committed = Listener.join(committed, lastText)
        lastText = ""
        stopRecognition()
        if silenceTimer == nil { armSilenceTimer() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if self.isListening && self.request == nil { self.begin() }
        }
    }

    static func join(_ a: String, _ b: String) -> String {
        let a = a.trimmingCharacters(in: .whitespacesAndNewlines), b = b.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? b : (b.isEmpty ? a : a + " " + b)
    }

    private func deliver() {
        lastWait = currentWait
        lastUtteranceWordAt = lastWordAt
        let text = Listener.join(committed, lastText)
        committed = ""
        lastText = ""
        end()
        if isListening { begin() }
        if !text.isEmpty { onUtterance?(TextRules.fixTranscript(text)) }
    }
}
