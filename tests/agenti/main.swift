import Foundation
// Banco di prova: AgentManager reale con un finto claude che riproduce un flusso stream-json registrato.
let args = CommandLine.arguments
let crew = AgentManager(config: JarvisConfig(), workspace: NSTemporaryDirectory() + "jarvis-banco")
crew.configure(claudePath: args[1], hookCommand: "", port: 0, token: "")
var snapshots: [String] = []
var finished: BatchReport?
Log.quiet = true
crew.onBatchFinished = { finished = $0 }
crew.dispatch([TextRules.DictatedTask(title: "Uno", brief: "b"), TextRules.DictatedTask(title: "Due", brief: "b")], autoApprove: false)
// Osserva lo stato come farebbe il pannello: ogni 50 ms
var sawQueued = false, sawSubActive = false, sawVerifying = false
let t = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
    for a in crew.agents {
        if a.status == .queued { sawQueued = true }
        if a.subagentsActive > 0 { sawSubActive = true }
        if a.status == .done && crew.isUnderVerification(a.id) { sawVerifying = true }
    }
}
let deadline = Date().addingTimeInterval(30)
while finished == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
t.invalidate()
var failed = 0
func check(_ ok: Bool, _ n: String) { print(ok ? "ok  " : "NO  ", n); if !ok { failed += 1 } }
check(finished != nil, "resoconto consegnato")
let a = finished?.agents.first { $0.id == "t1" }
let steps = a?.steps ?? []
for s in steps { print("   ", s.kind.rawValue, "|", s.text) }
check(sawQueued, "il secondo agente è stato visto in coda")
check(sawSubActive, "sottoagente attivo visto durante il lavoro")
check(sawVerifying, "stato in verifica visto")
check(steps.first?.text == "In coda", "primo passaggio: in coda")
check(steps.contains { $0.kind == .tool && $0.text == "Eseguo: Saluto di prova" }, "Bash con descrizione")
check(steps.contains { $0.kind == .subagent && $0.text.hasPrefix("Avvio un sottoagente: Lettura hosts") }, "avvio sottoagente")
check(steps.contains { $0.kind == .subagent && $0.text.hasPrefix("↳ Lettura hosts: Leggo") }, "strumento del sottoagente")
check(steps.contains { $0.text.hasPrefix("Sottoagente concluso: Lettura hosts") }, "sottoagente concluso")
check(steps.contains { $0.kind == .text }, "testo intermedio")
check(steps.last?.text.hasPrefix("Finito") == true, "ultimo passaggio: finito")
check(steps.contains { $0.text.hasPrefix("Eseguo: curl") && $0.text.contains(Redact.mask) }, "comando con segreti registrato e mascherato")
check(!steps.contains { $0.text.contains("Segreta99") || $0.text.contains("abcDEF1234567890") }, "nessun segreto nei passaggi")
check(a?.report?.sintesi == "Prova finita", "resoconto strutturato letto")
check(a?.subagentsTotal == 1 && a?.subagentsActive == 0, "conteggio sottoagenti")
check(finished?.verification?.sintesi == "tutto ok", "verifica finale")
let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
if let f = finished, let d = try? enc.encode(f) {
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    check((try? dec.decode(BatchReport.self, from: d))?.agents.first?.steps?.count == steps.count, "cronologia salvata nel resoconto")
}
// resoconto vecchio senza "steps": deve ancora leggersi
let old = #"{"startedAt":"2026-12-10T10:00:00Z","endedAt":"2026-12-10T10:05:00Z","agents":[{"id":"t1","title":"x","brief":"b","isVerifier":false,"autoApprove":false,"usesScreen":false,"status":"done","activity":"","subagentsActive":0,"subagentsTotal":0,"folder":""}]}"#
let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
check((try? dec.decode(BatchReport.self, from: Data(old.utf8))) != nil, "resoconti vecchi ancora leggibili")
// Uscita prima della fine dello stdout: l'avviso aspetta l'ultima riga.
var exits: [Int32] = []
let early = ExitAfterOutput(grace: 5) { exits.append($0) }
early.processDidExit(0)
check(exits.isEmpty, "uscita trattenuta finché lo stdout è aperto")
early.outputDidClose()
check(exits == [0], "uscita segnalata dopo l'ultima riga, una volta sola")
// Stdout tenuto aperto da un processo figlio: dopo il margine si segnala comunque.
var late: [Int32] = []
let held = ExitAfterOutput(grace: 0.2) { late.append($0) }
held.processDidExit(3)
let until = Date().addingTimeInterval(1)
while late.isEmpty && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
check(late == [3], "uscita segnalata anche se lo stdout resta aperto")

