import AppKit
import CoreAudio

/// Sa se altre app stanno riproducendo audio (musica, video, chiamate): Core Audio dice, processo per processo,
/// chi ha l'uscita audio in funzione (macOS 14.2+). Jarvis stesso è escluso.
/// Acceso dopo 1 s di audio continuo, spento dopo 3 s di silenzio: una notifica o una pausa breve non cambiano modalità.
final class AudioAltrui {
    var onChange: ((_ playing: Bool, _ apps: [String]) -> Void)?
    /// Identificativi (bundle) o nomi di processi da non contare.
    var ignore: Set<String> = []
    /// Come `ignore`, ma solo per l'audio in uscita: se usano il microfono restano una chiamata.
    var ignoreOutput: Set<String> = []
    private(set) var playing = false
    private(set) var apps: [String] = []
    /// Un'altra app ha il microfono in uso (chiamata o videochiamata): Jarvis non deve contendere il microfono
    /// con la cancellazione dell'eco né abbassare l'audio della chiamata.
    private(set) var calling = false
    /// Chi sta usando il microfono (per il registro).
    private(set) var callApps: [String] = []
    var onCallChange: ((Bool) -> Void)?
    private var callSince: Date?
    private var callRule = RegolaChiamata()
    private var timer: Timer?
    private var since: Date?
    private var ultimoGiro: Date?
    /// Secondi dall'ultimo controllo; nil se non è attivo. Cresce solo se il timer si è fermato.
    var secondiDallUltimoGiro: TimeInterval? { ultimoGiro.map { Date().timeIntervalSince($0) } }
    private let me = ProcessInfo.processInfo.processIdentifier

    /// Processi di sistema che aprono l'uscita per suoni brevi o per la voce di sistema.
    static let system: Set<String> = ["com.apple.systemsoundserverd", "systemsoundserverd", "com.apple.CoreSpeech", "corespeechd",
                                      "com.apple.speech.speechsynthesisd", "com.apple.siri", "com.apple.accessibility.heard",
                                      "com.apple.audio.AudioComponentRegistrar", "coreaudiod", "com.apple.WindowServer",
                                      // Servizio di Core Audio che tiene il microfono aperto di continuo: non è una chiamata.
                                      // Contarlo lasciava Jarvis sordo a riposo (registro 21/12). FaceTime e le telefonate
                                      // passano da avconferenced, che resta contato.
                                      "historicalaudiod", "com.apple.historicalaudiod"]

    func start() {
        guard #available(macOS 14.2, *) else { Log.write("modalità musica non disponibile (serve macOS 14.2)"); return }
        timer?.invalidate()
        ultimoGiro = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
    }

    @available(macOS 14.2, *)
    private func tick() {
        ultimoGiro = Date()
        let all = AudioAltrui.outputProcesses().filter { $0.pid != me && !ignored($0.name) && !ignored($0.bundle) }
        let mic = AudioAltrui.inputProcesses().filter { $0.pid != me && !ignored($0.name) && !ignored($0.bundle) }
        let verdict = callRule.update(mic: Set(mic.map(\.pid)), output: Set(all.map(\.pid)), now: Date())
        for p in mic where verdict.dropped.contains(p.pid) {
            Log.write("microfono aperto da \(p.name) da \(Int(callRule.limit / 60)) minuti senza audio in uscita: non lo conto come chiamata")
        }
        let micUsers = mic.filter { verdict.calls.contains($0.pid) }
        let inCall = !micUsers.isEmpty
        if inCall { callApps = micUsers.map(\.name) }
        if inCall == calling { callSince = nil } else {
            if callSince == nil { callSince = Date() }
            if Date().timeIntervalSince(callSince!) >= (inCall ? 1.0 : 3.0) {
                callSince = nil
                calling = inCall
                onCallChange?(calling)
            }
        }
        let now = all.filter { !ignoreOutput.contains($0.name) && !ignoreOutput.contains($0.bundle) }
        let active = !now.isEmpty
        if active == playing { since = nil; if active { apps = now.map(\.name) }; return }
        if since == nil { since = Date() }
        guard Date().timeIntervalSince(since!) >= (active ? 1.0 : 3.0) else { return }
        since = nil
        playing = active
        if active { apps = now.map(\.name) }
        onChange?(playing, apps)
    }

    private func ignored(_ s: String) -> Bool { !s.isEmpty && (ignore.contains(s) || Self.system.contains(s)) }

    /// Nome dell'eseguibile per i processi senza app né bundle (i servizi di sistema): senza, l'elenco `system`
    /// non poteva riconoscerli e nel registro restava solo il pid.
    private static func executable(_ pid: pid_t) -> String {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return "pid \(pid)" }
        return URL(fileURLWithPath: String(cString: path)).lastPathComponent
    }

    struct Proc { let pid: pid_t; let bundle: String; let name: String }

    @available(macOS 14.2, *)
    static func outputProcesses() -> [Proc] { processes(running: kAudioProcessPropertyIsRunningOutput) }

    /// Processi che stanno usando il microfono.
    @available(macOS 14.2, *)
    static func inputProcesses() -> [Proc] { processes(running: kAudioProcessPropertyIsRunningInput) }

    @available(macOS 14.2, *)
    private static func processes(running selector: AudioObjectPropertySelector) -> [Proc] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        var out: [Proc] = []
        for id in ids {
            var running: UInt32 = 0
            var s = UInt32(MemoryLayout<UInt32>.size)
            var a = AudioObjectPropertyAddress(mSelector: selector,
                                               mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &s, &running) == noErr, running != 0 else { continue }
            var pid: pid_t = 0
            s = UInt32(MemoryLayout<pid_t>.size)
            a.mSelector = kAudioProcessPropertyPID
            _ = AudioObjectGetPropertyData(id, &a, 0, nil, &s, &pid)
            var bundle: Unmanaged<CFString>?
            s = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            a.mSelector = kAudioProcessPropertyBundleID
            _ = AudioObjectGetPropertyData(id, &a, 0, nil, &s, &bundle)
            let b = bundle?.takeRetainedValue() as String? ?? ""
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? (b.isEmpty ? executable(pid) : b)
            out.append(Proc(pid: pid, bundle: b, name: name))
        }
        return out
    }
}
