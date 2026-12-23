import Foundation

var failed = 0
func check(_ ok: Bool, _ name: String) { if !ok { failed += 1; print("FALLITO: \(name)") } }

check(TextRules.wakeCommand("Sveglia Jarvis, apri l'agenda di lunedì.") == "apri l'agenda di lunedì.", "testo originale")
check(TextRules.wakeCommand("Jarvis sveglia") == "", "solo richiamo")
check(TextRules.wakeCommand("Quando dico sveglia Jarvis attivati", atStart: true) == nil, "richiamo a metà frase")
check(TextRules.wakeCommand("Ok, svegliati Jarvis e dimmi l'ora", atStart: true) == "e dimmi l'ora", "richiamo in testa")
check(TextRules.isSleepRequest(TextRules.normalize("Ok Jarvis, dormi")), "dormi")
check(TextRules.isSleepRequest(TextRules.normalize("A dopo")), "a dopo")
check(!TextRules.isSleepRequest(TextRules.normalize("rimandalo a dopo")), "rimandalo a dopo")
check(!TextRules.isSleepRequest(TextRules.normalize("quanto dura il riposo")), "riposo in una domanda")
check(TextRules.parseYesNo("si procedi") == true, "sì")
check(TextRules.parseYesNo("no aspetta") == false, "no")
let spoken = Set(TextRules.words("Le prove passano e l'app installata è aggiornata."))
check(!TextRules.isBargeIn(heard: "le prove passano e l'app installata", spoken: spoken), "eco ignorata")
check(TextRules.isBargeIn(heard: "le prove passano aspetta", spoken: spoken), "parola di stop")
check(TextRules.isBargeIn(heard: "l'app installata secondo me questo ragionamento", spoken: spoken), "voce dell'utente")
check(TextRules.stripEcho("Le prove passano, secondo me no", spoken: spoken) == "secondo me no", "eco tolta")

// Richiami mentre Jarvis parla: bastano il nome, "basta" o "fermati" assenti dalla frase in corso.
let keys = ["jarvis", "basta", "fermati"]
let counting = Set(TextRules.words("Intanto continuo a contare: uno, due, tre, quattro, cinque, sei, sette"))
check(TextRules.stopKeyword(heard: "quattro cinque Jarvis", recentSpoken: counting, keywords: keys) == "jarvis", "nome sopra la voce")
check(TextRules.stopKeyword(heard: "Jarvis!", recentSpoken: counting, keywords: keys) == "jarvis", "nome da solo")
check(TextRules.stopKeyword(heard: "J", recentSpoken: counting, keywords: keys) == "j", "J vale come Jarvis")
check(TextRules.stopKeyword(heard: "quattro cinque J", recentSpoken: counting, keywords: keys) == "j", "J sopra la voce (registro 17:11:35)")
check(TextRules.stopKeyword(heard: "Jay!", recentSpoken: counting, keywords: keys) == "jay", "J trascritto Jay")
check(TextRules.stopKeyword(heard: "Gei", recentSpoken: counting, keywords: keys) == "gei", "J trascritto Gei")
check(TextRules.stopKeyword(heard: "J", recentSpoken: counting, keywords: ["basta"]) == nil, "J tolto con il nome")
check(TextRules.stopKeyword(heard: "gay pride", recentSpoken: counting, keywords: keys) == nil, "gay non è un richiamo")
check(TextRules.stopKeyword(heard: "già gelato gestione", recentSpoken: counting, keywords: keys) == nil, "parole con g- non sono J")
// "J" come secondo nome: risveglio, frasi fatte, interruzione
check(TextRules.wakeCommand("Sveglia J") == "", "sveglia J")
check(TextRules.wakeCommand("Sveglia J, apri Safari") == "apri Safari", "sveglia J con richiesta")
check(TextRules.wakeCommand("sveglia Jay apri Safari") == "apri Safari", "sveglia Jay")
check(TextRules.wakeCommand("Sveglia gei") == "", "sveglia gei")
check(TextRules.wakeCommand("sveglia gay") == "", "sveglia gay (solo accanto a sveglia)")
check(TextRules.wakeCommand("J sveglia", atStart: true) == "", "J sveglia in testa")
check(TextRules.wakeCommand("ho messo la sveglia alle sette", atStart: false) == nil, "sveglia senza nome")
check(TextRules.wakeCommand("compra il gelato per la sveglia", atStart: true) == nil, "sveglia a metà frase")
// Registro 19/12: Whisper scrive la s di "sveglia" come z e sulle frasi brevi inventa.
check(TextRules.wakeCommand("Zviglia Jarvis") == "", "zviglia Jarvis")
check(TextRules.wakeCommand("Zveglia Jarvis, apri Safari") == "apri Safari", "zveglia Jarvis con richiesta")
check(TextRules.wakeCommand("Sveglia Giarviss") == "", "sveglia Giarviss")
check(TextRules.wakeCommand("Sveglia Javis") == "", "sveglia Javis")
check(TextRules.wakeCommand("sveglia Ja") == "", "sveglia Ja (nome troncato)")
check(TextRules.wakeCommand("Sveglia Travis") == "", "sveglia Travis")
check(TextRules.wakeCommand("Sveglia Jar vis, che ore sono") == "che ore sono", "nome spezzato in due parole")
check(TextRules.wakeCommand("Ehi, sveglia Travis, apri Safari") == "apri Safari", "sveglia Travis con richiesta")
check(TextRules.wakeCommand("Sveglia service") == "", "sveglia service")
check(TextRules.wakeCommand("Sveglia Giarvino") == "" && TextRules.wakeCommand("Sveglia Jervisi") == "", "forme vicine al nome")
check(TextRules.wakeCommand("ho parlato con Travis ieri") == nil, "Travis senza sveglia")
// Parole vere al posto del nome: a metà di un discorso (TV) non svegliano.
for f in ["ho messo la sveglia Davis", "la sveglia del service è rotta", "la sveglia del servizio in camera", "sveglia i nervi", "Travis si sveglia alle sette", "Sveglia presto con Travis"] {
    check(TextRules.wakeCommand(f) == nil, "falso risveglio: \(f)")
}
check(!TextRules.preferWhisper(apple: "Sveglia, J", whisper: "Zvillagy"), "richiamo: Apple batte l'invenzione di Whisper")
check(!TextRules.preferWhisper(apple: "Sveglia Jarvis", whisper: "Zviede Jarvis"), "richiamo: Apple batte Zviede Jarvis")
check(TextRules.preferWhisper(apple: "Sveglia", whisper: "Sveglia Jarvis"), "richiamo capito solo da Whisper: vale Whisper")
check(TextRules.preferWhisper(apple: "Sveglia Jarvis apri cloud code", whisper: "Sveglia Jarvis, apri Claude Code"), "richiamo capito da entrambi: vale Whisper")
check(!TextRules.preferWhisper(apple: "Grande J", whisper: "Grande G"), "nome in frase brevissima: resta Apple")
check(!TextRules.isNameCall("travis") && !TextRules.isNameCall("servizio"), "nomi veri e parole comuni non fermano Jarvis")
check(TextRules.isStop("j stop") && TextRules.isStop("jay basta"), "J stop")
check(TextRules.isDeactivation("spegni j") && TextRules.isDeactivation("buonanotte gei"), "spegni J")
check(TextRules.isSleepRequest("j dormi") && TextRules.isSleepRequest("grazie jay a riposo"), "J dormi")
check(!TextRules.isDeactivation("spegni la luce"), "spegni senza nome")
check(TextRules.isBargeIn(heard: "uno due J", spoken: counting), "J interrompe anche senza parole di stop in lista")
check(!TextRules.isBargeIn(heard: "uno due tre", spoken: counting), "eco senza J")
check(TextRules.stripEcho("uno due J apri Safari", spoken: counting) == "J apri Safari", "J resta dopo l'eco")
check(TextRules.unifyName("ok jay dormi") == "ok jarvis dormi" && TextRules.unifyName("gay pride") == "gay pride", "nome unificato")