// Pulizia dei resoconti: via quelli oltre 90 giorni e oltre i 200 più recenti.
let pruneDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jarvis-banco-prune-\(UUID().uuidString)")
try? FileManager.default.createDirectory(at: pruneDir, withIntermediateDirectories: true)
let dayFmt = DateFormatter(); dayFmt.dateFormat = "yyyy-MM-dd"; dayFmt.locale = Locale(identifier: "en_US_POSIX")
let today = Date()
for i in 0..<205 {  // uno al giorno, da oggi indietro
    let d = dayFmt.string(from: today.addingTimeInterval(-Double(i) * 86400))
    FileManager.default.createFile(atPath: pruneDir.appendingPathComponent("resoconto_\(d)_10-00-00.json").path, contents: Data("{}".utf8))
}
FileManager.default.createFile(atPath: pruneDir.appendingPathComponent("altro.json").path, contents: Data())
BatchReport.prune(in: pruneDir, now: today)
let left = (try? FileManager.default.contentsOfDirectory(atPath: pruneDir.path)) ?? []
check(left.filter { $0.hasPrefix("resoconto_") }.count == 90, "resoconti tenuti: ultimi 90 giorni (\(left.count - 1))")
check(left.contains("altro.json"), "file estranei non toccati")
try? FileManager.default.removeItem(at: pruneDir)

// MARK: spunta automatica delle voci risolte
let fm = FileManager.default
try? fm.removeItem(at: JarvisConfig.dir); try? fm.removeItem(at: JarvisConfig.reportsDir)
try? fm.createDirectory(at: JarvisConfig.dir, withIntermediateDirectories: true)
var lavoro = AgentState(id: "t1", title: "Prova", brief: "b"); lavoro.status = .done
lavoro.report = AgentReport(daRivedere: ["installare", "scegliere il nome", "installare di nuovo"], daApprofondire: ["misurare"])
let giro = BatchReport(startedAt: Date(), endedAt: Date(), agents: [lavoro], verification: nil)
_ = BatchReport.save(giro)
check(ControlloVoci.aperte().count == 4, "voci aperte di entrambe le categorie")
check(ControlloVoci.istruzioni(giri: [giro], voci: ControlloVoci.aperte()).contains("[4] (da approfondire"), "elenco numerato nella richiesta")
func voce(_ n: Int, _ tipo: String = "risolta", prova: String = "riga di registro", di: Int? = nil) -> [String: Any] {
    var d: [String: Any] = ["n": n, "tipo": tipo, "motivo": "fatto davvero", "prova": prova]; if let di { d["doppione_di"] = di }; return d
}
func numeri(_ v: [[String: Any]]) -> [Int] { ControlloVoci.valide(["chiuse": v], voci: 4).map { $0.indice + 1 } }
check(numeri([voce(1), voce(0), voce(5), voce(1)]) == [1], "scartati numeri inesistenti e ripetuti")
check(numeri([voce(2, prova: " ")]).isEmpty, "senza prova la voce resta aperta")
check(numeri([voce(3, "doppione", di: 1), voce(2, "doppione")]) == [3], "doppione solo se indica l'altra voce")
check(numeri([voce(3, "doppione", di: 1), voce(1, "doppione", di: 3)]).isEmpty, "due doppioni incrociati restano aperti")
check(ControlloVoci.valide(nil, voci: 4).isEmpty && ControlloVoci.valide([:], voci: 0).isEmpty, "esito illeggibile: nessuna chiusura")

let esito = JarvisConfig.dir.appendingPathComponent("esito.json")
setenv("FINTO_CHIUSE", esito.path, 1)
func passaggio(_ v: [[String: Any]]) -> Int? {
    try? JSONSerialization.data(withJSONObject: ["chiuse": v]).write(to: esito)
    var n: Int?
    let c = ControlloVoci(config: JarvisConfig()); c.alTermine = { n = $0 }
    c.controlla(dopo: giro, claudePath: args[1])
    let fine = Date().addingTimeInterval(10)
    while n == nil && Date() < fine { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    return n
}
let chiavi = giro.reviewItems.map(\.key) + giro.deepenItems.map(\.key)
Spunte.aggiorna { $0.insert(chiavi[1]) }  // spunta dell'utente
check(passaggio([voce(1), voce(3)]) == 2, "il passaggio chiude le voci indicate")
check(Spunte.rivisti() == Set([chiavi[0], chiavi[1], chiavi[3]]), "la spunta dell'utente resta, l'altra voce è aperta")
check(Spunte.chiusure()[chiavi[3]]?.motivo == "fatto davvero" && Spunte.chiusure()[chiavi[1]] == nil, "motivo salvato solo per le chiusure di Jarvis")
Spunte.riapri(chiavi[0])
check(!Spunte.rivisti().contains(chiavi[0]) && Spunte.chiusure()[chiavi[0]]?.riaperta == true, "chiusura annullata")
check(!ControlloVoci.aperte().contains { $0.key == chiavi[0] }, "una voce riaperta non torna al controllo automatico")
check(Spunte.chiudi([(chiavi[0], ChiusuraAutomatica(motivo: "m", prova: "p", quando: Date()))]) == 0, "e non si richiude da sola")
try? Data("rotto".utf8).write(to: Spunte.rivistiURL)
check(Spunte.aggiorna { $0.insert("x") } == nil && (try? String(contentsOf: Spunte.rivistiURL, encoding: .utf8)) == "rotto", "file illeggibile: non viene sovrascritto")
try? fm.removeItem(at: JarvisConfig.dir); try? fm.removeItem(at: JarvisConfig.reportsDir)

exit(failed == 0 ? 0 : 1)
