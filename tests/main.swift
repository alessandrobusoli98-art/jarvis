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

// Trascrizione che riparte dopo una pausa
check(TextRules.isRestart(previous: "facciamo così apri il sito di Esempio", current: "e poi controlla",
                          previousStart: 0.2, currentStart: 4.1), "ripartenza con salto di tempo")
check(TextRules.isRestart(previous: "facciamo così apri il sito di Esempio e controlla la home", current: "poi scrivi",
                          previousStart: 0, currentStart: 0), "ripartenza senza tempi: testo molto più corto")
check(!TextRules.isRestart(previous: "facciamo così apri", current: "facciamo così apri il sito",
                           previousStart: 0.2, currentStart: 0.2), "trascrizione che si allunga")
check(!TextRules.isRestart(previous: "fatti così", current: "facciamo così",
                           previousStart: 0.2, currentStart: 0.25), "correzione delle prime parole")

// Compiti nella risposta del coordinatore
let answer = """
Ricevuto, Signore: due compiti. Avvio gli agenti.
<task titolo="Analisi SEO Esempio">
Analizza il sito.
Consegna un rapporto.
</task>
<task titolo="Bozza mail">Prepara la bozza.</task>
<task titolo="Iscrizione Scala" schermo="sì">Crea l'account.</task>
<annulla>t3, t4</annulla>
"""
let parsed = TextRules.parseTasks(answer)
check(parsed.tasks == [.init(title: "Analisi SEO Esempio", brief: "Analizza il sito.\nConsegna un rapporto."),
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
check(TextRules.silenceWait(for: "Apri il sito di Esempio e poi controlla la home", base: base, expectingAnswer: false) == base, "parlato libero: pausa piena")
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

if failed > 0 { exit(1) }
print("Swift: tutte le prove superate")