check(TextRules.stopKeyword(heard: "Giarvis", recentSpoken: counting, keywords: keys) == "giarvis", "variante del nome")
check(TextRules.stopKeyword(heard: "basta così", recentSpoken: counting, keywords: keys) == "basta", "basta")
check(TextRules.stopKeyword(heard: "Fermati!", recentSpoken: counting, keywords: keys) == "fermati", "fermati")
check(TextRules.stopKeyword(heard: "sette otto nove", recentSpoken: counting, keywords: keys) == nil, "eco del conteggio")
check(TextRules.stopKeyword(heard: "il servizio clienti", recentSpoken: counting, keywords: keys) == nil, "servizio non è il nome")
let saysStop = Set(TextRules.words("Può dire \"basta\", \"fermati\" o semplicemente fare una nuova domanda"))
check(TextRules.stopKeyword(heard: "può dire basta fermati", recentSpoken: saysStop, keywords: keys) == nil, "eco di basta e fermati")
check(TextRules.stopKeyword(heard: "può dire basta Jarvis", recentSpoken: saysStop, keywords: keys) == "jarvis", "nome mentre dice basta")
let saysName = Set(TextRules.words("Sono Jarvis, il suo assistente."))
check(TextRules.stopKeyword(heard: "sono Jarvis", recentSpoken: saysName, keywords: keys) == nil, "eco del proprio nome")
check(TextRules.stopKeyword(heard: "Jarvis", recentSpoken: counting, keywords: ["basta"]) == nil, "nome tolto dalla lista")
check(TextRules.stopKeyword(heard: "uno due tre quattro cinque basta", recentSpoken: [], keywords: keys) == "basta", "solo le ultime parole")
check(TextRules.stopKeyword(heard: "basta uno due tre quattro cinque", recentSpoken: [], keywords: keys) == nil, "richiamo vecchio ignorato")

// Trascrizione che riparte dopo una pausa
check(TextRules.isRestart(previous: "facciamo così apri il sito del ristorante", current: "e poi controlla",
                          previousStart: 0.2, currentStart: 4.1), "ripartenza con salto di tempo")
