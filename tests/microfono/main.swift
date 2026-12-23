import AppKit
import AVFoundation

// Guasto del 22/12 riprodotto senza aprire il microfono: un tap rifiutato da AVFAudio dentro un Timer.
// Prima: l'eccezione Objective-C attraversa il timer, AppKit la assorbe e il timer non scatta mai più.
// Ora: collegaTap restituisce un errore, il timer continua e il Listener vero riprova da solo.

enum JarvisConfig {
    static let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jarvis-prova-microfono")
    static let logDir = dir.appendingPathComponent("logs")
}
enum Log { static func write(_ s: String) { print("    · \(s)") } }

var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  ok: \(what)" : "  FALLITA: \(what)"); if !ok { failed += 1 } }

// Un nodo che ha già un tap: il secondo viene rifiutato con la stessa eccezione com.apple.coreaudio.avfaudio.
let engine = AVAudioEngine()
let node = AVAudioMixerNode()
engine.attach(node)
let formato = node.outputFormat(forBus: 0)
node.installTap(onBus: 0, bufferSize: 1024, format: formato) { _, _ in }

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

var giriPrima = 0
Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
    giriPrima += 1
    if giriPrima == 3 { node.installTap(onBus: 0, bufferSize: 1024, format: formato) { _, _ in } }
}

let listener = Listener(silenceSeconds: 1.5)
var avvii = 0
listener.avvioDiProva = {
    avvii += 1
    if avvii <= 2 { try Listener.collegaTap(node, format: formato, hardware: nil) { _, _ in } }
}
var giriOra = 0
var fermoAlPrimoColpo = false
Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
    giriOra += 1
    if giriOra == 3 {
        listener.reconfigure(echoCancellation: true, ducking: .min)
        fermoAlPrimoColpo = !listener.microfonoAttivo
    }
}

DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
    print("Prima: il timer si ferma dopo \(giriPrima) giri. Ora: \(giriOra) giri.")
    check(giriPrima == 3, "guasto riprodotto: l'eccezione uccide il timer")
    check(giriOra > 20, "con la correzione il timer continua")
    check(fermoAlPrimoColpo, "il primo avvio è fallito davvero")
    check(avvii == 3 && listener.microfonoAttivo, "il microfono riparte da solo al terzo avvio (\(avvii))")
    listener.spegniMicrofono()
    listener.riavviaMicrofono()
    check(avvii == 3 && !listener.microfonoAttivo, "microfono spento apposta: nessun riavvio")
    if failed > 0 { print("\(failed) prove fallite"); exit(1) }
    print("Microfono: tutte le prove superate")
    exit(0)
}
app.run()
