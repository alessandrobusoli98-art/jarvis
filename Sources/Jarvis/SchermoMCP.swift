import Foundation

/// Server MCP (Streamable HTTP, risposte JSON) sul canale locale di Jarvis: `claude -p` vi trova gli strumenti
/// `guarda` e `agisci` come mcp__jarvis__guarda e mcp__jarvis__agisci. Solo Jarvis e gli agenti con schermo="sì"
/// ricevono questo server (ClaudeBridge.mcpConfig), così lo schermo ha un solo utilizzatore alla volta.
enum SchermoMCP {
    static let nomeServer = "jarvis"

    static let istruzioni = """
        Occhi e mani di Jarvis sullo schermo del Mac dell'utente. Usali solo quando serve davvero l'interfaccia \
        grafica: se un connettore, un comando o un file arrivano allo stesso risultato, preferisci quelli. \
        Ciclo: guarda → agisci (che restituisce già la nuova immagine) → agisci… fino al risultato.
        """

    static let strumenti: [[String: Any]] = [
        [
            "name": "guarda",
            "description": """
                Fotografa lo schermo (senza le finestre di Jarvis) e legge l'app in primo piano: restituisce l'immagine \
                e la tabella numerata dei suoi elementi (pulsanti, campi, link, celle, voci di menu) con il centro in \
                pixel dell'immagine. Usalo prima di agire, quando non sai cosa c'è sullo schermo.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "app": ["type": "string", "description": "Nome o bundle id dell'app da leggere. Predefinita: quella in primo piano."],
                    "dietro": [
                        "type": "boolean",
                        "description": "Fotografa solo le finestre dell'app, anche se coperte da quelle dell'utente (la avvia in secondo piano se è chiusa). Vuole app. Predefinito: true per le sessioni esterne con app indicata, altrimenti false.",
                    ],
                ],
            ] as [String: Any],
        ],
        [
            "name": "agisci",
            "description": """
                Esegue sullo schermo uno o più comandi, uno per riga, poi restituisce la nuova immagine con la tabella \
                aggiornata (basta questo: non serve chiamare guarda dopo). Coordinate in pixel dell'ultima immagine.
                Comandi:
                press #N            preme l'elemento N della tabella via accessibilità (il puntatore dell'utente non si \
                muove): preferiscilo ai clic
                type #N "testo"     scrive nel campo N        focus #N    mette il fuoco sul campo N
                click X Y [right] [x2]   double X Y   drag X1 Y1 X2 Y2   move X Y
                scroll X Y DX DY    DY positivo = giù; 120 ≈ tre righe
                type "testo"        scrive nel campo che ha il fuoco
                press cmd+t | press return | press escape | press cmd+shift+tab   (cmd, control, option, shift)
                open "Safari"       apre o porta davanti un'app, una cartella o un indirizzo web
                wait 500            aspetta in millisecondi (massimo 10000)
                Al primo errore si ferma e lo dice. Le azioni irreversibili (inviare, eliminare, pagare, inserire una \
                password) chiedono da sole un sì all'utente (a voce o con i pulsanti Sì / \
                No sul reattore di Jarvis): tu non chiederlo. Se il risultato dice NON eseguito, \
                l'utente ha detto no: non riprovare per altre vie. L'utente ferma tutto premendo Esc due volte.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "comandi": ["type": "string", "description": "Una o più righe di comando."],
                    "app": ["type": "string", "description": "App su cui agire (nome o bundle id). Predefinita: quella dell'ultima immagine."],
                    "modo": [
                        "type": "string", "enum": ["sfondo", "mouse", "dietro"],
                        "description": "sfondo: agisce dentro l'app senza spostare il puntatore né rubare la tastiera all'utente. dietro: come sfondo, ma sull'app anche se è coperta dalle finestre dell'utente, che continua a lavorare davanti; open apre indirizzi e app senza portarli davanti; vuole app. mouse: mouse e tastiera veri, per trascinamenti, tele, giochi o pagine che ignorano l'accessibilità (la finestra deve essere davanti). Predefinito: dietro per le sessioni esterne con app indicata, altrimenti sfondo.",
                    ],
                    "guarda_dopo": ["type": "boolean", "description": "Restituisce la nuova immagine dopo i comandi (predefinito true)."],
                ],
                "required": ["comandi"],
            ] as [String: Any],
        ],
    ]

    /// Una richiesta JSON-RPC. `rispondi(nil)` = notifica (nessuna risposta, HTTP 202).
    static func gestisci(_ req: [String: Any], agente: String, schermo: Schermo, rispondi: @escaping ([String: Any]?) -> Void) {
        guard let id = req["id"] else { rispondi(nil); return }
        let metodo = req["method"] as? String ?? ""
        let params = req["params"] as? [String: Any] ?? [:]
        func ok(_ result: [String: Any]) { rispondi(["jsonrpc": "2.0", "id": id, "result": result]) }
        func ko(_ code: Int, _ msg: String) { rispondi(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": msg]]) }

        switch metodo {
        case "initialize":
            ok([
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": nomeServer, "version": "1.0"],
                "instructions": istruzioni,
            ])
        case "ping":
            ok([:])
        case "tools/list":
            ok(["tools": strumenti])
        case "tools/call":
            let nome = params["name"] as? String ?? ""
            let arg = params["arguments"] as? [String: Any] ?? [:]
            let fine: (Schermo.Risposta) -> Void = { r in ok(risultato(r)) }
            switch nome {
            case "guarda":
                // Sessioni esterne: con un'app indicata si lavora dietro le finestre dell'utente, salvo dietro=false.
                let app = arg["app"] as? String
                let dietro = (arg["dietro"] as? Bool) ?? (CanaleEsterno.èEsterno(agente) && app != nil)
                schermo.guarda(app: app, dietro: dietro, completion: fine)
            case "agisci":
                guard let comandi = arg["comandi"] as? String, !comandi.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    ok(risultato(Schermo.Risposta(testo: "Manca il parametro comandi.", errore: true)))
                    return
                }
                let app = arg["app"] as? String, modo = arg["modo"] as? String
                let dietro = modo == "dietro" || (modo == nil && CanaleEsterno.èEsterno(agente) && app != nil)
                schermo.agisci(comandi: comandi, app: app, mouse: modo == "mouse", dietro: dietro,
                               guardaDopo: arg["guarda_dopo"] as? Bool ?? true, agente: agente, completion: fine)
            default:
                ko(-32602, "Strumento sconosciuto: \(nome)")
            }
        default:
            ko(-32601, "Metodo non supportato: \(metodo)")
        }
    }

    static func risultato(_ r: Schermo.Risposta) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": r.testo]]
        if let j = r.jpeg { content.append(["type": "image", "data": j.base64EncodedString(), "mimeType": "image/jpeg"]) }
        return ["content": content, "isError": r.errore]
    }
}
