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
    var fishVoiceId: String = "939e15c444e2444ca7ff61245fa9bf1c"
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
    var voiceThreshold: Double = 0.4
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

enum Log {
    private static let handle: FileHandle? = {
        let url = JarvisConfig.logDir.appendingPathComponent("jarvis.log")
        // Rotazione all'avvio: oltre 2 MB il registro passa a jarvis.1.log (una sola copia precedente).
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 2_000_000 {
            let old = JarvisConfig.logDir.appendingPathComponent("jarvis.1.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let h = try? FileHandle(forWritingTo: url)
        h?.seekToEndOfFile()
        return h
    }()
    private static let queue = DispatchQueue(label: "jarvis.log")
    private static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f }()

    static func write(_ msg: String) {
        let line = "[\(fmt.string(from: Date()))] \(msg)\n"
        queue.async { if let d = line.data(using: .utf8) { handle?.write(d) } }
    }
}