check(TextRules.isRestart(previous: "facciamo così apri il sito del ristorante e controlla la home", current: "poi scrivi",
                          previousStart: 0, currentStart: 0), "ripartenza senza tempi: testo molto più corto")
check(!TextRules.isRestart(previous: "facciamo così apri", current: "facciamo così apri il sito",
                           previousStart: 0.2, currentStart: 0.2), "trascrizione che si allunga")
check(!TextRules.isRestart(previous: "fatti così", current: "facciamo così",
                           previousStart: 0.2, currentStart: 0.25), "correzione delle prime parole")

// Compiti nella risposta del coordinatore
let answer = """
Ricevuto, Signore: due compiti. Avvio gli agenti.
<task titolo="Analisi SEO del sito">
Analizza il sito.
Consegna un rapporto.
</task>
<task titolo="Bozza mail">Prepara la bozza.</task>
<task titolo="Iscrizione Scala" schermo="sì">Crea l'account.</task>
<annulla>t3, t4</annulla>
"""
let parsed = TextRules.parseTasks(answer)
check(parsed.tasks == [.init(title: "Analisi SEO del sito", brief: "Analizza il sito.\nConsegna un rapporto."),
                       .init(title: "Bozza mail", brief: "Prepara la bozza."),
                       .init(title: "Iscrizione Scala", brief: "Crea l'account.", usesScreen: true)], "compiti letti")
check(parsed.cancel == ["t3", "t4"], "annullamenti letti")

var filter = TextRules.MarkupFilter()
var spokenOut = ""
for piece in ["Ricevuto, Signore. <ta", "sk titolo=\"X\">segreto</ta", "sk> Avvio <", "annulla>t1</annulla> gli agenti. a < b"] {
    spokenOut += filter.feed(piece)
}
spokenOut += filter.finish()
check(spokenOut == "Ricevuto, Signore.  Avvio  gli agenti. a < b", "blocchi tolti dalla voce: \(spokenOut)")

// Fine del parlato: pausa lunga per il parlato libero, corta solo per le frasi chiaramente finite
let base = 3.5
check(TextRules.silenceWait(for: "Apri il sito del ristorante e poi controlla la home", base: base, expectingAnswer: false) == base, "parlato libero: pausa piena")
check(TextRules.silenceWait(for: "Facciamo così", base: base, expectingAnswer: false) == base, "frase breve aperta: pausa piena")
check(TextRules.silenceWait(for: "Apri il sito e", base: base, expectingAnswer: false) == base * 1.8, "frase a metà: pausa lunga")
check(TextRules.silenceWait(for: "Allora, perché", base: base, expectingAnswer: false) == base * 1.8, "parola sospesa accentata")
check(TextRules.silenceWait(for: "Sì", base: base, expectingAnswer: true) == 0.8, "sì atteso")
check(TextRules.silenceWait(for: "No, aspetta", base: base, expectingAnswer: true) == 0.8, "no atteso")
check(TextRules.silenceWait(for: "Sveglia Jarvis", base: base, expectingAnswer: false) == 1.2, "solo richiamo")
check(TextRules.silenceWait(for: "Sveglia Jarvis apri Safari", base: base, expectingAnswer: false) == base, "richiamo con richiesta")
check(TextRules.silenceWait(for: "Grazie", base: base, expectingAnswer: false) == 1.2, "risposta breve chiusa")
check(TextRules.silenceWait(for: "Stop", base: base, expectingAnswer: false) == 1.2, "stop")
check(TextRules.silenceWait(for: "Che ore sono a Tokyo?", base: base, expectingAnswer: false) == 2.0, "domanda compiuta")
check(TextRules.silenceWait(for: "Sì", base: 0.5, expectingAnswer: true) == 0.5, "mai oltre la base dell'utente")

// Anticipo: quali frasi possono partire verso Claude durante una breve pausa
check(TextRules.canSpeculate("Mi mancava parlare con te"), "anticipo: frase compiuta")
check(TextRules.canSpeculate("Che ore sono a Tokyo?"), "anticipo: domanda")
check(!TextRules.canSpeculate("Apri il sito e"), "anticipo: frase a metà")
check(!TextRules.canSpeculate("Allora, quando ti parlo,"), "anticipo: virgola in coda")
check(!TextRules.canSpeculate("Grazie"), "anticipo: una parola sola")
check(!TextRules.canSpeculate("Jarvis stop"), "anticipo: stop gestito dall'app")
check(!TextRules.canSpeculate("Ok Jarvis, dormi"), "anticipo: riposo gestito dall'app")
check(!TextRules.canSpeculate("Disattivati Jarvis"), "anticipo: disattivazione")
check(!TextRules.canSpeculate("Sveglia Jarvis apri Safari"), "anticipo: richiamo in testa")
check(!TextRules.canSpeculate("Mandala direttamente a Marco"), "anticipo: senza conferma")
check(TextRules.sameUtterance("Mi mancava parlare con te", "mi mancava parlare con te."), "stessa frase, punteggiatura diversa")
check(!TextRules.sameUtterance("Mi mancava parlare con te", "Mi mancava parlare con te stamattina"), "frase allungata")

