import AppKit
import ScreenCaptureKit
import FreefallClient
import FreefallCore

/// Le mani di Jarvis sullo schermo, costruite sui componenti di Freefall (MIT, github.com/walidboulanouar/freefall):
/// `Executor` (clic, testo e tasti, in background via accessibilità o con il mouse vero), `ElementReader` (tabella
/// numerata dei controlli dell'app), `UserInputTap` (Esc due volte = ferma tutto) e il cursore compagno.
/// Il cervello resta Claude: questi strumenti arrivano a `claude -p` come server MCP (SchermoMCP).
///
/// Tutto il lavoro sullo schermo passa da una coda seriale: due richieste non si accavallano mai.
final class Schermo {
    struct Risposta {
        var testo: String
        var jpeg: Data?
        var errore = false
    }

    /// Una fotografia dello schermo con la tabella degli elementi letta nello stesso momento.
    struct Vista {
        let mapping: Mapping
        let app: NSRunningApplication?
        let elementi: [ElementEntry<AXNode>]
        let troncata: Bool
        let jpeg: Data
        /// Solo le finestre dell'app, anche se coperte da quelle dell'utente (modo «dietro»).
        var dietro = false
    }

    /// Conferma a voce (AppController.enqueueApproval): frase dopo "devo …", agente (vuoto = Jarvis), esito.
    var chiediConferma: ((_ azione: String, _ agente: String, _ done: @escaping (Bool, String) -> Void) -> Void)?
    /// Esc premuto due volte, o il tasto di stop sul cursore compagno.
    var onFermaTutto: (() -> Void)?

    private let clock = SessionClock()
    private let coda = DispatchQueue(label: "com.raiseyouraudience.jarvis.schermo", qos: .userInitiated)
    private lazy var executor = Executor(mode: .background, clock: clock)
    private var ultima: Vista?                 // solo sulla coda
    private let lock = NSLock()
    private var _generazione = 0               // cresce a ogni stop: le azioni in corso la confrontano
    private var _modoMouse = false
    private var _occupato = false
    private var tap: UserInputTap?             // solo sul main
    private var overlay: OverlayController?    // solo sul main
    private var nascondiOverlay: Timer?
    private var _ultimoScorrimento: (dy: Int, quando: Date)?  // sotto `lock`: lo legge anche il main

    private var generazione: Int { lock.lock(); defer { lock.unlock() }; return _generazione }
    private func stato(mouse: Bool? = nil, occupato: Bool? = nil) {
        lock.lock()
        if let mouse { _modoMouse = mouse }
        if let occupato { _occupato = occupato }
        lock.unlock()
    }
    private var modoMouse: Bool { lock.lock(); defer { lock.unlock() }; return _modoMouse }
    private var occupato: Bool { lock.lock(); defer { lock.unlock() }; return _occupato }
    private var ultimoScorrimento: (dy: Int, quando: Date)? {
        get { lock.lock(); defer { lock.unlock() }; return _ultimoScorrimento }
        set { lock.lock(); _ultimoScorrimento = newValue; lock.unlock() }
    }

    static let mio = ProcessInfo.processInfo.processIdentifier

    // MARK: permessi

