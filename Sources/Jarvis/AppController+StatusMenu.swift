import AppKit

/// Icona e menu nella barra dei menu.
extension AppController {
    // MARK: barra dei menu

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "○"
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Mostra/nascondi Jarvis", action: #selector(toggleHUD), keyEquivalent: "j"))
        menu.addItem(NSMenuItem(title: "Impostazioni…", action: #selector(openConfig), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Apri registro", action: #selector(openLog), keyEquivalent: "l"))
        menu.addItem(NSMenuItem(title: "Centro di controllo", action: #selector(openLastReport), keyEquivalent: "r"))
        menu.addItem(NSMenuItem(title: "Ingrandisci/ripristina centro di controllo", action: #selector(zoomControlCenter), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Ferma tutti gli agenti", action: #selector(stopAgents), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Registra la mia voce", action: #selector(enrollFromMenu), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Dimentica la mia voce", action: #selector(forgetFromMenu), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Disattiva Jarvis", action: #selector(quitFromMenu), keyEquivalent: "q"))
        let audio = NSMenuItem(title: "", action: #selector(ignoreAudioFromMenu), keyEquivalent: "")
        audio.isHidden = true
        menu.insertItem(audio, at: menu.items.count - 2)
        for item in menu.items { item.target = self }
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: menu, queue: .main) { [weak self, weak audio] _ in
            guard let self, let audio else { return }
            audio.isHidden = !self.isMusicMode
            audio.title = "Ignora l'audio di \(self.audioAltrui.apps.joined(separator: ", ")) (modalità musica)"
        }
        statusItem.menu = menu
    }

    @objc private func toggleHUD() { panel.isVisible ? panel.orderOut(nil) : panel.orderFrontRegardless() }
    @objc private func openConfig() { NSWorkspace.shared.open(JarvisConfig.url) }
    @objc private func openLog() { NSWorkspace.shared.open(JarvisConfig.logDir.appendingPathComponent("jarvis.log")) }
    @objc private func quitFromMenu() { shutdown() }
    @objc private func ignoreAudioFromMenu() { ignoreCurrentAudio() }
    @objc private func stopAgents() { crew.cancel(["tutti"]) }
    @objc private func enrollFromMenu() { if !awake { wake(command: nil) }; enrollVoice() }
    @objc private func forgetFromMenu() { forgetVoice() }
    @objc private func zoomControlCenter() { ReportWindowController.setMaximized(nil) }
    @objc func openLastReport() {
        // Con agenti al lavoro il pannello si apre comunque e li segue in tempo reale.
        ReportWindowController.show(BatchReport.latest())
    }
}
