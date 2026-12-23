import AppKit
import AVFoundation

/// Modalità musica. Con la cancellazione dell'eco accesa, macOS abbassa il volume delle altre app: per chi ascolta
/// musica o guarda un video è un difetto. Allora:
/// - nessun'altra app suona → ascolto continuo come sempre ("sveglia Jarvis", cancellazione dell'eco accesa);
/// - un'altra app suona → la cancellazione dell'eco si spegne (il volume resta pieno) e il riconoscimento si ferma;
///   si parla a Jarvis con ⇧⌥Spazio. Solo durante quell'ascolto il Mac abbassa le altre app, poi le riporta su.
/// Il passaggio è automatico, ma mai mentre Jarvis parla o l'utente sta dicendo una frase.
extension AppController {
    enum MicMode: String { case normale, musica, ascolto, chiamata }

    /// In chiamata (un'altra app usa il microfono) Jarvis ascolta solo da sveglio, acceso a mano, senza eco-cancel né ducking.
    var isCallMode: Bool { config.musicMode && audioAltrui.calling }
    var isMusicMode: Bool { config.musicMode && audioAltrui.playing && !isCallMode }

    func wireMusica() {
        hotKey?.register(HotKey.toggle, id: 1) { [weak self] in self?.hotKeyPressed() }
        talkCombo = hotKey?.register(HotKey.talk, id: 2) { [weak self] in self?.talkPressed() }
        guard config.musicMode else { return }
        audioAltrui.ignore = Set(config.musicIgnoreApps).union([Bundle.main.bundleIdentifier ?? ""])
        audioAltrui.ignoreOutput = Set(config.musicIgnoreOutputApps)
        audioAltrui.onChange = { [weak self] playing, apps in
            guard let self else { return }
            let key = self.talkCombo?.label ?? "la scorciatoia"
            Log.write(playing ? "audio in riproduzione (\(apps.joined(separator: ", "))): modalità musica, volume pieno; per parlare \(key)"
                              : "audio delle altre app fermo: ascolto continuo")
            self.applyMicMode()
        }
        audioAltrui.onCallChange = { [weak self] calling in
            let who = self?.audioAltrui.callApps.joined(separator: ", ") ?? ""
            Log.write(calling ? "microfono in uso da un'altra app (chiamata: \(who)): Jarvis ascolta solo da sveglio" : "chiamata finita: ascolto normale")
            self?.applyMicMode()
        }
        audioAltrui.start()
    }

    /// Menu ○: un'app tiene l'audio aperto senza suonare (una scheda del browser) e Jarvis resta in modalità musica.
    /// Da qui il suo audio non conta più, anche ai prossimi avvii; il suo microfono continua a valere come chiamata.
    func ignoreCurrentAudio() {
        guard isMusicMode else { return }
        let apps = audioAltrui.apps
        audioAltrui.ignoreOutput.formUnion(apps)
        JarvisConfig.aggiungi(apps, a: "musicIgnoreOutputApps", predefiniti: config.musicIgnoreOutputApps)
        Log.write("audio di \(apps.joined(separator: ", ")) ignorato da ora in poi (musicIgnoreOutputApps)")
    }

    static func duckingLevel(_ s: String) -> AVAudioVoiceProcessingOtherAudioDuckingConfiguration.Level {
        switch s.lowercased() {
        case "min": return .min
        case "mid": return .mid
        case "default", "standard": return .default
        default: return .max
        }
    }

