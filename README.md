# Jarvis

Assistente vocale per macOS sopra Claude Code. Si accende e si spegne con un tocco sul widget **Jarvis** (Modifica widget → cerca "Jarvis"), oppure con un doppio clic su **Jarvis** sulla Scrivania. Resta attivo finché non dici "disattivati", tocchi di nuovo il widget o scegli *Disattiva Jarvis* dal menu ◉ nella barra.

## Come funziona
- **Ascolto**: riconoscimento vocale Apple in italiano, sul dispositivo. La frase resta aperta finché il microfono sente la tua voce e si chiude dopo `silenceSeconds` di silenzio. Se il riconoscimento riparte da zero dopo una pausa, il testo già detto viene conservato. Mentre detti, Jarvis non ti parla sopra. **Anticipo**: alla prima breve pausa (`speculateAfterSeconds`) la frase parte già verso Claude e la risposta si prepara in silenzio, voce compresa; se la frase si chiude identica Jarvis parla subito, se continui a parlare il turno viene interrotto e scartato (Claude riceve poi la frase completa con un avviso). Durante l'anticipo gli strumenti della sessione principale aspettano la conferma (file `~/.jarvis/anticipo`, letto da `hooks/approve.py`); gli agenti non sono toccati.
- **Cervello**: una sessione persistente di `claude -p` in stream-json. Usa l'abbonamento con cui Claude Code è autenticato, con memoria, connettori (Gmail, Drive, ClickUp…), skill e computer use già configurati.
- **Voce**: ElevenLabs frase per frase (scaricata in anticipo mentre la precedente suona); ripiego sulla voce di sistema.
- **Permessi**: hook `PreToolUse` (`hooks/approve.py`). La sola lettura passa da sola; comandi, scritture fuori da `~/Documents/Jarvis`, invii di mail, pubblicazioni e spese di crediti vengono chiesti a voce: "Signore, devo …. Procedo?" → sì / no. Silenzio o risposta poco chiara = negato.

## Compiti e agenti
Puoi dettare a flusso continuo anche più compiti di fila. Quando senti silenzio, Jarvis fa un recap breve con i nomi dei compiti e avvia un agente per ciascuno: una sessione `claude -p` separata con resoconto strutturato (`--json-schema`). Al massimo `maxParallelAgents` lavorano insieme, gli altri restano in coda. Puoi aggiungere lavoro mentre gli agenti girano. "Annulla il compito due" o "ferma tutto" li fermano; lo stesso fa il menu ◉ › *Ferma tutti gli agenti*.

Attorno al reattore orbita una sfera per agente: azzurra al lavoro, verde se concluso, rossa se fallito. I sottoagenti le girano attorno come satelliti, la verifica finale è la sfera dorata. A fine giro un agente verificatore controlla i risultati, poi si apre il **resoconto**: completati, da rivedere, da approfondire e, con *Dettagli*, l'analisi completa di ogni agente, i file prodotti e "Continua in Terminale" (`claude --resume`). I resoconti restano in `~/.jarvis/reports`; menu ◉ › *Ultimo resoconto* oppure `open jarvis://resoconto`. I file degli agenti finiscono in `~/Documents/Jarvis/Lavori/<data>/<id>-<titolo>`.

Le conferme a voce degli agenti dicono per quale compito servono ("Signore, per il compito X, devo …. Procedo?").

## Iscrizioni, moduli e password
I dati per compilare i moduli stanno in `~/.jarvis/profilo.txt` (chmod 600, fuori dal repository) e arrivano a Jarvis e agli agenti. Le regole:
- i dati mancanti non vengono inventati;
- si accettano solo i consensi obbligatori;
- prima di creare un account o accettare condizioni c'è un sì a voce (comando `JARVIS_CONFERMA:` intercettato dall'hook);
- le password le genera Safari con «Usa password complessa» e le salva nell'app Password con sito e nome utente; Claude non le vede mai;
- CAPTCHA e pagamenti restano all'utente.

I compiti con schermo e browser (`schermo="sì"`) lavorano uno alla volta.