check(TextRules.approvalAck(allowed: true).isEmpty, "consenso: dopo il sì nessuna frase")
check(TextRules.approvalAck(allowed: false) == "Annullato.", "consenso: dopo il no resta Annullato")

// Cronologia degli agenti: mai password, codici o chiavi nel pannello
func hidden(_ s: String, _ secret: String, _ name: String) {
    let out = Redact.clean(s)
    check(!out.contains(secret) && out.contains(Redact.mask), "segreto nascosto: \(name) → \(out)")
}
hidden("curl -H 'Authorization: Bearer abcDEF123456789xyz' https://api.x.it", "abcDEF123456789xyz", "bearer")
hidden("export GR_KEY=k9f8s7d6f5g4h3j2", "k9f8s7d6f5g4h3j2", "variabile _KEY")
hidden("mysql --password=Segreta!2026 -u root", "Segreta!2026", "--password=")
hidden("login --token ghx77ab12cd34", "ghx77ab12cd34", "--token spazio")
hidden(#"{"password": "Cavallo.Batteria9"}"#, "Cavallo.Batteria9", "json password")
hidden("git clone https://ale:pw12345@github.com/x/y.git", "pw12345", "credenziali nell'URL")
hidden("echo 'mia-pass' | sudo -S rm -rf /tmp/x", "mia-pass", "sudo -S")
hidden("chiave sk-ant-api03-AbCdEfGhIjKlMnOp", "AbCdEfGhIjKlMnOp", "chiave Anthropic")
hidden("token ghp_1234567890abcdefABCDEF", "ghp_1234567890abcdefABCDEF", "token GitHub")
hidden("il codice di verifica 482913 è arrivato", "482913", "codice di verifica")
hidden("OTP: 771204", "771204", "OTP")
hidden("carta 4111 1111 1111 1111 scade", "4111 1111 1111 1111", "numero di carta")
hidden("valore a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8", "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8", "stringa opaca")
hidden("Eseguo: TWILIO_AUTH_TOKEN=abcd1234 node invia.js", "abcd1234", "AUTH_TOKEN")
check(Redact.clean("Leggo …/Sources/Jarvis/Agents.swift") == "Leggo …/Sources/Jarvis/Agents.swift", "percorso intatto")
check(Redact.clean("Cerco sul web: orari farmacie Milano 2026") == "Cerco sul web: orari farmacie Milano 2026", "ricerca intatta")
check(Redact.clean("Telefono 02 1234 5678") == "Telefono 02 1234 5678", "telefono intatto")
check(StepText.tool("Bash", ["command": "ls -la", "description": "Elenco i file"]) == "Eseguo: Elenco i file", "Bash con descrizione")
check(!StepText.tool("Bash", ["command": "security find-generic-password -w -s x; export API_KEY=zz99yy88xx"]).contains("zz99yy88xx"), "Bash senza descrizione, chiave nascosta")
check(StepText.tool("Read", ["file_path": "/Users/a/Developer/jarvis/Sources/Jarvis/Agents.swift"]) == "Leggo …/Jarvis/Agents.swift", "Read")
check(StepText.tool("WebFetch", ["url": "https://www.example.com/pagina?q=1"]) == "Leggo la pagina www.example.com", "WebFetch")
check(StepText.tool("mcp__claude_ai_Gmail__search_threads", [:]) == "Gmail: search threads", "connettore")
check(StepText.tool("Agent", ["description": "Analisi prezzi"]) == "Avvio un sottoagente: Analisi prezzi", "sottoagente")
check(StepText.excerpt("riga uno\n\nriga due") == "riga uno · riga due", "testo su una riga")
check(StepText.excerpt(String(repeating: "a ", count: 300)).count == 240, "testo accorciato")

// Stand-by a voce (come ⌥⌘J)
for f in ["Vai in stand-by", "No, Jarvis, vai in standby", "standby", "Stand by", "J stand by", "Jay, vai in stand by",
          "Gei standby", "Jarvis stand bye", "ok jarvis mettiti in standby", "vai in modalità stand-by", "standby grazie",
          "torna in stand by", "No Jarvis vai in stanbai"] {
    check(TextRules.isStandbyRequest(TextRules.normalize(f)), "stand-by: \(f)")
}
for f in ["Il mio Mac va in stand-by da solo", "Come metto il Mac in standby", "Perché il televisore resta in stand by?",
          "standby del monitor", "stand", "vai in", "Jarvis", "No"] {
    check(!TextRules.isStandbyRequest(TextRules.normalize(f)), "non stand-by: \(f)")
}
check(!TextRules.canSpeculate("No Jarvis, vai in standby"), "anticipo: stand-by gestito dall'app")
check(!TextRules.isSleepRequest("vai in standby") && !TextRules.isDeactivation("vai in standby"), "stand-by separato da riposo e spegnimento")

// Fine frase: un attacco da solo non chiude la frase (registro 13/12 20:31 "Adesso", 20:32 "No aspetta")
for f in ["Adesso", "No aspetta", "Ok, allora", "Jarvis, senti", "Allora ascolta", "Aspetta un attimo", "Guarda"] {
    check(TextRules.silenceWait(for: f, base: base, expectingAnswer: false) == base * 1.8, "attacco: \(f)")
    check(!TextRules.canSpeculate(f), "attacco senza anticipo: \(f)")
}
for f in ["Fallo adesso", "Guarda tutto", "Tutto a posto", "Lo schiaccianoci", "Spettacolo", "Sì, anche quella per favore"] {
    check(TextRules.silenceWait(for: f, base: base, expectingAnswer: false) == base, "non attacco: \(f)")
}
check(TextRules.silenceWait(for: "No aspetta", base: base, expectingAnswer: true) == 0.8, "no aspetta a una domanda: risposta")

// Correzioni della trascrizione. Quelle personali stanno in ~/.jarvis/correzioni.txt: qui un elenco di prova.
TextRules.personali = TextRules.leggiCorrezioni(#"""
# commento
\bacmi\b => ACME
\brai?d?\w*\s+(?:radio\s+)?verdi\b => Radici Verdi
\bab\s+co\b => ABCO
se \bcartell[ae]\b :: \b(?:abo|abaco)\b => ABCO
([ => rotta
riga senza freccia
"""#)
check(TextRules.personali.count == 4, "correzioni personali: righe non valide saltate (\(TextRules.personali.count))")
check(TextRules.fixTranscript("l'abaco dei bambini") == "l'abaco dei bambini", "correzione condizionata: senza cartella resta")
let fixes: [(String, String)] = [
    ("Apri il progetto, sono anatomia umana 3D in V sud code", "Apri il progetto, sono anatomia umana 3D in VS Code"),
    ("perché spostiamo il lavoro in via Sea code", "perché spostiamo il lavoro in VS Code"),
    ("nella barra di testo in via code della finestra", "nella barra di testo in VS Code della finestra"),
    ("Apri il progetto anatomia 3D in via e scode", "Apri il progetto anatomia 3D in VS Code"),
    ("Apri cloud code nel terminale", "Apri Claude Code nel terminale"),
    ("Apri il piano social di Acmi", "Apri il piano social di ACME"),
    ("Aggiorna il sito di Rai Radio verdi", "Aggiorna il sito di Radici Verdi"),
    ("Aggiorna il sito di Radice verdi", "Aggiorna il sito di Radici Verdi"),
    ("mi apri gli appunti nella cartella AB co sul desktop", "mi apri gli appunti nella cartella ABCO sul desktop"),
    ("sulla scrivania c'è una cartella che si chiama ABO", "sulla scrivania c'è una cartella che si chiama ABCO"),
    ("Aprimi gli appunti nella cartella abaco, sulla scrivania", "Aprimi gli appunti nella cartella ABCO, sulla scrivania"),
    ("Esegui il Comit", "Esegui il commit"),
    ("Usa Highfield per generare il video", "Usa Higgsfield per generare il video"),
]
for (heard, want) in fixes { check(TextRules.fixTranscript(heard) == want, "correzione: \(heard) → \(TextRules.fixTranscript(heard))") }
// Frasi da lasciare intatte
for f in ["Salvalo in cloud", "I cuochi del ristorante", "Il comitato si riunisce", "La comitiva arriva", "Guarda la Rai stasera",
          "Il TCO del progetto", "Vi codifico il file", "Le code in autostrada", "Via Torino 5", "Domani vado in Ticino"] {
    check(TextRules.fixTranscript(f) == f, "intatta: \(f) → \(TextRules.fixTranscript(f))")
}

// Comandi istantanei (Istantanei.swift): solo frasi esatte, il resto va a Claude.
typealias Az = Istantanei.Azione
let istantanei: [(String, Bool, Az?)] = [
    ("Scorri giù", false, .scorri(giu: true, tacche: 3)),
    ("scorri verso l'alto", false, .scorri(giu: false, tacche: 3)),
    ("Jarvis, scorri giù un po'", false, .scorri(giu: true, tacche: 1)),
    ("scorri giù di cinque", false, .scorri(giu: true, tacche: 5)),
    ("scendi tanto", false, .scorri(giu: true, tacche: 8)),
    ("pagina giù", false, .scorriPagine(giu: true, pagine: 1)),
    ("scorri giù di due pagine", false, .scorriPagine(giu: true, pagine: 2)),
    ("ancora", false, .ripeti(meta: false)),
    ("ancora un po'", false, .ripeti(meta: true)),
    ("nuova scheda", true, .tasti("cmd+t")),
    ("nuova scheda", false, nil),
    ("scheda successiva", false, .tasti("control+tab")),
    ("torna indietro", true, .tasti("cmd+left")),
    ("ricarica la pagina", true, .tasti("cmd+r")),
    ("ingrandisci", false, .tasti("cmd++")),
    ("premi invio", false, .tasti("return")),
    ("Invio.", false, .tasti("return")),
    ("premi comando ti", false, .tasti("cmd+t")),
    ("premi comando più maiuscolo più z", false, .tasti("cmd+shift+z")),
    ("premi freccia giù", false, .tasti("down")),
    ("clicca", false, .clic(doppio: false, destro: false)),
    ("doppio clic", false, .clic(doppio: true, destro: false)),
    ("clic destro", false, .clic(doppio: false, destro: true)),
    ("Digita Buongiorno a tutti.", false, .digita("Buongiorno a tutti")),
    ("apri Safari", false, .apri("safari")),
    ("apri la cartella download", false, .apri("~/Downloads")),
    ("apri il Finder", false, .apri("finder")),
    // Compiti, non comandi istantanei
    ("apri la mail di Anna", false, nil),
    ("apri la mail", false, nil),
    ("apri Safari e cerca il meteo", false, nil),
    ("scrivi una mail ad Anna", false, nil),
    ("scorri giù e clicca sul secondo risultato", false, nil),
    ("premi il pulsante invia", false, nil),
    ("avanti", true, nil),
    ("vai avanti con il lavoro", true, nil),
    ("indietro", false, nil),
    ("cosa c'è sullo schermo", false, nil),
]
for (frase, browser, atteso) in istantanei {
    let r = Istantanei.riconosci(frase, browser: browser)
    check(r == atteso, "istantaneo «\(frase)» (browser: \(browser)) → \(String(describing: r)), atteso \(String(describing: atteso))")
}

// Sicurezza dello schermo (SicurezzaSchermo.swift)
check(SicurezzaSchermo.premere(nome: "Invia", dialogo: nil, app: "Mail") != nil, "pulsante Invia")
check(SicurezzaSchermo.premere(nome: "Send", dialogo: nil, app: nil) != nil, "pulsante Send")
check(SicurezzaSchermo.premere(nome: "Sposta nel Cestino", dialogo: nil, app: "Finder") != nil, "cestino")
check(SicurezzaSchermo.premere(nome: "Procedi al pagamento", dialogo: nil, app: "Safari") != nil, "pagamento")
check(SicurezzaSchermo.premere(nome: "Annulla abbonamento", dialogo: nil, app: nil)?.contains("disdire") == true, "disdetta")
check(SicurezzaSchermo.premere(nome: "Rispondi", dialogo: nil, app: "Mail") == nil, "rispondi apre solo l'editor")
check(SicurezzaSchermo.premere(nome: "Posta in arrivo", dialogo: nil, app: "Mail") == nil, "posta non è post")
check(SicurezzaSchermo.premere(nome: "Annulla", dialogo: nil, app: nil) == nil, "annulla")
check(SicurezzaSchermo.premere(nome: "OK", dialogo: "Vuoi eliminare il file definitivamente?", app: nil) != nil, "OK in dialogo di eliminazione")
check(SicurezzaSchermo.premere(nome: "Annulla", dialogo: "Vuoi eliminare il file definitivamente?", app: nil) == nil, "Annulla nel dialogo")
check(SicurezzaSchermo.premere(nome: "Salva", dialogo: nil, app: nil) == nil, "salva")
check(SicurezzaSchermo.combinazione(["cmd", "delete"]) != nil, "cmd+delete")
check(SicurezzaSchermo.combinazione(["cmd", "return"]) != nil, "cmd+invio")
check(SicurezzaSchermo.combinazione(["cmd", "t"]) == nil, "cmd+t")
check(SicurezzaSchermo.scrivere(testo: "segreto", campoPassword: true, areaDiTesto: false, nomeCampo: "Password", app: nil) != nil, "password")
check(SicurezzaSchermo.scrivere(testo: "ciao\na tutti", campoPassword: false, areaDiTesto: false, nomeCampo: "", app: nil) != nil, "a capo in un campo")
check(SicurezzaSchermo.scrivere(testo: "ciao\na tutti", campoPassword: false, areaDiTesto: true, nomeCampo: "", app: nil) == nil, "a capo in un'area di testo")
check(SicurezzaSchermo.scrivere(testo: "ciao", campoPassword: false, areaDiTesto: false, nomeCampo: "Cerca", app: nil) == nil, "testo normale")

// Regole dell'utente (16/12): prompt di sviluppo inviati subito; mail e messaggi chiedono sempre.
let dev = SicurezzaSchermo.sviluppo(bundle: "com.apple.Terminal", app: "Terminale", titolo: nil)
check(dev, "Terminale è un'app di sviluppo")
check(SicurezzaSchermo.sviluppo(bundle: "com.apple.Safari", app: "Safari", titolo: "Claude"), "claude.ai nel browser")
check(!SicurezzaSchermo.sviluppo(bundle: "com.apple.Safari", app: "Safari", titolo: "Posta in arrivo - Gmail"), "Gmail no")
check(!SicurezzaSchermo.sviluppo(bundle: "com.apple.mail", app: "Mail", titolo: "Claude"), "Mail no, anche se il titolo dice Claude")
let invioPrompt = SicurezzaSchermo.scrivere(testo: "riprova\n", campoPassword: false, areaDiTesto: false, nomeCampo: "", app: "Terminale")
check(SicurezzaSchermo.filtra(invioPrompt, sviluppo: true) == nil, "prompt con a capo nel Terminale: subito")
check(SicurezzaSchermo.filtra(SicurezzaSchermo.premere(nome: "Invia messaggio", dialogo: nil, app: "Claude"), sviluppo: true) == nil, "Invia in Claude: subito")
check(SicurezzaSchermo.filtra(SicurezzaSchermo.premere(nome: "Invia", dialogo: nil, app: "Mail"), sviluppo: false) != nil, "Invia in Mail: chiede")
check(SicurezzaSchermo.filtra(SicurezzaSchermo.premere(nome: "Elimina", dialogo: nil, app: "Xcode"), sviluppo: true) != nil, "Elimina in Xcode: chiede")
check(SicurezzaSchermo.filtra(SicurezzaSchermo.scrivere(testo: "x", campoPassword: true, areaDiTesto: false, nomeCampo: "", app: nil), sviluppo: true) != nil, "password sempre")
check(SicurezzaSchermo.èMessaggio("inviare, premendo «Invia» in Mail"), "invio = messaggio")
check(!SicurezzaSchermo.èMessaggio("eliminare, premendo «Elimina»"), "eliminare non è un messaggio")

// Inizio della frase sulla coda di Jarvis (16/12) e scelta del testo definitivo.
let coda = TextRules.words("ne apro una nuova, chiudo quella attuale o passo a un'altra?")
check(TextRules.echoTailCount(heard: TextRules.words("un'altra nuova scheda"), spokenTail: coda) == 2, "eco «un'altra» tolta")
check(TextRules.echoTailCount(heard: TextRules.words("nuova scheda"), spokenTail: coda) == 0, "«nuova scheda» resta intera")
check(TextRules.echoTailCount(heard: ["no"], spokenTail: TextRules.words("procedo? no")) == 0, "una risposta breve non è eco")
check(TextRules.dropLeadingWords("Un'altra nuova scheda", 2) == "Nuova scheda", "via le prime due parole")
check(TextRules.preferWhisper(apple: "La scheda", whisper: "Nuova scheda."), "Whisper corregge la prima parola")
check(TextRules.preferWhisper(apple: "Apri cloud code e file commit", whisper: "Apri Claude Code e fai il commit"), "Whisper sulle parole inglesi")
check(!TextRules.preferWhisper(apple: "apri safari", whisper: "Sottotitoli creati dalla comunità Amara.org"), "allucinazione scartata")
check(!TextRules.preferWhisper(apple: "controlla il deploy su vercel e dimmi se ci sono errori", whisper: "Grazie a tutti, alla prossima settimana con un nuovo video"), "frase diversa scartata")
check(!TextRules.preferWhisper(apple: "sì", whisper: ""), "Whisper vuoto")

// Nome da solo a riposo (21/12): sveglia solo se la frase intera è il richiamo.
for s in ["Jarvis", "Jarvis!", "Ehi Jarvis", "Jarvis, Jarvis, Jarvis", "Giarvis?", "Jarvis, mi senti?", "Ok Jarvis", "e Jarvis.", "Ehi J"] {
    check(TextRules.isNameOnlyCall(s), "richiamo col nome da solo: \(s)")
}
for s in ["J", "Gei", "Ok J", "e J", "Ho provato Jarvis ieri", "Jarvis funziona bene", "Travis", "Servizio", "Jarvis non mi sente", "Ehi", ""] {
    check(!TextRules.isNameOnlyCall(s), "nessun risveglio: \(s)")
}
check(TextRules.preferWhisper(apple: "Ciao", whisper: "Jarvis"), "nome a volume basso: Apple scrive Ciao, vale Whisper")
check(TextRules.silenceWait(for: "Jarvis", base: 2.5, expectingAnswer: false, awaitingWake: true) == 1.2, "a riposo il nome chiude presto")
check(TextRules.silenceWait(for: "Jarvis", base: 2.5, expectingAnswer: false) == 2.5, "da sveglio il nome aspetta il resto")

// Chiamate (22/12): un processo che tiene solo il microfono non può lasciare Jarvis sordo a riposo.
let t0 = Date(timeIntervalSince1970: 0)
func al(_ s: Double) -> Date { t0.addingTimeInterval(s) }
var regola = RegolaChiamata(limit: 300)
check(regola.update(mic: [7], output: [], now: al(0)).calls == [7], "microfono appena aperto: chiamata")
check(regola.update(mic: [7], output: [], now: al(299)).calls == [7], "prima del limite: ancora chiamata")
let scaduto = regola.update(mic: [7], output: [], now: al(300))
check(scaduto.calls.isEmpty && scaduto.dropped == [7], "microfono muto da 5 minuti: escluso")
check(regola.update(mic: [7], output: [], now: al(301)).dropped.isEmpty, "escluso una volta sola nel registro")
check(regola.update(mic: [7], output: [9], now: al(400)).calls.isEmpty, "la musica di un'altra app non lo rimette in chiamata")
check(regola.update(mic: [7, 8], output: [8], now: al(401)).calls == [8], "una chiamata vera accanto conta")
check(regola.update(mic: [7], output: [7], now: al(500)).calls == [7], "se riproduce audio lui stesso torna chiamata")
var telefonata = RegolaChiamata(limit: 300)
for s in stride(from: 0.0, through: 7200, by: 60) {
    check(telefonata.update(mic: [5], output: [5], now: al(s)).calls == [5], "telefonata di due ore, minuto \(Int(s / 60))")
}
check(telefonata.update(mic: [], output: [], now: al(7201)).calls.isEmpty, "chiamata finita")
var riaperto = RegolaChiamata(limit: 300)
_ = riaperto.update(mic: [7], output: [], now: al(0))
_ = riaperto.update(mic: [7], output: [], now: al(300))
_ = riaperto.update(mic: [], output: [], now: al(310))
check(riaperto.update(mic: [7], output: [], now: al(320)).calls == [7], "microfono chiuso e riaperto: si ricomincia")

// Ascolto fermo (22/12): la sentinella rimette in moto microfono e controllo sulle altre app.
var guardia = RegolaSentinella()
check(guardia.valuta(audio: 0.1, controllo: 0.4, now: al(0)).isEmpty, "tutto in moto: nessuna azione")
check(guardia.valuta(audio: 0.1, controllo: 6, now: al(5)).isEmpty, "un ritardo solo non basta")
check(guardia.valuta(audio: 0.1, controllo: 11, now: al(10)) == [.riavviaControlloAudio], "timer morto: riavviato in circa 10 s")
check(guardia.valuta(audio: 0.1, controllo: 0.2, now: al(15)).isEmpty, "dopo il riavvio: a posto")
check(guardia.valuta(audio: 9, controllo: nil, now: al(20)).isEmpty, "modalità musica disattivata: nil non è un guasto")
check(guardia.valuta(audio: 14, controllo: nil, now: al(25)) == [.riavviaMicrofono], "microfono muto: riavviato")
var assente = RegolaSentinella()
var riavvii: [Double] = []
for s in stride(from: 0.0, to: 300, by: 5) where assente.valuta(audio: 10, controllo: 0, now: al(s)) == [.riavviaMicrofono] { riavvii.append(s) }
check(riavvii.prefix(3) == [5, 15, 25] && riavvii.count <= 8, "microfono assente: tre tentativi, poi uno al minuto (\(riavvii))")
var intermittente = RegolaSentinella()
var tentativi: [Double] = []
// Il riavvio azzera il contatore dei secondi, ma l'audio non torna mai davvero.
var ultimoAvvio = 0.0
for s in stride(from: 5.0, to: 200, by: 5) where !intermittente.valuta(audio: s - ultimoAvvio, controllo: 0, now: al(s)).isEmpty { ultimoAvvio = s; tentativi.append(s) }
check(tentativi.count <= 6, "avvii riusciti senza audio: anche qui si dirada (\(tentativi))")
check(RegolaAscoltoMusica.riapre(sveglio: false, attendeConferma: true, haChiesto: true, secondiDallAscolto: 900), "conferma a riposo: il microfono si apre")
check(!RegolaAscoltoMusica.riapre(sveglio: false, attendeConferma: false, haChiesto: true, secondiDallAscolto: 5), "a riposo senza conferma resta chiuso")
check(RegolaAscoltoMusica.riapre(sveglio: true, attendeConferma: false, haChiesto: true, secondiDallAscolto: 5), "domanda in conversazione: si riapre")
check(!RegolaAscoltoMusica.chiudeSenzaParole(secondi: 20, attendeConferma: true), "la conferma resta aperta oltre 8 s")
check(RegolaAscoltoMusica.chiudeSenzaParole(secondi: 8.5, attendeConferma: false), "senza parole si chiude")

// Richiamo capito solo da Apple, richiesta presa da Whisper
check(TextRules.mergeWake(apple: "Sveglia Jarvis apri cloud code", whisper: "Zvillagy Jarvis, apri Claude Code.") == "Sveglia Jarvis, Apri Claude Code.", "richiamo di Apple, richiesta di Whisper")
check(TextRules.mergeWake(apple: "Sveglia Jarvis apri cloud code", whisper: "Zvillagy, apri Claude Code.") == nil, "Whisper senza nome: resta Apple")
check(TextRules.mergeWake(apple: "Sveglia Jarvis", whisper: "Zviede Jarvis") == nil, "solo richiamo: resta Apple")
check(TextRules.mergeWake(apple: "Sveglia Jarvis che tempo fa domani", whisper: "Zvillagy Jarvis, grazie a tutti") == nil, "richieste diverse: resta Apple")
// Centro di controllo a voce
check(TextRules.controlCenterRequest(TextRules.normalize("Jarvis, ingrandisci il centro di controllo")) == .maximize, "ingrandisci")
check(TextRules.controlCenterRequest(TextRules.normalize("Apri il centro di controllo")) == .open, "apri")
check(TextRules.controlCenterRequest(TextRules.normalize("Apri il centro di controllo a tutto schermo")) == .maximize, "apri a tutto schermo")
check(TextRules.controlCenterRequest(TextRules.normalize("Rimpicciolisci il centro di controllo, grazie")) == .restore, "rimpicciolisci")
check(TextRules.controlCenterRequest(TextRules.normalize("Apri il centro di controllo e leggimi i punti")) == nil, "richiesta composta: a Claude")
check(TextRules.controlCenterRequest(TextRules.normalize("Ingrandisci la pagina")) == nil, "altro ingrandimento")

if failed > 0 { exit(1) }
print("Swift: tutte le prove superate")