    /// Porta il microfono nella modalità giusta appena possibile.
    func applyMicMode() {
        guard greeted, !shuttingDown else { return }
        let want: MicMode = isCallMode ? .chiamata : (talkActive ? .ascolto : (isMusicMode ? .musica : .normale))
        if want == .chiamata, micMode == .chiamata { listener.setGate(awake) } // sveglio a mano = microfono aperto
        guard want != micMode else { micModeWaitSince = nil; return }
        // Riconfigurare il microfono riavvia il motore audio, che è anche la voce di Jarvis: si aspetta che taccia
        // e che la frase dell'utente sia finita. Fuori dall'ascolto a scorciatoia si esce subito (lì la "frase"
        // può essere il parlato di un video, che non finisce mai); la frase si aspetta al massimo 4 s, perché
        // con la musica accesa il microfono sente anche lei.
        let since = micModeWaitSince ?? Date()
        let waitSpeech = micMode != .ascolto && want != .ascolto && listener.hasPendingSpeech && Date().timeIntervalSince(since) < 4
        if want != .ascolto, speaker.isBusy || waitSpeech {
            micModeWaitSince = since
            micModeRetry?.invalidate()
            micModeRetry = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in self?.applyMicMode() }
            return
        }
        micModeRetry?.invalidate()
        micModeWaitSince = nil
        let from = micMode
        micMode = want
        switch want {
        case .normale:
            listener.reconfigure(echoCancellation: config.echoCancellation, ducking: .min)
            listener.setGate(true)
        case .musica:
            listener.setGate(false)
            listener.reconfigure(echoCancellation: false, ducking: .min)
        case .chiamata:
            listener.reconfigure(echoCancellation: false, ducking: .min)
            listener.setGate(awake)
        case .ascolto:
            listener.reconfigure(echoCancellation: true, ducking: Self.duckingLevel(config.musicDucking))
            listener.setGate(true)
        }
        Log.write("microfono: \(from.rawValue) → \(want.rawValue)")
    }

    /// ⇧⌥Spazio. In modalità musica apre l'ascolto; premuta di nuovo lo chiude e consegna subito ciò che ha sentito.
    /// Fuori dalla modalità musica sveglia Jarvis o lo zittisce per parlare.
    func talkPressed() {
        guard greeted, !shuttingDown else { return }
        if talkActive {
            endTalk(listener.flush() ? "frase chiusa con la scorciatoia" : "annullato con la scorciatoia")
            return
        }
        if speaker.isBusy {
            Log.write("scorciatoia per parlare: Jarvis tace")
            speaker.stop()
            if busy { muteTurn = true }
        }
        guard isMusicMode else {
            if !awake { wake(command: nil) }
            return
        }
        startTalk(reason: "scorciatoia")
    }

    /// Ascolto a tempo in modalità musica. Si chiude con la frase; con un video che parla in sottofondo il silenzio
    /// non arriva mai, allora la frase si chiude quando la voce vicina al microfono (quella dell'utente, più forte
    /// dell'audio abbassato) tace da 1,5 s, o al più tardi dopo 20 s. Senza parole si chiude dopo 8 s.
    func startTalk(reason: String) {
        guard isMusicMode, !talkActive else { return }
        talkActive = true
        talkStartedAt = Date()
        talkHeardAt = nil
        if !awake {
            awake = true
            hud.asleep = false
            statusItem?.button?.title = "◉"
        }
        showHUD()
        applyMicMode()
        // Riaprire il microfono può richiedere secondi (9 il 22/12): il tempo per parlare parte da quando è aperto.
        talkStartedAt = Date()
        hud.state = awaitingAnswer ? .approval : .listening
        hud.caption = awaitingAnswer ? "Sì o no?" : "Ti ascolto…"
        NSSound(named: "Pop")?.play()
        Log.write("ascolto in modalità musica (\(reason)): altre app abbassate")
        scheduleSleep()
        talkTimer?.invalidate()
        talkTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, self.talkActive else { return }
            let elapsed = Date().timeIntervalSince(self.talkStartedAt)
            if self.listener.voiceActive { self.talkHeardAt = Date() }
            let pending = self.listener.hasPendingSpeech
            if !pending {
                if RegolaAscoltoMusica.chiudeSenzaParole(secondi: elapsed, attendeConferma: self.awaitingAnswer) { self.endTalk("nessuna frase") }
                return
            }
            let quiet = self.talkHeardAt.map { Date().timeIntervalSince($0) > 1.5 } ?? false
            if elapsed > 20 || (quiet && elapsed > 2) {
                self.listener.flush()
                self.endTalk(elapsed > 20 ? "limite di 20 s" : "voce finita, l'audio di fondo continua")
            }
        }
    }

    func endTalk(_ why: String) {
        guard talkActive else { return }
        talkActive = false
        talkTimer?.invalidate()
        // Ciò che resta (il parlato del video) non è una frase per Jarvis.
        if listener.hasPendingSpeech { listener.reset() }
        Log.write("fine dell'ascolto in modalità musica (\(why)): volume delle altre app ripristinato")
        if hud.state == .listening || hud.state == .hearing { hud.caption = "" }
        applyMicMode()
    }

    /// Dopo che Jarvis ha parlato: in modalità musica si riapre l'ascolto se aspetta una risposta
    /// (una conferma, o una domanda alla fine di una conversazione appena avviata con la scorciatoia).
    func reopenTalkIfAsked() {
        guard isMusicMode, !talkActive else { return }
        let asked = lastSpokenText.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        if RegolaAscoltoMusica.riapre(sveglio: awake, attendeConferma: awaitingAnswer, haChiesto: asked,
                                      secondiDallAscolto: Date().timeIntervalSince(talkStartedAt)) {
            startTalk(reason: awaitingAnswer ? "conferma" : "domanda di Jarvis")
        }
    }
}