    /// Nil se i permessi ci sono; altrimenti la spiegazione per Claude (e apre la pagina delle Impostazioni giusta).
    static func permessiMancanti(schermo: Bool) -> String? {
        if !AXIsProcessTrusted() {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            apriImpostazioni("Privacy_Accessibility")
            return "Jarvis non ha ancora il permesso Accessibilità: ho aperto Impostazioni di Sistema › Privacy e sicurezza › "
                + "Accessibilità. Dì all'utente di attivare Jarvis lì; poi riprova."
        }
        if schermo && !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
            apriImpostazioni("Privacy_ScreenCapture")
            return "Jarvis non ha ancora il permesso Registrazione schermo: ho aperto Impostazioni di Sistema › Privacy e "
                + "sicurezza › Registrazione schermo e audio di sistema. Dì all'utente di attivare Jarvis lì e di riavviarlo "
                + "(macOS applica il permesso solo a un nuovo avvio)."
        }
        return nil
    }

    private static func apriImpostazioni(_ pagina: String) {
        DispatchQueue.main.async {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pagina)") { NSWorkspace.shared.open(url) }
        }
    }

    // MARK: Esc due volte

    /// Ascolto della tastiera e del mouse (solo lettura, non blocca nulla). Va avviato sul main, a permessi concessi.
    private func avviaAscolto() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        let t = UserInputTap(clock: clock)
        t.agentBusy = { [weak self] in self?.occupato ?? false }
        t.onDecision = { [weak self] decision, _ in
            guard let self else { return }
            switch decision {
            case .killAll:
                Log.write("schermo: Esc due volte → fermo tutto")
                self.ferma()
                self.onFermaTutto?()
            case .interrupt:
                // Con il mouse vero l'utente che tocca mouse o tastiera si riprende il controllo.
                // In sfondo Jarvis lavora dentro l'app senza toccare il puntatore: l'utente può continuare.
                if self.modoMouse && self.occupato {
                    Log.write("schermo: l'utente ha preso il controllo → mi fermo")
                    self.ferma()
                }
            case .ignore: break
            }
        }
        if t.start() { tap = t } else { Log.write("schermo: ascolto di Esc non disponibile: \(t.error ?? "?")") }
    }

    /// Ferma le azioni in corso o in attesa (le richieste nuove ripartono normalmente).
    func ferma() {
        lock.lock(); _generazione += 1; lock.unlock()
        coda.async { [weak self] in self?.executor.releaseAll() }
        DispatchQueue.main.async { [weak self] in self?.overlay?.model.set(state: .idle); self?.chiudiOverlayFra(0.5) }
    }

    // MARK: guarda

    func guarda(app: String?, dietro: Bool = false, completion: @escaping (Risposta) -> Void) {
        DispatchQueue.main.async { self.avviaAscolto() }
        coda.async { [self] in
            let r: Risposta
            if let p = Self.permessiMancanti(schermo: true) {
                r = Risposta(testo: p, errore: true)
            } else {
                do {
                    if dietro, let app { try avviaDietro(app) }
                    let v = try fotografa(app: app, dietro: dietro)
                    ultima = v
                    r = Risposta(testo: Self.descrivi(v), jpeg: v.jpeg)
                } catch {
                    r = Risposta(testo: "\(error)", errore: true)
                }
            }
            DispatchQueue.main.async { completion(r) }
        }
    }

    struct Errore: Error, CustomStringConvertible { let description: String }

    private func fotografa(app nome: String?, dietro richiesto: Bool = false) throws -> Vista {
        let app = try Self.appBersaglio(nome)
        let dietro = richiesto && app != nil
        let display = Self.display(per: app?.processIdentifier)
        let geo = Self.geometria(display)
        let (w, h) = Mapping.frameSize(widthPt: geo.widthPt, heightPt: geo.heightPt, scale: geo.scale, maxEdge: 1280)
        let img = try Self.attendi {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let d = content.displays.first(where: { $0.displayID == display }) ?? content.displays.first else {
                throw Errore(description: "Nessuno schermo da fotografare.")
            }
            let filtro: SCContentFilter
            if dietro, let pid = app?.processIdentifier {
                // Solo le finestre dell'app (menu, fogli e popover compresi): quelle dell'utente sopra non coprono nulla.
                let sue = content.windows.filter { $0.owningApplication?.processID == pid && $0.frame.width > 1 && $0.frame.height > 1 }
                guard !sue.isEmpty else {
                    throw Errore(description: "«\(app?.localizedName ?? nome ?? "?")» non ha finestre su questa Scrivania. "
                        + "Aprine una con agisci: open \"indirizzo o app\" (modo dietro), poi guarda di nuovo.")
                }
                filtro = SCContentFilter(display: d, including: sue)
            } else {
                // Le finestre di Jarvis (reattore, cursore compagno) non finiscono nell'immagine.
                let noi = content.applications.filter { $0.processID == Self.mio }
                filtro = SCContentFilter(display: d, excludingApplications: noi, exceptingWindows: [])
            }
            let conf = SCStreamConfiguration()
            conf.width = w
            conf.height = h
            conf.showsCursor = !dietro  // dietro: il puntatore è dell'utente, non di questa app
            return try await SCScreenshotManager.captureImage(contentFilter: filtro, configuration: conf)
        }
        guard let jpeg = NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
            throw Errore(description: "Immagine dello schermo non codificabile.")
        }
        let mapping = Mapping(shotW: img.width, shotH: img.height, display: geo)
        let (elementi, troncata) = app.map { ElementReader.table(of: $0, mapping: mapping, limit: 120) } ?? ([], false)
        return Vista(mapping: mapping, app: app, elementi: elementi, troncata: troncata, jpeg: jpeg, dietro: dietro)
    }

    /// L'app nominata (nome o bundle id), altrimenti quella in primo piano; mai Jarvis.
    static func appBersaglio(_ nome: String?) throws -> NSRunningApplication? {
        if let nome, !nome.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let a = Apps.find(nome.trimmingCharacters(in: .whitespaces)) else {
                throw Errore(description: "L'app «\(nome)» non è aperta. Aprila con agisci: open \"\(nome)\", poi guarda di nuovo.")
            }
            return a
        }
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != mio { return f }
        // Jarvis in primo piano (finestra del resoconto): l'app della prima finestra normale sotto.
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in info where (w[kCGWindowLayer as String] as? Int) == 0 {
            if let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != mio, let a = NSRunningApplication(processIdentifier: pid) { return a }
        }
        return nil
    }

    /// Lo schermo con la finestra principale dell'app; altrimenti quello col puntatore.
    static func display(per pid: pid_t?) -> CGDirectDisplayID {
        var punto: CGPoint?
        if let pid, let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for w in info where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
                if let b = w[kCGWindowBounds as String] as? [String: CGFloat] {
                    punto = CGPoint(x: (b["X"] ?? 0) + (b["Width"] ?? 0) / 2, y: (b["Y"] ?? 0) + (b["Height"] ?? 0) / 2)
                    break
                }
            }
        }
        var id: CGDirectDisplayID = 0
        var n: UInt32 = 0
        CGGetDisplaysWithPoint(punto ?? puntatore, 1, &id, &n)
        return n > 0 ? id : CGMainDisplayID()
    }

    static var puntatore: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    static func geometria(_ id: CGDirectDisplayID) -> DisplayGeometry {
        let b = CGDisplayBounds(id)
        let px = CGDisplayCopyDisplayMode(id).map { Double($0.pixelWidth) } ?? Double(CGDisplayPixelsWide(id))
        let scale = b.width > 0 ? max(1, px / Double(b.width)) : 2
        return DisplayGeometry(id: id, x: Double(b.minX), y: Double(b.minY), widthPt: Double(b.width), heightPt: Double(b.height), scale: scale)
    }

    /// Esegue un'operazione asincrona dalla coda seriale, aspettandone l'esito.
    private static func attendi<T>(_ op: @escaping () async throws -> T) throws -> T {
        let sem = DispatchSemaphore(value: 0)
        var esito: Result<T, Error>?
        Task.detached {
            do { esito = .success(try await op()) } catch { esito = .failure(error) }
            sem.signal()
        }
        if sem.wait(timeout: .now() + 10) == .timedOut { throw Errore(description: "Fotografia dello schermo scaduta.") }
        return try esito!.get()
    }

    // MARK: dietro le finestre dell'utente

    /// Se l'app non è aperta la avvia senza portarla davanti, e aspetta (fino a 8 s) una sua finestra.
    private func avviaDietro(_ nome: String) throws {
        if Apps.find(nome) != nil { return }
        guard let url = Self.urlApp(nome) else {
            throw Errore(description: "Non trovo l'app «\(nome)» tra quelle installate.")
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        let sem = DispatchSemaphore(value: 0)
        var errore: Error?
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, e in errore = e; sem.signal() }
        _ = sem.wait(timeout: .now() + 8)
        if let errore { throw Errore(description: "«\(nome)» non si avvia: \(errore.localizedDescription)") }
        for _ in 0..<40 {
            if let a = Apps.find(nome), Self.haFinestre(a.processIdentifier) { break }
            usleep(200_000)
        }
        Log.write("schermo: avviata dietro «\(nome)»")
    }

    static func haFinestre(_ pid: pid_t) -> Bool {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.contains { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    }

    /// Bundle id o nome dell'app (cartelle Applicazioni di sistema e utente).
    static func urlApp(_ nome: String) -> URL? {
        let ws = NSWorkspace.shared
        if let u = ws.urlForApplication(withBundleIdentifier: nome) { return u }
        let q = nome.lowercased().replacingOccurrences(of: ".app", with: "")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "\(home)/Applications"] {
            let voci = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
            if let v = voci.first(where: { $0.lowercased() == q + ".app" }) { return URL(fileURLWithPath: dir).appendingPathComponent(v) }
        }
        return nil
    }

    /// `open` nel modo dietro: un indirizzo si apre nell'app bersaglio, un'app si avvia; nessuna delle due viene davanti.
    /// Restituisce un errore o nil.
    static func apriDietro(_ nome: String, app: NSRunningApplication) -> String? {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        let sem = DispatchSemaphore(value: 0)
        var fallito: Error?
        let url: URL?
        do { url = try OpenTarget.linkURL(nome) } catch { return "indirizzo non valido o non consentito: \(error)" }
        if let url {
            guard let appURL = app.bundleURL else { return "app bersaglio senza percorso" }
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: cfg) { _, e in fallito = e; sem.signal() }
        } else if let appURL = urlApp(nome) {
            NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { _, e in fallito = e; sem.signal() }
        } else {
            return "non trovo «\(nome)»: nel modo dietro open accetta un indirizzo web o il nome di un'app"
        }
        if sem.wait(timeout: .now() + 8) == .timedOut { return "apertura scaduta" }
        return fallito.map { "apertura non riuscita: \($0.localizedDescription)" }
    }

    // MARK: descrizione per Claude

    static func nome(_ i: AXElementInfo) -> String {
        let candidati = [i.title, i.label, i.help, i.placeholder.map { "segnaposto «\($0)»" }]
        if let s = candidati.compactMap({ $0 }).first(where: { !$0.isEmpty }) { return s }
        return i.ancestor.map { "dentro «\($0)»" } ?? ""
    }

    static func descrivi(_ v: Vista) -> String {
        let m = v.mapping
        let app = v.app.map { "\($0.localizedName ?? "?") (\($0.bundleIdentifier ?? "?"))" } ?? "nessuna"
        var out = (v.dietro
            ? "App: \(app), DIETRO le finestre dell'utente: l'immagine mostra solo le finestre di questa app."
            : "App in primo piano: \(app).")
            + " Immagine \(m.shotW)×\(m.shotH) px: le coordinate dei comandi sono in questi pixel."
        if !v.dietro, let p = m.toShot(Double(puntatore.x), Double(puntatore.y)) { out += " Puntatore dell'utente @\(p.x),\(p.y)." }
        if v.elementi.isEmpty {
            out += "\nNessun elemento leggibile con l'accessibilità: agisci con le coordinate dell'immagine."
            return out
        }
        out += "\nElementi dell'app (usa press #N, type #N \"testo\", focus #N; @ = centro):"
        for e in v.elementi {
            let i = e.info
            var r = "\n#\(i.n ?? 0) \(i.role.hasPrefix("AX") ? String(i.role.dropFirst(2)) : i.role)"
            let n = nome(i)
            if !n.isEmpty { r += " «\(SicurezzaSchermo.corto(n, 60))»" }
            if let val = i.value, !val.isEmpty { r += " = «\(SicurezzaSchermo.corto(val, 60))»" }
            r += " @\(i.x + i.w / 2),\(i.y + i.h / 2)"
            if i.enabled == false { r += " (disattivato)" }
            if let l = i.layer { r += " [\(SicurezzaSchermo.corto(l, 30))]" }
            out += r
        }
        if v.troncata { out += "\n(tabella troncata: gli elementi meno importanti sono stati omessi)" }
        return out
    }

    // MARK: agisci

    func agisci(comandi: String, app: String?, mouse: Bool, dietro: Bool = false, guardaDopo: Bool, agente: String,
                completion: @escaping (Risposta) -> Void) {
        DispatchQueue.main.async { self.avviaAscolto() }
        let gen = generazione
        coda.async { [self] in
            let r = esegui(comandi: comandi, app: app, mouse: mouse, dietro: dietro, guardaDopo: guardaDopo, agente: agente, gen: gen)
            DispatchQueue.main.async { completion(r) }
        }
    }

    private func esegui(comandi: String, app: String?, mouse: Bool, dietro richiesto: Bool, guardaDopo: Bool, agente: String,
                        gen: Int) -> Risposta {
        if let p = Self.permessiMancanti(schermo: true) { return Risposta(testo: p, errore: true) }
        let dietro = richiesto && !mouse
        if richiesto && mouse {
            return Risposta(testo: "Il modo mouse usa il puntatore vero e non può agire dietro le finestre dell'utente: usa "
                + "modo dietro, oppure chiedi all'utente di portare la finestra davanti.", errore: true)
        }
        if dietro && app == nil {
            return Risposta(testo: "Il modo dietro vuole il parametro app (per esempio \"Google Chrome\").", errore: true)
        }
        var vista: Vista
        do {
            if dietro, let app { try avviaDietro(app) }
            if let v = ultima, v.dietro == dietro,
               app == nil || v.app.map({ Apps.find(app!)?.processIdentifier == $0.processIdentifier }) == true {
                vista = v
            } else {
                vista = try fotografa(app: app, dietro: dietro)
                ultima = vista
            }
        } catch { return Risposta(testo: "\(error)", errore: true) }

        executor.mode = mouse ? .drive : .background
        executor.targetApp = vista.app?.bundleIdentifier ?? vista.app?.localizedName
        executor.restrictClicksToTarget = false  // tutto lo schermo è condiviso: si può agire su qualunque finestra
        stato(mouse: mouse, occupato: true)
        mostraOverlay()
        defer {
            stato(occupato: false)
            DispatchQueue.main.async { self.chiudiOverlayFra(2.5) }
        }

        var parser = LineParser(width: vista.mapping.shotW, height: vista.mapping.shotH)
        let righe = parser.feed(comandi + "\n") + parser.flush()
        guard !righe.isEmpty else {
            return Risposta(testo: "Nessun comando riconosciuto. Una riga per comando, per esempio: press #3, click 640 360, "
                + "type \"testo\", press cmd+t, scroll 640 400 0 360, open \"Safari\".", errore: true)
        }
        var log: [String] = []
        var errore = false
        for riga in righe {
            if generazione != gen {
                log.append("fermato dall'utente (Esc due volte o ha preso il controllo): nessun altro comando eseguito")
                errore = true
                break
            }
            guard let cmd = riga.command else {
                if case .rejected(let why) = riga.result { log.append("\(riga.raw) → rifiutato: \(why)") }
                errore = true
                break
            }
            let elemento = cmd.element.flatMap { n in vista.elementi.first { $0.info.n == n } }
            if cmd.element != nil && elemento == nil {
                log.append("\(riga.raw) → nessun elemento #\(cmd.element!) nell'ultima tabella: guarda di nuovo")
                errore = true
                break
            }
            if let azione = rischio(cmd, vista: vista, elemento: elemento) {
                Log.write("schermo: chiedo conferma per «\(azione)»")
                let (ok, motivo) = conferma(azione, agente: agente)
                if !ok {
                    log.append("\(riga.raw) → NON eseguito: \(motivo). Non riprovare la stessa azione per altre vie.")
                    errore = true
                    break
                }
                if generazione != gen { log.append("fermato dall'utente"); errore = true; break }
            }
            let punto = puntoGlobale(cmd, vista: vista, elemento: elemento)
            mostra(punto, clic: ["click", "double", "press", "drag"].contains(cmd.verb) && punto != nil)
            let out: ExecOutcome
            if let e = elemento {
                out = executor.executeElement(cmd, node: e.ref, expected: e.snapshot, mapping: vista.mapping)
            } else if case .open(let nome) = cmd, dietro, let bersaglio = vista.app {
                // Dietro: apre l'indirizzo nell'app bersaglio (o l'app stessa) senza portarla davanti.
                if let err = Self.apriDietro(nome, app: bersaglio) {
                    out = ExecOutcome(ok: false, error: err, via: "none")
                } else {
                    out = ExecOutcome(ok: true, via: "open-dietro")
                    usleep(900_000)
                    if let v = try? fotografa(app: app, dietro: true) { vista = v; ultima = v }
                }
            } else if case .open = cmd {
                // Freefall limita `open` all'app bersaglio (la sua modalità privata). Jarvis condivide tutto lo
                // schermo: apre qualunque app o cartella e la porta davanti, come `open -a`.
                let prima = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let (bersaglio, modo) = (executor.targetApp, executor.mode)
                executor.targetApp = nil
                executor.mode = .drive
                out = executor.execute(cmd, mapping: vista.mapping)
                executor.targetApp = bersaglio
                executor.mode = modo
                if out.ok {
                    // L'app nuova arriva davanti: i comandi seguenti agiscono su di lei.
                    for _ in 0..<15 where NSWorkspace.shared.frontmostApplication?.processIdentifier == prima { usleep(200_000) }
                    usleep(400_000)
                    if let v = try? fotografa(app: nil) {
                        vista = v
                        ultima = v
                        executor.targetApp = v.app?.bundleIdentifier ?? v.app?.localizedName
                    }
                }
            } else {
                out = executor.execute(cmd, mapping: vista.mapping)
            }
            if case .scroll(_, _, _, let dy) = cmd, out.ok { ultimoScorrimento = (dy, Date()) }
            log.append("\(riga.raw) → " + (out.ok ? "ok (\(out.via))" : "errore: \(out.error ?? "sconosciuto")"))
            Log.write("schermo: \(riga.raw) → \(out.ok ? out.via : out.error ?? "errore")")
            if !out.ok { errore = true; break }
            usleep(60_000)
        }
        if generazione != gen { executor.releaseAll() }

        var testo = log.joined(separator: "\n")
        var jpeg: Data?
        if guardaDopo && generazione == gen {
            usleep(450_000)  // l'app reagisce: menu che si aprono, pagine che cambiano
            // Senza un'app indicata si rilegge quella in primo piano: dopo `open "…"` è la nuova.
            if let v = try? fotografa(app: app, dietro: dietro) {
                ultima = v
                testo += "\n\nDopo:\n" + Self.descrivi(v)
                jpeg = v.jpeg
            }
        } else {
            ultima = nil  // la tabella non vale più: il prossimo comando fotografa di nuovo
        }
        return Risposta(testo: testo, jpeg: jpeg, errore: errore)
    }

    /// Aspetta il sì o il no a voce (sulla coda: le altre azioni restano in fila).
    private func conferma(_ azione: String, agente: String) -> (Bool, String) {
        guard let chiedi = chiediConferma else { return (false, "conferma a voce non disponibile") }
        let sem = DispatchSemaphore(value: 0)
        var esito = (false, "nessuna risposta")
        DispatchQueue.main.async {
            chiedi(azione, agente) { ok, motivo in esito = (ok, motivo); sem.signal() }
        }
        stato(occupato: false)  // mentre l'utente risponde può toccare mouse e tastiera
        _ = sem.wait(timeout: .now() + 590)
        stato(occupato: true)
        return esito
    }

    private func puntoGlobale(_ cmd: Command, vista: Vista, elemento: ElementEntry<AXNode>?) -> CGPoint? {
        if let e = elemento, let c = e.snapshot.center { return CGPoint(x: c.x, y: c.y) }
        guard let p = cmd.point else { return nil }
        let g = vista.mapping.toGlobal(Double(p.x), Double(p.y))
        return CGPoint(x: g.x, y: g.y)
    }

    // MARK: sicurezza

    /// La frase per la conferma a voce (dopo "devo …"), oppure nil se l'azione parte senza domande.
    private func rischio(_ cmd: Command, vista: Vista, elemento: ElementEntry<AXNode>?) -> String? {
        let sviluppo = SicurezzaSchermo.sviluppo(bundle: vista.app?.bundleIdentifier, app: vista.app?.localizedName,
                                                 titolo: vista.app.flatMap { Self.titoloFinestra(pid: $0.processIdentifier) })
        return SicurezzaSchermo.filtra(rischioGrezzo(cmd, vista: vista, elemento: elemento), sviluppo: sviluppo)
    }

    /// Titolo della finestra in primo piano dell'app (per riconoscere le pagine di sviluppo nel browser).
    static func titoloFinestra(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success, let w else { return nil }
        var t: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success else { return nil }
        return t as? String
    }

    private func rischioGrezzo(_ cmd: Command, vista: Vista, elemento: ElementEntry<AXNode>?) -> String? {
        let appNome = vista.app?.localizedName
        // App dove nessun tasto è irreversibile: «Elimina» e «Cancella tutto» della Calcolatrice tolgono una cifra.
        if let id = vista.app?.bundleIdentifier, Self.senzaRischi.contains(id) { return nil }
        switch cmd {
        case .press(let keys):
            if let c = SicurezzaSchermo.combinazione(keys) { return c + (appNome.map { " in \($0)" } ?? "") }
            // Invio e Spazio premono ciò che ha il fuoco.
            if keys == ["return"] || keys == ["space"], let f = focalizzato(vista) {
                return SicurezzaSchermo.premere(nome: Self.testo(di: f), dialogo: nil, app: appNome)
            }
            return nil
        case .pressElement:
            guard let e = elemento, !AXNode.textRoles.contains(e.info.role) else { return nil }
            return SicurezzaSchermo.premere(nome: Self.nomeRischio(e.info), dialogo: e.info.dialog, app: appNome)
        case .click(_, _, let button, _) where button == .left:
            return rischioPunto(cmd, vista: vista, app: appNome)
        case .double:
            return rischioPunto(cmd, vista: vista, app: appNome)
        case .type(let t):
            let f = focalizzato(vista)
            return SicurezzaSchermo.scrivere(testo: t, campoPassword: f?.isSecure ?? false, areaDiTesto: f?.role == "AXTextArea",
                                             nomeCampo: f.map(Self.testo(di:)) ?? "", app: appNome)
        case .typeElement(_, let t):
            guard let e = elemento else { return nil }
            return SicurezzaSchermo.scrivere(testo: t, campoPassword: e.ref.isSecure, areaDiTesto: e.info.role == "AXTextArea",
                                             nomeCampo: Self.nome(e.info), app: appNome)
        default:
            return nil
        }
    }

    static let senzaRischi: Set<String> = ["com.apple.calculator"]

    private func rischioPunto(_ cmd: Command, vista: Vista, app appNome: String?) -> String? {
        guard let p = cmd.point else { return nil }
        // Prima la tabella (ha anche il testo del dialogo); l'elemento più piccolo che contiene il punto.
        let dentro = vista.elementi.filter { e in
            let i = e.info
            return p.x >= i.x && p.x <= i.x + i.w && p.y >= i.y && p.y <= i.y + i.h
        }.min { $0.info.w * $0.info.h < $1.info.w * $1.info.h }
        if let e = dentro {
            if AXNode.textRoles.contains(e.info.role) { return nil }
            return SicurezzaSchermo.premere(nome: Self.nomeRischio(e.info), dialogo: e.info.dialog, app: appNome)
        }
        // Altrimenti chi risponde lì, via accessibilità.
        let g = vista.mapping.toGlobal(Double(p.x), Double(p.y))
        let gp = CGPoint(x: g.x, y: g.y)
        guard let pid = Apps.pidAt(gp, excluding: [Self.mio]) ?? vista.app?.processIdentifier,
              let nodo = AXNode.application(pid: pid).elementOrDeepest(at: gp) else { return nil }
        if nodo.isText { return nil }
        let nomeApp = NSRunningApplication(processIdentifier: pid)?.localizedName ?? appNome
        return SicurezzaSchermo.premere(nome: Self.testo(di: nodo), dialogo: nil, app: nomeApp)
    }

    private func focalizzato(_ vista: Vista) -> AXNode? {
        guard let pid = vista.app?.processIdentifier else { return nil }
        return AXNode.application(pid: pid).focused
    }

    /// Il nome di un elemento della tabella per le regole: mai il valore di un campo di testo.
    static func nomeRischio(_ i: AXElementInfo) -> String {
        let proprio = [i.title, i.label, i.help].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        if !proprio.isEmpty { return proprio }
        if ["AXButton", "AXLink", "AXMenuItem", "AXStaticText"].contains(i.role), let v = i.value, !v.isEmpty { return v }
        return i.ancestor ?? ""
    }

    /// Il testo di un elemento colpito: il suo nome, oppure quello del pulsante o link che lo contiene,
    /// oppure le scritte dentro (pulsanti delle pagine web, fatti di testo).
    static func testo(di nodo: AXNode) -> String {
        func proprio(_ n: AXNode) -> String {
            let v = n.role == "AXStaticText" ? (n.value ?? "") : ""
            return [n.title, n.label, n.string(kAXHelpAttribute) ?? "", v].first { !$0.isEmpty } ?? ""
        }
        var n: AXNode? = nodo
        var bersaglio = nodo
        for _ in 0..<4 {
            guard let x = n else { break }
            if x.isPressable { bersaglio = x; break }
            n = x.parent
        }
        let s = proprio(bersaglio)
        if !s.isEmpty { return s }
        var scritte: [String] = []
        var pila = bersaglio.children
        var visti = 0
        while let c = pila.popLast(), visti < 40, scritte.count < 4 {
            visti += 1
            let t = proprio(c)
            if !t.isEmpty { scritte.append(t) }
            pila.append(contentsOf: c.children.reversed())
        }
        return scritte.joined(separator: " ")
    }

    // MARK: cursore compagno

    private func mostraOverlay() {
        DispatchQueue.main.async { [self] in
            nascondiOverlay?.invalidate()
            if overlay == nil {
                let o = OverlayController()
                o.model.onStop = { [weak self] in
                    Log.write("schermo: stop dal cursore compagno")
                    self?.ferma()
                    self?.onFermaTutto?()
                }
                overlay = o
            }
            overlay?.model.followPointer = false
            overlay?.model.set(state: .working, text: "Jarvis · Esc Esc per fermare")
            overlay?.show()
        }
    }

    private func mostra(_ punto: CGPoint?, clic: Bool) {
        guard let punto else { return }
        DispatchQueue.main.async { [weak self] in
            guard let m = self?.overlay?.model else { return }
            if clic { m.fly(to: punto) { m.clickRipple(at: punto) } } else { m.fly(to: punto) }
        }
    }

    private func chiudiOverlayFra(_ secondi: Double) {
        nascondiOverlay?.invalidate()
        nascondiOverlay = Timer.scheduledTimer(withTimeInterval: secondi, repeats: false) { [weak self] _ in
            guard let self, !self.occupato else { return }
            self.chiudiOverlay()
        }
    }

    /// Nasconde e distrugge il cursore compagno. Solo hide() non basta: OverlayController resta in ascolto dei cambi
    /// di schermo (display spento/riacceso, TV collegata) e a ogni cambio ricrea i pannelli in primo piano, senza
    /// animazione: il puntatore riappariva fermo e restava lì per tutta la sessione. Il prossimo agisci ne crea uno nuovo.
    private func chiudiOverlay() {
        guard let o = overlay else { return }
        o.model.set(state: .idle)
        o.hide()
        overlay = nil
    }

    // MARK: comandi istantanei

    /// Si può eseguire subito? (sul main, in pochi millisecondi). "ancora" vale solo dopo uno scorrimento recente,
    /// "apri X" solo se X è un'app o una cartella di questo Mac: altrimenti la frase va a Claude.
    func eseguibile(_ a: Istantanei.Azione) -> Bool {
        switch a {
        case .ripeti:
            return ultimoScorrimento.map { Date().timeIntervalSince($0.quando) < Istantanei.finestraRipetizione } ?? false
        case .apri(let nome):
            return Executor(mode: .dryRun).resolveOpen(nome) != nil
        case .tasti(let combo):
            return Keys.parseCombo(combo) != nil
        default:
            return true
        }
    }

    /// Esegue un comando istantaneo con mouse e tastiera veri sull'app in primo piano (l'utente la sta guardando).
    func istantaneo(_ a: Istantanei.Azione, completion: @escaping (Bool, String?) -> Void) {
        let gen = generazione
        coda.async { [self] in
            let esito = eseguiIstantaneo(a, gen: gen)
            DispatchQueue.main.async { completion(esito.0, esito.1) }
        }
    }

    private func eseguiIstantaneo(_ a: Istantanei.Azione, gen: Int) -> (Bool, String?) {
        if let p = Self.permessiMancanti(schermo: false) { return (false, p) }
        DispatchQueue.main.async { self.avviaAscolto() }
        let pointer = Self.puntatore
        let app = try? Self.appBersaglio(nil)
        let display = Self.display(per: nil)
        let geo = Self.geometria(display)
        // Coordinate dei comandi = punti dello schermo, a partire dall'angolo del display.
        let m = Mapping(shotW: Int(geo.widthPt), shotH: Int(geo.heightPt), display: geo)
        func locale(_ p: CGPoint) -> (Int, Int) { (Int((Double(p.x) - geo.x).rounded()), Int((Double(p.y) - geo.y).rounded())) }
        executor.mode = .drive
        executor.targetApp = nil
        executor.restrictClicksToTarget = false

        // Dove scorrere: sotto il puntatore se è sopra l'app in primo piano, altrimenti al centro della sua finestra.
        func zonaScorrimento() -> (CGPoint, Double) {
            let finestra = app.flatMap { Self.finestraPrincipale(pid: $0.processIdentifier) }
            let altezza = Double(finestra?.height ?? CGFloat(geo.heightPt))
            if let f = finestra, f.contains(pointer) || Apps.pidAt(pointer, excluding: [Self.mio]) == app?.processIdentifier {
                return (pointer, Double(f.height))
            }
            if let f = finestra { return (CGPoint(x: f.midX, y: f.midY), altezza) }
            return (pointer, altezza)
        }

        var comandi: [Command] = []
        switch a {
        case .scorri(let giu, let tacche):
            let (p, _) = zonaScorrimento()
            let (x, y) = locale(p)
            comandi = [.scroll(x: x, y: y, dx: 0, dy: (giu ? 1 : -1) * tacche * 120)]
        case .scorriPagine(let giu, let pagine):
            let (p, h) = zonaScorrimento()
            let (x, y) = locale(p)
            comandi = [.scroll(x: x, y: y, dx: 0, dy: (giu ? 1 : -1) * Int(h * 0.85 * pagine))]
        case .ripeti(let meta):
            guard let u = ultimoScorrimento, Date().timeIntervalSince(u.quando) < Istantanei.finestraRipetizione else {
                return (false, nil)
            }
            let (p, _) = zonaScorrimento()
            let (x, y) = locale(p)
            comandi = [.scroll(x: x, y: y, dx: 0, dy: meta ? u.dy / 2 : u.dy)]
        case .tasti(let combo):
            guard let keys = Keys.parseCombo(combo) else { return (false, nil) }
            comandi = [.press(keys: keys)]
        case .clic(let doppio, let destro):
            let (x, y) = locale(pointer)
            comandi = [doppio ? .double(x: x, y: y) : .click(x: x, y: y, button: destro ? .right : .left, count: 1)]
        case .digita(let t):
            comandi = [.type(text: t)]
        case .apri(let nome):
            comandi = [.open(target: nome)]
        }
        for c in comandi {
            guard generazione == gen else { return (false, nil) }
            let out = executor.execute(c, mapping: m)
            Log.write("istantaneo: \(c.verb) → \(out.ok ? out.via : out.error ?? "errore")")
            guard out.ok else { return (false, "Non ci sono riuscito: \(out.error ?? "errore sconosciuto").") }
            if case .scroll(_, _, _, let dy) = c { ultimoScorrimento = (dy, Date()) }
        }
        ultima = nil  // lo schermo è cambiato
        return (true, nil)
    }

    static func finestraPrincipale(pid: pid_t) -> CGRect? {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in info where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
            if let b = w[kCGWindowBounds as String] as? [String: CGFloat] {
                return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            }
        }
        return nil
    }

    /// L'app in primo piano è un browser? (le scorciatoie come ⌘T valgono solo lì)
    static var browserInPrimoPiano: Bool {
        Istantanei.isBrowser((try? appBersaglio(nil))?.localizedName)
    }
}
