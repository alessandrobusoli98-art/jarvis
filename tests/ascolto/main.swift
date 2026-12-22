import AVFoundation
import Foundation

// Prova d'integrazione del Listener vero (SpeechTranscriber + Whisper) con audio da file, in tempo reale.
// Scenario del registro del 16/12: Jarvis finisce di dire "…ne apro una nuova, o passo a un'altra?" e l'utente
// comincia "Nuova scheda" 0,3 s prima che lui taccia. Prima la prima parola andava persa ("La scheda").
// uso: test-ascolto <cartella con coda.wav, frase1.wav, frase2.wav>

enum JarvisConfig {
    static let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jarvis-prova-ascolto")
    static let logDir = dir.appendingPathComponent("logs")
}

enum Log {
    static var lines: [String] = []
    static func write(_ s: String) { DispatchQueue.main.async { lines.append(s) }; print("    · \(s)") }
}

let rate = 48_000.0
let fmt48 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!

func load(_ url: URL, gain: Float = 1) -> [Float] {
    let f = try! AVAudioFile(forReading: url)
    let src = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try! f.read(into: src)
    let conv = AVAudioConverter(from: f.processingFormat, to: fmt48)!
    let out = AVAudioPCMBuffer(pcmFormat: fmt48, frameCapacity: AVAudioFrameCount(Double(f.length) * rate / f.processingFormat.sampleRate) + 4800)!
    var done = false
    _ = conv.convert(to: out, error: nil) { _, s in
        if done { s.pointee = .endOfStream; return nil }
        done = true; s.pointee = .haveData; return src
    }
    var x = Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    // Senza silenzi in testa e in coda: l'istante d'inizio della voce lo decide lo scenario.
    if let a = x.firstIndex(where: { abs($0) > 0.01 }), let b = x.lastIndex(where: { abs($0) > 0.01 }) { x = Array(x[a...b]) }
    return x.map { $0 * gain }
}

struct Scenario {
    let name: String
    let keepLast: Double
    let whisper: Bool
}

func run(_ sc: Scenario, dir: URL, whisper: Whisper?, tail: String) -> [String] {
    print("\n▶ \(sc.name)")
    let coda = load(dir.appendingPathComponent("coda.wav"), gain: 0.08)   // eco residua della voce di Jarvis
    let frase1 = load(dir.appendingPathComponent("frase1.wav"))
    let frase2 = load(dir.appendingPathComponent("frase2.wav"))
    // Linea del tempo: 1 s di fondo, la coda di Jarvis, la prima frase che parte 0,3 s prima della fine della coda,
    // 3 s di silenzio, la seconda frase, 3 s di silenzio.
    var audio = [Float](repeating: 0, count: Int(rate))
    let endOfJarvis = audio.count + coda.count
    audio += coda
    let start1 = endOfJarvis - Int(0.3 * rate)
    audio += [Float](repeating: 0, count: max(0, start1 + frase1.count - audio.count))
    for i in frase1.indices { audio[start1 + i] += frase1[i] }
    audio += [Float](repeating: 0, count: Int(3 * rate))
    audio += frase2
    audio += [Float](repeating: 0, count: Int(3.5 * rate))
    var g = SystemRandomNumberGenerator()
    for i in audio.indices { audio[i] += Float.random(in: -0.002...0.002, using: &g) } // fondo del microfono

    let l = Listener(silenceSeconds: 1.5)
    l.whisper = sc.whisper ? whisper : nil
    var out: [String] = []
    l.onUtterance = { out.append($0); print("  ✔ frase: «\($0)»") }
    l.prepareWithoutMicrophone()
    let ready = Date()
    while l.motore == .attesa && Date().timeIntervalSince(ready) < 10 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    l.resume()

    let chunk = 1024
    var pos = 0
    var resetDone = false
    let t0 = Date()
    while pos < audio.count {
        let n = min(chunk, audio.count - pos)
        let b = AVAudioPCMBuffer(pcmFormat: fmt48, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        audio.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress! + pos, count: n) }
        l.tap(b)
        pos += n
        // Jarvis tace: come refreshIdleState in AppController+Speech.
        if !resetDone && pos >= endOfJarvis {
            resetDone = true
            l.reset(keepLast: sc.keepLast, echoTail: TextRules.words(tail))
        }
        // Tempo reale: il tap arriva ogni 21 ms.
        let due = t0.addingTimeInterval(Double(pos) / rate)
        RunLoop.main.run(until: due)
    }
    RunLoop.main.run(until: Date().addingTimeInterval(2.5))
    l.pause()
    return out
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let tail = "Quale scheda, Signore: ne apro una nuova, chiudo quella attuale o passo a un'altra?"
let attese = ["nuova scheda", "apri il sito di raise your audience e controlla il banner dei cookie"]

var whisper: Whisper?
if let w = Whisper(modelPath: "~/.jarvis/modelli/ggml-large-v3-turbo-q5_0.bin", vocabulary: Listener.vocabulary) {
    w.start()
    let t = Date()
    while !w.ready && Date().timeIntervalSince(t) < 60 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    whisper = w
}

var failed = 0
func check(_ cond: Bool, _ what: String) { print(cond ? "  ok: \(what)" : "  FALLITA: \(what)"); if !cond { failed += 1 } }

let vecchio = run(Scenario(name: "come prima: reset che butta tutto, solo Apple", keepLast: 0, whisper: false), dir: dir, whisper: whisper, tail: tail)
let nuovo = run(Scenario(name: "nuovo: tiene gli ultimi 0,8 s, solo Apple", keepLast: 0.8, whisper: false), dir: dir, whisper: whisper, tail: tail)
let completo = run(Scenario(name: "nuovo + Whisper", keepLast: 0.8, whisper: true), dir: dir, whisper: whisper, tail: tail)

func starts(_ s: [String], _ w: String) -> Bool { TextRules.words(s.first ?? "").first == w }
print("\nRisultati")
check(!starts(vecchio, "nuova"), "prima: la prima parola si perdeva (\(vecchio.first ?? "nessuna frase"))")
check(starts(nuovo, "nuova"), "nuovo: la prima frase comincia con «Nuova» (\(nuovo.first ?? "nessuna frase"))")
check(starts(completo, "nuova"), "con Whisper: la prima frase comincia con «Nuova» (\(completo.first ?? "nessuna frase"))")
check(!TextRules.words(completo.first ?? "").contains("altra"), "l'eco «un'altra» di Jarvis non entra nella frase")
check(completo.count == 2, "con Whisper: due frasi distinte, nessuna duplicata (\(completo.count))")
if completo.count == 2 {
    let w = TextRules.words(completo[1]).joined(separator: " ")
    // "cookie" la voce Alice lo legge all'italiana ("co-o-kie"): qui conta il nome inglese.
    check(w.contains("raise your audience") && w.contains("banner"), "seconda frase trascritta bene: «\(completo[1])»")
}
whisper?.stop()
RunLoop.main.run(until: Date().addingTimeInterval(0.3))
if failed > 0 { print("\(failed) prove fallite"); exit(1) }
print("Ascolto: tutte le prove superate")