## Schermo (Freefall)
Jarvis vede lo schermo e agisce nelle app con i componenti di [Freefall](https://github.com/walidboulanouar/freefall) (MIT), inclusi come sottomodulo in `freefall/` e collegati come pacchetto Swift (`FreefallCore`, `FreefallClient`). Il cervello resta Claude: niente chiavi API.
- **Strumenti per Claude**: l'app serve un server MCP `jarvis` sul canale locale dei permessi (`/mcp`, stesso token). `mcp__jarvis__guarda` restituisce l'immagine dello schermo (senza le finestre di Jarvis) e la tabella numerata dei controlli dell'app in primo piano; `mcp__jarvis__agisci` esegue comandi riga per riga (`press #N`, `type #N "…"`, `click X Y`, `scroll`, `press cmd+t`, `open "App"`…) e restituisce la nuova immagine. Li ricevono la sessione principale e solo gli agenti con `schermo="sì"` (`Sources/Jarvis/Schermo.swift`, `SchermoMCP.swift`).
- **In sfondo** (predefinito): i comandi agiscono dentro l'app via accessibilità, il puntatore dell'utente non si muove. Modo `mouse` per trascinamenti, tele e pagine che ignorano l'accessibilità. Il cursore compagno di Freefall mostra dove Jarvis sta agendo.
- **Conferme**: inviare, eliminare, pagare, disdire e scrivere una password chiedono un sì a voce, leggendo il nome del pulsante o del campo che sta per essere usato (`SicurezzaSchermo.swift`). L'hook lascia passare gli strumenti `mcp__jarvis__*`: la domanda la fa l'app.
- **Fermare**: Esc premuto due volte entro un secondo ferma tutto ciò che usa lo schermo (anche gli agenti). Col modo `mouse`, toccare mouse o tastiera interrompe.
- **Comandi istantanei** (`Istantanei.swift`), eseguiti in pochi millisecondi senza Claude: "scorri giù / su [un po', di cinque, di una pagina]", "pagina giù", "ancora", "scheda successiva / precedente", "ingrandisci", "rimpicciolisci", "premi invio", "premi comando T", "premi freccia giù", "clicca", "doppio clic", "clic destro", "digita …", "apri Safari", "apri la cartella download". Nel browser anche "nuova scheda", "torna indietro", "pagina successiva", "ricarica la pagina", "in cima", "in fondo", "cerca nella pagina". Una frase più lunga ("apri Safari e cerca il meteo") va a Claude come sempre.
- **Permessi**: Accessibilità e Registrazione schermo per Jarvis (Impostazioni di Sistema › Privacy e sicurezza). Se mancano, Jarvis apre la pagina giusta.
- **Aggiornare Freefall**: `git submodule update --remote freefall`, poi `./scripts/build.sh`.

## Riposo e risveglio
Acceso, Jarvis resta invisibile e ascolta solo "**sveglia Jarvis**" (anche con la richiesta nella stessa frase: "sveglia Jarvis, apri Safari"). Al posto di "Jarvis" vale anche "**J**" (detto "gei", trascritto J, Jay, Gei…): "sveglia J", "J, basta", "spegni J"; mentre parla, "J" da solo lo ferma come il nome intero. Allora compare il reattore e resta in conversazione; dopo 45 s di silenzio (`idleSleepSeconds`) o dicendo "dormi" torna a riposo. A riposo nulla di ciò che sente finisce nel registro. Nella barra dei menu: ◉ sveglio, ○ a riposo.

Il reattore si espande e si contrae col volume (la tua voce mentre ascolta, la sua mentre parla), diventa ambra quando chiede una conferma, si trascina dove vuoi e ricorda la posizione. Un clic la interrompe.

## Comandi vocali
- qualsiasi richiesta → Jarvis esegue
- "stop", "basta", "silenzio" → interrompe
- "sì" / "no" quando chiede conferma
- "disattivati", "spegniti" → spegne
- Clic sul reattore: interrompe la voce o il lavoro in corso.

## Configurazione (`~/.jarvis/config.json`)
| chiave | default | note |
|---|---|---|
| honorific | Signore | come ti chiama |
| model | "" | vuoto = default di Claude Code; `sonnet` risponde più in fretta |
| effort | medium | low per risposte più rapide |
| ttsProvider | elevenlabs | `system` per la voce di macOS |
| elevenLabsVoiceId | "" | ID della voce creata con Voice Design |
| elevenLabsModel | eleven_flash_v2_5 | `eleven_multilingual_v2` = più espressiva, più lenta |
| silenceSeconds | 2.5 | pausa che chiude il parlato libero (×1,8 se la frase è a metà); più corta solo per frasi chiaramente finite: sì/no atteso 0,8 s, «sveglia Jarvis» o «grazie»/«stop» 1,2 s, domanda compiuta 2 s |
| speculateAfterSeconds | 0.8 | pausa dopo cui la frase parte in anticipo verso Claude (0 = anticipo spento); ogni anticipo scartato è una richiesta a Claude in più |
| streamTTS | true | la voce neurale parte mentre l'mp3 arriva (false = aspetta il file intero); frasi brevi in cache in ~/Library/Caches/com.raiseyouraudience.jarvis/tts |
| autoAllowTools / alwaysAskTools | [] | eccezioni per l'hook dei permessi |
| maxParallelAgents | 4 | agenti che lavorano insieme |
| agentModel / agentEffort | "" / medium | modello ed effort degli agenti (vuoto = default di Claude Code) |
| agentTimeoutMinutes | 45 | oltre questo tempo un agente viene fermato |
| verifyAtEnd | true | verifica finale prima del resoconto |
| serverLabels | {} | nomi leggibili dei connettori MCP nelle domande a voce, per esempio `{"claude_ai_Mario_Rossi": "Higgsfield"}` |
| fishVoiceId | "" | ID della voce fish.audio |

File personali, fuori dal repository (chmod 600):
- `~/.jarvis/vocabolario.txt`: nomi propri che il riconoscimento deve aspettarsi (clienti, progetti, persone, cartelle), una voce per riga, `#` per i commenti. Si aggiungono a quelli generali fino al limite di 100 consigliato da Apple.
- `~/.jarvis/glossario.txt`: storpiature tipiche dei tuoi nomi propri ("Raia" è RYA…), aggiunte alle istruzioni di Jarvis.

Chiave ElevenLabs in `~/.jarvis/elevenlabs_key` (chmod 600) o nella variabile `ELEVENLABS_API_KEY`.

## Impronta vocale (interruzione solo con la voce dell'utente)
Mentre Jarvis parla, una frase sentita dal microfono lo interrompe solo se la voce somiglia all'impronta dell'utente: TV, altre persone e la voce di Jarvis dagli altoparlanti non lo fermano. Tutto in locale (`Sources/Jarvis/VoicePrint.swift`): modello ECAPA-TDNN di SpeechBrain (Apache-2.0) convertito in Core ML, ~20 ms a verifica su CPU; nessun audio lascia il Mac.
- Modello: `~/.jarvis/voce/ecapa.mlmodelc`, creato una volta con `scripts/speaker_model.py` (istruzioni in testa al file). Senza modello o senza impronta l'interruzione funziona come prima (qualunque voce).
- Registrazione: dire "Jarvis, registra la mia voce" (o menu ○ › Registra la mia voce), poi dopo il segnale parlare normalmente per ~25 s, senza TV. Impronta in `~/.jarvis/voce/impronta.json` (chmod 600). "Dimentica la mia voce" la cancella.
- Soglia: `voiceThreshold` in `config.json` (predefinita 0.4; più alta = più severo), riletta a ogni verifica. Il registro scrive la somiglianza di ogni tentativo ("voce sopra Jarvis: somiglianza …"): se Jarvis non si ferma per l'utente abbassarla (0.3), se si ferma per la TV alzarla (0.5). `voiceEnrollSeconds` = durata della registrazione.
- Prova: `scripts/test_voiceprint.sh CARTELLA_WAV`.

## Voce
Voce sintetica originale, creata con ElevenLabs **Voice Design** (non un clone del doppiatore). Prompt:

> A mature Italian man in his late forties with a warm, slightly deep baritone voice. Flawless standard Italian diction, like a stage-trained narrator. Calm, refined, authoritative and reassuring, with a measured pace and a hint of dry, elegant wit. Studio-quality recording, close microphone, no background noise.

Testo di anteprima consigliato: "Buonasera, Signore. Ho preparato la bozza della mail e ho aperto il calendario. Se mi permette un'osservazione, la riunione delle quindici sembra ottimista."

## Build
```
./scripts/build.sh     # xcodegen + xcodebuild: app e widget, installa in /Applications, collegamento sulla Scrivania
```
Il widget (`Widget/JarvisWidget.swift`) apre `jarvis://toggle`; lo stato acceso/spento lo scrive l'app nell'App Group `57T4QPB58Z.com.raiseyouraudience.jarvis` (`Shared/StatoJarvis.swift`).
Registro: `~/.jarvis/logs/jarvis.log`.

Scorciatoia ⌥⌘J: interrompe, sveglia o mette a riposo. A voce, "vai in stand-by" (anche "No Jarvis, standby", "J stand by") fa come ⌥⌘J verso il riposo: tace, scarta il turno in corso e si nasconde. Prove: `./scripts/test.sh`.
