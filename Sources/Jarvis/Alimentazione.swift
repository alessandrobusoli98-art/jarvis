import AppKit
import IOKit.ps

/// Stato dello schermo e della corrente, per spegnere Jarvis quando il Mac è a batteria e va a dormire.
/// Il microfono aperto conta per macOS come attività in corso: con Jarvis acceso il Mac a schermo spento resta
/// sveglio. Notte del 17/12: schermo spento alle 00:22 al 99%, Mac sveglio fino alle 08:29, batteria al 55%.
final class Alimentazione {
    /// Tutti gli schermi spenti (inattività, ⌃⇧⏏, coperchio chiuso).
    private(set) var schermoSpento = false
    private(set) var aBatteria = Alimentazione.leggiBatteria()
    /// Schermo acceso/spento o passaggio corrente ↔ batteria.
    var onCambio: (() -> Void)?
    /// Il Mac sta per andare in stop (coperchio chiuso, menu Mela › Stop): restano pochi istanti.
    var onStop: (() -> Void)?

    private var osservatori: [NSObjectProtocol] = []
    private var sorgente: CFRunLoopSource?

    static func leggiBatteria() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let tipo = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (tipo as String) == kIOPMBatteryPowerKey
    }

    func avvia() {
        let nc = NSWorkspace.shared.notificationCenter
        osservatori = [
            nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.schermoSpento = true
                self?.onCambio?()
            },
            nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.schermoSpento = false
                self?.onCambio?()
            },
            nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.onStop?()
            },
        ]
        // La notifica di IOKit arriva anche a ogni variazione della carica: conta solo il cambio di sorgente.
        let contesto = Unmanaged.passUnretained(self).toOpaque()
        sorgente = IOPSNotificationCreateRunLoopSource({ contesto in
            guard let contesto else { return }
            let me = Unmanaged<Alimentazione>.fromOpaque(contesto).takeUnretainedValue()
            let ora = Alimentazione.leggiBatteria()
            guard ora != me.aBatteria else { return }
            me.aBatteria = ora
            me.onCambio?()
        }, contesto)?.takeRetainedValue()
        if let sorgente { CFRunLoopAddSource(CFRunLoopGetMain(), sorgente, .defaultMode) }
    }
}

/// A batteria Jarvis non tiene sveglio il Mac:
/// - schermo spento da `batteryScreenOffSeconds` → Jarvis si spegne in silenzio;
/// - stop del Mac (coperchio chiuso, menu Mela › Stop) → si spegne subito.
/// Con un turno di Claude o agenti al lavoro il microfono si chiude subito e lo spegnimento aspetta la fine del lavoro;
/// se nel frattempo lo schermo si riaccende o torna la corrente, il microfono riparte. Collegato alla corrente nulla cambia.
extension AppController {
    func wireAlimentazione() {
        guard config.batteryShutdown else { return }
        alimentazione.onCambio = { [weak self] in self?.valutaAlimentazione() }
        alimentazione.onStop = { [weak self] in self?.stopDelMac() }
        alimentazione.avvia()
    }

    private func valutaAlimentazione() {
        guard !shuttingDown else { return }
        if alimentazione.aBatteria && alimentazione.schermoSpento {
            guard energiaTimer == nil else { return }
            let attesa = max(0, config.batteryScreenOffSeconds)
            Log.write("schermo spento a batteria: Jarvis si spegne tra \(Int(attesa)) s")
            energiaTimer = Timer.scheduledTimer(withTimeInterval: attesa, repeats: false) { [weak self] _ in
                self?.energiaTimer = nil
                self?.spegniPerBatteria("schermo spento a batteria")
            }
        } else {
            if energiaTimer != nil {
                energiaTimer?.invalidate()
                energiaTimer = nil
                Log.write(alimentazione.aBatteria ? "schermo riacceso: Jarvis resta acceso" : "corrente collegata: Jarvis resta acceso")
            }
            if listener.microfonoSpento {
                do {
                    try listener.riaccendiMicrofono()
                    Log.write("microfono riacceso")
                    applyMicMode()
                } catch { Log.write("microfono non ripartito: \(error.localizedDescription)") }
            }
        }
    }

    private func stopDelMac() {
        guard !shuttingDown, alimentazione.aBatteria else { return }
        energiaTimer?.invalidate()
        energiaTimer = nil
        spegniPerBatteria("stop del Mac a batteria")
    }

    private func spegniPerBatteria(_ motivo: String) {
        guard !shuttingDown else { return }
        guard busy || crew.hasOpenWork else {
            Log.write("\(motivo): Jarvis si spegne")
            shutdown(inSilenzio: true)
            return
        }
        if !listener.microfonoSpento {
            speaker.stop()
            listener.spegniMicrofono()
            Log.write("\(motivo): microfono chiuso, lo spegnimento aspetta la fine del lavoro in corso")
        }
        energiaTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.energiaTimer = nil
            guard self.alimentazione.aBatteria, self.alimentazione.schermoSpento else { return }
            self.spegniPerBatteria(motivo)
        }
    }
}
