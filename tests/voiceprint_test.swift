// Prova di VoicePrint con il modello vero: scripts/test_voiceprint.sh CARTELLA_CAMPIONI
// Uso: voiceprint-test CARTELLA_CAMPIONI  (wav: alice1 alice2 reed1 albert1 jarvis1 jarvis3 jarvis4)
// Lavora su una copia temporanea dell'impronta: quella vera in ~/.jarvis/voce/impronta.json non viene toccata.
import AVFoundation

var failed = 0
func check(_ ok: Bool, _ name: String) { print((ok ? "ok      " : "FALLITO ") + name); if !ok { failed += 1 } }

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
/// Legge un wav e lo passa a VoicePrint a 48 kHz in blocchi da 1024 campioni, come fa il microfono.
func feed(_ vp: VoicePrint, _ samples: [Float]) {
    let fmt48 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    let up = samples.flatMap { [$0, $0, $0] } // 16 → 48 kHz grezzo, basta per la prova
    var i = 0
    while i < up.count {
        let n = min(1024, up.count - i)
        let b = AVAudioPCMBuffer(pcmFormat: fmt48, frameCapacity: 1024)!
        b.frameLength = AVAudioFrameCount(n)
        for k in 0..<n { b.floatChannelData![0][k] = up[i + k] }
        vp.append(b); i += n
    }
}
func load(_ name: String) -> [Float] {
    let f = try! AVAudioFile(forReading: dir.appendingPathComponent(name + ".wav"), commonFormat: .pcmFormatFloat32, interleaved: false)
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try! f.read(into: b)
    return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
}
func mix(_ a: [Float], _ b: [Float], gain: Float) -> [Float] {
    let n = min(a.count, b.count)
    let ra = sqrt(a[..<n].reduce(0) { $0 + $1 * $1 }), rb = sqrt(b[..<n].reduce(0) { $0 + $1 * $1 })
    return (0..<n).map { a[$0] + b[$0] * gain * ra / max(rb, 1e-6) }
}

let backup = try? Data(contentsOf: VoicePrint.printURL)
try? FileManager.default.removeItem(at: VoicePrint.printURL)

let vp = VoicePrint(background: false)
check(vp.hasModel, "modello caricato")
check(!vp.isActive, "senza impronta il controllo è spento")

// Registrazione: "utente" = voce Alice, con silenzi in mezzo che devono essere scartati.
let silence = [Float](repeating: 0.0005, count: 16_000 * 2)
vp.startEnrollment()
feed(vp, silence + load("alice1") + silence + load("alice2") + silence + load("alice1"))
let done = DispatchSemaphore(value: 0)
var res: VoicePrint.EnrollResult?
vp.finishEnrollment { r in res = r; done.signal() }
while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
print(String(format: "registrazione: %.1f s di voce, coerenza %.2f", res!.voicedSeconds, res!.consistency))
check(res!.ok && vp.isActive, "impronta registrata")
check(VoicePrint.loadReference()?.count == 192, "impronta salvata su file")

func scoreAfter(_ samples: [Float]) -> Float {
    feed(vp, [Float](repeating: 0, count: 16_000 * 4)); feed(vp, samples)
    let t = Date(); let s = vp.score() ?? -1
    print(String(format: "   (%.0f ms)", Date().timeIntervalSince(t) * 1000), terminator: "")
    return s
}
let threshold: Float = 0.35
let alice2 = load("alice2"), reed = load("reed1"), albert = load("albert1")
let jarvis = load("jarvis1") + load("jarvis3") + load("jarvis4")
for (name, s, owner) in [("utente da sola", Array(alice2.prefix(48_000)), true),
                         ("utente: solo 'stop' di 0,6 s dopo l'eco di Jarvis", Array(jarvis.prefix(32_000)) + Array(alice2[8_000..<17_600]), true),
                         ("utente sopra Jarvis (eco a metà volume)", mix(alice2, jarvis, gain: 0.5), true),
                         ("utente sopra Jarvis (stesso volume)", mix(alice2, jarvis, gain: 1.0), true),
                         ("altra voce (Reed)", reed, false), ("altra voce (Albert)", albert, false),
                         ("voce di Jarvis dagli altoparlanti", jarvis, false),
                         ("altra voce sopra Jarvis", mix(reed, jarvis, gain: 1.0), false),
                         ("rumore", (0..<48_000).map { _ in Float.random(in: -0.05...0.05) }, false)] {
    let sc = scoreAfter(s)
    print(String(format: " %.2f ", sc), terminator: "")
    check(owner ? sc >= threshold : sc < threshold, name)
}
// Controllo periodico sull'audio mentre Jarvis parla: guarda solo gli ultimi 1,6 s.
func scoreRecent(_ samples: [Float]) -> Float {
    feed(vp, [Float](repeating: 0, count: 16_000 * 4)); feed(vp, samples)
    return vp.score(seconds: 1.6) ?? -1
}
for (name, s, owner) in [("audio: 'Jarvis' di 0,6 s alla fine dell'eco", Array(jarvis.prefix(32_000)) + Array(alice2[8_000..<17_600]), true),
                         ("audio: utente sopra Jarvis (eco a metà volume)", mix(alice2, jarvis, gain: 0.5), true),
                         ("audio: utente sopra eco ridotta dalla cancellazione", mix(alice2, jarvis, gain: 0.05), true),
                         ("audio: solo la voce di Jarvis", jarvis, false),
                         ("audio: altra voce sopra Jarvis", mix(reed, jarvis, gain: 1.0), false)] {
    let sc = scoreRecent(s)
    print(String(format: "   %.2f ", sc), terminator: "")
    check(owner ? sc >= threshold : sc < threshold, name)
}
check(VoicePrint.isEnrollCommand(TextRules.normalize("Jarvis, registra la mia voce")), "comando registra")
check(VoicePrint.isEnrollCommand(TextRules.normalize("impara la mia firma vocale")), "comando impara")
check(!VoicePrint.isEnrollCommand(TextRules.normalize("apri le note vocali")), "frase qualunque")
check(VoicePrint.isForgetCommand(TextRules.normalize("dimentica la mia voce")), "comando dimentica")
vp.forget()
check(!vp.isActive && VoicePrint.loadReference() == nil, "impronta cancellata")
if let backup { try? backup.write(to: VoicePrint.printURL) }
print(failed == 0 ? "tutte le prove passate" : "\(failed) prove fallite")
exit(failed == 0 ? 0 : 1)
