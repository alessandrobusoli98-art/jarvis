#!/usr/bin/env python3
"""Ponte MCP (stdio) verso lo schermo di Jarvis, per le sessioni di Claude Code avviate fuori da Jarvis.

Registrazione (una volta):
    claude mcp add --scope user schermo -- /usr/bin/python3 ~/Developer/jarvis/scripts/schermo-mcp.py
Gli strumenti arrivano come mcp__schermo__guarda e mcp__schermo__agisci.

Funziona solo se Jarvis è acceso con `"schermoEsterno": true` in ~/.jarvis/config.json: a ogni avvio Jarvis
scrive porta e token in ~/.jarvis/schermo-esterno.json (permessi 600), che questo ponte rilegge a ogni richiesta.
Il token vale solo per guarda e agisci. Le azioni irreversibili chiedono un sì con i pulsanti Sì / No sul reattore di Jarvis.
Solo libreria standard: gira con /usr/bin/python3.
"""
import json
import os
import sys
import threading
import urllib.error
import urllib.request

HOME = os.path.expanduser("~")
CANALE = os.path.join(HOME, ".jarvis", "schermo-esterno.json")
CACHE = os.path.join(HOME, ".jarvis", "schermo-strumenti.json")
TIMEOUT = 620  # agisci può aspettare fino a ~10 minuti la risposta alla finestra di conferma

ISTRUZIONI = (
    "Occhi e mani sullo schermo del Mac dell'utente, tramite Jarvis (Freefall). Usali quando serve davvero "
    "l'interfaccia grafica (siti con login, console web, app senza API): se un comando, un file o un connettore "
    "arrivano allo stesso risultato, preferisci quelli. Ciclo: guarda → agisci (restituisce già la nuova immagine) "
    "→ agisci… fino al risultato. Le azioni irreversibili chiedono da sole un sì all'utente con i pulsanti Sì / No "
    "sul reattore di Jarvis; se il risultato dice NON eseguito, non riprovare per altre vie. L'utente ferma tutto con Esc due volte."
)

SPENTO = (
    "Jarvis non è raggiungibile: avvialo (widget Jarvis) e verifica che ~/.jarvis/config.json contenga "
    '"schermoEsterno": true. Poi riprova.'
)

_out = threading.Lock()


def sessione():
    nome = os.path.basename(os.getcwd()) or "~"
    entry = os.environ.get("CLAUDE_CODE_ENTRYPOINT", "")
    dove = "VS Code" if "vscode" in entry or os.environ.get("TERM_PROGRAM") == "vscode" else "Claude Code"
    # Le intestazioni HTTP viaggiano in latin-1: i byte UTF-8 arrivano intatti a Jarvis, che le legge in UTF-8.
    return f"{dove}, {nome}".encode("utf-8").decode("latin-1")


SESSIONE = sessione()


def scrivi(msg):
    with _out:
        sys.stdout.write(json.dumps(msg, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def errore(req_id, testo):
    return {"jsonrpc": "2.0", "id": req_id, "result": {"content": [{"type": "text", "text": testo}], "isError": True}}


def inoltra(req):
    """Manda la richiesta a Jarvis. Restituisce la risposta JSON-RPC, oppure None se Jarvis è spento."""
    try:
        with open(CANALE, encoding="utf-8") as f:
            canale = json.load(f)
        url = f"http://127.0.0.1:{int(canale['port'])}/mcp"
        token = str(canale["token"])
    except (OSError, ValueError, KeyError):
        return None
    dati = json.dumps(req).encode("utf-8")
    r = urllib.request.Request(url, data=dati, method="POST", headers={
        "Content-Type": "application/json",
        "Accept": "application/json",
        "X-Jarvis-Esterno": token,
        "X-Jarvis-Sessione": SESSIONE,
    })
    try:
        with urllib.request.urlopen(r, timeout=TIMEOUT) as resp:
            corpo = resp.read()
    except urllib.error.HTTPError as e:
        if e.code == 403:
            return errore(req.get("id"), "Jarvis ha rifiutato il token: è stato riavviato senza "
                          '"schermoEsterno": true, oppure il file del canale è vecchio. Riavvia Jarvis.')
        return errore(req.get("id"), f"Jarvis ha risposto HTTP {e.code}.")
    except (urllib.error.URLError, OSError):
        return None
    return json.loads(corpo) if corpo else None


def gestisci(req):
    req_id = req.get("id")
    metodo = req.get("method", "")
    if req_id is None:
        return  # notifica: nessuna risposta
    if metodo == "initialize":
        versione = (req.get("params") or {}).get("protocolVersion") or "2025-06-18"
        scrivi({"jsonrpc": "2.0", "id": req_id, "result": {
            "protocolVersion": versione,
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": {"name": "schermo", "version": "1.0"},
            "instructions": ISTRUZIONI,
        }})
        return
    if metodo == "ping":
        scrivi({"jsonrpc": "2.0", "id": req_id, "result": {}})
        return
    if metodo == "tools/list":
        risposta = inoltra(req)
        strumenti = (risposta or {}).get("result", {}).get("tools")
        if strumenti:
            try:
                with open(CACHE, "w", encoding="utf-8") as f:
                    json.dump(strumenti, f, ensure_ascii=False)
            except OSError:
                pass
        else:
            # Jarvis spento all'avvio della sessione: gli strumenti restano visibili e rispondono quando torna.
            try:
                with open(CACHE, encoding="utf-8") as f:
                    strumenti = json.load(f)
            except (OSError, ValueError):
                strumenti = []
        scrivi({"jsonrpc": "2.0", "id": req_id, "result": {"tools": strumenti}})
        return
    if metodo == "tools/call":
        scrivi(inoltra(req) or errore(req_id, SPENTO))
        return
    scrivi({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Metodo non supportato: {metodo}"}})


def main():
    for riga in sys.stdin:
        riga = riga.strip()
        if not riga:
            continue
        try:
            req = json.loads(riga)
        except ValueError:
            continue
        # Un thread per richiesta: un agisci in attesa di conferma non blocca ping e altre chiamate.
        threading.Thread(target=gestisci, args=(req,), daemon=True).start()


if __name__ == "__main__":
    main()
