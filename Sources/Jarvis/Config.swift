import Foundation

/// Impostazioni lette da ~/.jarvis/config.json (le chiavi mancanti prendono il valore predefinito).
struct JarvisConfig: Codable {
    /// Come Jarvis si rivolge all'utente.
    var honorific: String = "Signore"
    /// Modello di Claude Code (vuoto = quello predefinito di Claude Code). Es. "sonnet" per risposte più rapide.
    var model: String = "sonnet"
    /// Livello di effort di Claude Code: low | medium | high | xhigh | max.
    var effort: String = "low"
    /// "elevenlabs" o "fish" (voci neurali) oppure "system" (voce di macOS).
    var ttsProvider: String = "elevenlabs"
    var elevenLabsVoiceId: String = ""
    var elevenLabsModel: String = "eleven_flash_v2_5"
    var elevenLabsStability: Double = 0.5
    var elevenLabsSimilarity: Double = 0.8
    var elevenLabsStyle: Double = 0.15
    var elevenLabsSpeed: Double = 1.0
    /// fish.audio: ID del modello vocale (reference_id) e motore (header "model").
    var fishVoiceId: String = ""
    var fishModel: String = "s3-pro"
    /// low | balanced | normal (normal = qualità massima, più lenta).
    var fishLatency: String = "balanced"
    var fishSpeed: Double = 1.0
    var fishTemperature: Double = 0.7
    var fishTopP: Double = 0.7
    /// Riproduce la voce neurale mentre arriva, senza aspettare il file intero (false = comportamento precedente).
    var streamTTS: Bool = true
    /// Identificatore di una voce di sistema (vuoto = scelta automatica: Luca se installata).
    var systemVoice: String = ""
    var systemSpeechRate: Float = 0.5
    /// Secondi senza conversazione dopo i quali Jarvis torna a riposo (nascosto, in attesa di "sveglia Jarvis").
    var idleSleepSeconds: Double = 45
    /// A riposo il nome detto da solo ("Jarvis", "Ehi Jarvis", "Jarvis, mi senti?") sveglia come "sveglia Jarvis".
    /// false = serve sempre "sveglia".
    var wakeOnNameAlone: Bool = true
    /// A batteria, quando il Mac va a dormire, Jarvis si spegne: il microfono aperto lo terrebbe sveglio tutta la notte.
    var batteryShutdown: Bool = true
    /// Secondi a schermo spento (a batteria) prima dello spegnimento; lo stop del Mac lo spegne subito.
    var batteryScreenOffSeconds: Double = 60
    /// Pausa di silenzio che chiude una frase.
    var silenceSeconds: Double = 2.5
    /// Anticipo: dopo questa breve pausa la frase parte già verso Claude e la risposta si prepara in silenzio;
    /// Jarvis la dice solo quando la frase si chiude identica, altrimenti la scarta. 0 = spento.
    var speculateAfterSeconds: Double = 0.8
    /// Secondi di attesa per un sì/no prima di annullare.
    var approvalTimeoutSeconds: Double = 25
    /// Impronta vocale (~/.jarvis/voce): mentre parla, Jarvis si ferma solo se la voce somiglia all'impronta almeno
    /// quanto questa soglia (coseno 0–1; più alta = più severo). Il registro mostra il punteggio di ogni tentativo.
    /// Si rilegge da config.json a ogni verifica: si regola senza riavviare. Senza impronta registrata non vale.
    /// 0.33 dal 19/12: sul registro la voce normale dell'utente ha mediana 0.40 (metà delle frasi sotto la vecchia
    /// soglia 0.40), l'eco di Jarvis e la TV restano quasi sempre sotto 0.25.
    var voiceThreshold: Double = 0.33
    /// Cancellazione dell'eco sul microfono (voice processing di macOS, in locale): la voce di Jarvis dagli altoparlanti
    /// viene tolta da ciò che sente il microfono, così mentre parla sente l'utente. false = comportamento precedente.
    var echoCancellation: Bool = true
    /// Testo definitivo con Whisper large-v3-turbo in locale (whisper.cpp: `brew install whisper-cpp`); il modello
    /// sta in `whisperModel`. false = solo il riconoscimento di Apple.
    var whisper: Bool = true
    var whisperModel: String = "~/.jarvis/modelli/ggml-large-v3-turbo-q5_0.bin"
    /// Quando Jarvis smette di parlare si tengono gli ultimi secondi sentiti: l'utente comincia spesso a parlare
    /// sulla coda della sua voce, e la prima parola andava persa.
    var preRollSeconds: Double = 0.8
    /// Modalità musica: se un'altra app riproduce audio, il microfono si spegne (niente volume abbassato) e si parla
    /// a Jarvis con ⇧⌥Spazio; solo durante quell'ascolto le altre app si abbassano. false = sempre ascolto continuo.
    var musicMode: Bool = true
    /// Quanto si abbassano le altre app mentre Jarvis ascolta dopo ⇧⌥Spazio: min, mid, max, default.
    var musicDucking: String = "max"
    /// App da non considerare "audio in riproduzione" (bundle o nome), per esempio una che tiene l'audio aperto in silenzio.
    var musicIgnoreApps: [String] = []
    /// App il cui audio non attiva la modalità musica, ma il cui microfono conta come chiamata: quelle che fanno solo
    /// suoni brevi. Un avviso di VS Code tiene l'uscita aperta circa 11 s, e a riposo Jarvis non sentiva il nome.
    var musicIgnoreOutputApps: [String] = ["com.microsoft.VSCode", "com.microsoft.VSCode.helper"]
    /// Con l'impronta registrata, mentre Jarvis parla la voce sentita dal microfono viene confrontata con l'impronta
    /// a intervalli regolari, anche se il riconoscimento non trascrive nulla (prima serviva una parola trascritta).
    var voiceCheckWhileSpeaking: Bool = true
    /// Mentre Jarvis parla, queste parole trascritte lo fermano subito anche se l'impronta non le riconosce,
    /// purché non siano nella frase che Jarvis sta dicendo (la sua eco). Per il resto vale l'impronta.
    /// false = solo l'impronta (più severo con la TV, ma i richiami brevi possono sfuggire).
    var stopWordsIgnoreVoice: Bool = true
    var stopWords: [String] = ["jarvis", "basta", "fermati"]
    /// Secondi di registrazione per l'impronta ("registra la mia voce").
    var voiceEnrollSeconds: Double = 25
    /// Agenti: quanti lavorano insieme (gli altri aspettano in coda), modello ed effort (vuoto = default di Claude Code).
    var maxParallelAgents: Int = 4
    var agentModel: String = ""
    var agentEffort: String = "medium"
    /// Minuti dopo i quali un agente bloccato viene fermato.
    var agentTimeoutMinutes: Double = 45
    /// A fine lavori un agente verificatore controlla i risultati prima del resoconto.
    var verifyAtEnd: Bool = true
    /// Dopo il resoconto un passaggio in sola lettura spunta le voci «da rivedere» e «da approfondire» che risultano
    /// risolte o superate (ControlloVoci). Modello leggero: si paga a ogni giro.
    var autoCloseReview: Bool = true
    var autoCloseModel: String = "sonnet"
    /// Schermo anche per le sessioni di Claude Code avviate fuori da Jarvis (VS Code, terminale), tramite il ponte
    /// scripts/schermo-mcp.py. Conferme con finestra di dialogo, senza voce. Vedi CanaleEsterno.
    var schermoEsterno: Bool = false
    /// Percorso dell'eseguibile claude (vuoto = ricerca automatica).
    var claudePath: String = ""
    /// Strumenti sempre consentiti / sempre da confermare (letti dall'hook approve.py).
    var autoAllowTools: [String] = []
    var alwaysAskTools: [String] = []

    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".jarvis")
    static let url = dir.appendingPathComponent("config.json")
    static let keyURL = dir.appendingPathComponent("elevenlabs_key")
    static let fishKeyURL = dir.appendingPathComponent("fish_key")
    static let logDir = dir.appendingPathComponent("logs")
    static let reportsDir = dir.appendingPathComponent("reports")
    /// Mentre una risposta è in anticipo gli strumenti della sessione principale aspettano (letto da approve.py):
    /// "hold" = attendi, "cancel" = rifiuta, file assente = procedi.
    static let gateURL = dir.appendingPathComponent("anticipo")
    /// Dati personali per compilare moduli e iscrizioni (fuori dal repository, chmod 600).
    static let profileURL = dir.appendingPathComponent("profilo.txt")

    static func profile() -> String {
        ((try? String(contentsOf: profileURL, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func load() -> JarvisConfig {
        let fm = FileManager.default
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        let defaults = JarvisConfig()
        guard let data = try? Data(contentsOf: url),
              let user = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defData = try? JSONEncoder().encode(defaults),
              var merged = (try? JSONSerialization.jsonObject(with: defData)) as? [String: Any]
        else {
            if !fm.fileExists(atPath: url.path) { defaults.save() }
            return defaults
        }
        for (k, v) in user { merged[k] = v }
        guard let mData = try? JSONSerialization.data(withJSONObject: merged),
              let cfg = try? JSONDecoder().decode(JarvisConfig.self, from: mData) else { return defaults }
        return cfg
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) { try? data.write(to: JarvisConfig.url) }
    }

    /// Aggiunge voci a un elenco di config.json lasciando intatto il resto del file.
    static func aggiungi(_ voci: [String], a chiave: String, predefiniti: [String], in file: URL = url) {
        guard let data = try? Data(contentsOf: file),
              var o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        o[chiave] = Array(Set((o[chiave] as? [String] ?? predefiniti) + voci)).sorted()
        if let out = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? out.write(to: file, options: .atomic)
        }
    }

    /// Chiave ElevenLabs: variabile ELEVENLABS_API_KEY oppure file ~/.jarvis/elevenlabs_key.
    static func elevenLabsKey() -> String? {
        if let env = ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"], !env.isEmpty { return env }
        guard let raw = try? String(contentsOf: keyURL, encoding: .utf8) else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    /// Chiave fish.audio: variabile FISH_API_KEY oppure file ~/.jarvis/fish_key.
    static func fishKey() -> String? {
        if let env = ProcessInfo.processInfo.environment["FISH_API_KEY"], !env.isEmpty { return env }
        guard let raw = try? String(contentsOf: fishKeyURL, encoding: .utf8) else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    func resolvedClaudePath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [claudePath, "\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
        return candidates.first { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Registro in ~/.jarvis/logs/jarvis.log: leggibile solo dall'utente, segreti mascherati (Redact), ruotato oltre 2 MB
/// anche mentre Jarvis resta acceso (una sola copia precedente, jarvis.1.log).
enum Log {
    static let maxBytes = 2_000_000
    private static let url = JarvisConfig.logDir.appendingPathComponent("jarvis.log")
    private static var handle: FileHandle?
    private static var written = 0
    private static let queue = DispatchQueue(label: "jarvis.log")
    private static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f }()

    static func write(_ msg: String) {
        let stamp = fmt.string(from: Date())
        queue.async {
            let line = "[\(stamp)] \(Redact.clean(msg))\n"  // mascheratura fuori dal thread principale
            if handle == nil || written > maxBytes { open() }
            if let d = line.data(using: .utf8) { handle?.write(d); written += d.count }
        }
    }

    /// Apre (o riapre dopo la rotazione) il file. Solo dalla coda del registro.
    private static func open() {
        let fm = FileManager.default
        try? handle?.close()
        handle = nil
        try? fm.createDirectory(at: JarvisConfig.logDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: JarvisConfig.dir.path)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: JarvisConfig.logDir.path)
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
            let old = JarvisConfig.logDir.appendingPathComponent("jarvis.1.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: JarvisConfig.profileURL.path)
        handle = try? FileHandle(forWritingTo: url)
        written = Int((try? handle?.seekToEnd()) ?? 0)
    }
}
