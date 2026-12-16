#!/usr/bin/env python3
"""Hook PreToolUse di Jarvis.

Regola: Jarvis agisce come l'utente. Browser, schermo, clic, app, file, comandi
passano subito. Si chiede un sì o un no a voce solo per le azioni sensibili:
inviare o pubblicare qualcosa a nome dell'utente, spendere soldi o crediti,
cancellare in modo irreversibile, toccare credenziali o configurazioni di sistema.

La domanda la fa l'app Jarvis (127.0.0.1:$JARVIS_PORT). Se l'utente ha detto
"senza chiedere conferma" per la richiesta in corso, l'app approva da sola.
"""
import json
import os
import re
import sys
import urllib.request

HOME = os.path.expanduser("~")


def decide(decision, reason):
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": decision,
        "permissionDecisionReason": reason,
    }}))
    sys.exit(0)


def load_config():
    try:
        with open(os.path.join(HOME, ".jarvis", "config.json")) as f:
            return json.load(f)
    except Exception:
        return {}


def short(text, n=90):
    text = " ".join(str(text).split())
    return text if len(text) <= n else text[: n - 1] + "…"


# --- MCP / connettori: parole che indicano un effetto verso l'esterno o una spesa ---
SEND_WORDS = ("send", "reply", "forward", "post", "publish", "share", "invite", "tiktok_prepare_publish")
MONEY_WORDS = ("buy", "purchase", "pay", "transfer", "rent", "checkout", "order", "subscribe",
               "generate", "upscale", "gpu_job_start", "execute_preset", "deploy_website")
DESTROY_WORDS = ("delete", "trash", "remove", "archive", "unpublish", "cancel", "rollback",
                 "promote", "pause_project", "revoke", "disable", "spam")
SERVER_LABELS = {"claude_ai_Gmail": "Gmail", "claude_ai_Google_Drive": "Google Drive",
                 "claude_ai_ClickUp": "ClickUp", "plugin_vercel_vercel": "Vercel"}

# --- Bash: solo questi schemi richiedono conferma; tutto il resto passa ---
BASH_RULES = [
    (r"\bfind\b[\s\S]*\s(-delete\b|-exec\s+(rm|unlink|shred)\b)|xargs\s+(-\S+\s+)*rm\b", "eliminare dei file"),
    (r"shutil\.rmtree|os\.(remove|unlink|rmdir|removedirs)\b|\.unlink\(|\.rmdir\(|fs\.(rm|rmSync|unlink|unlinkSync)\b", "eliminare dei file"),
    (r"\bcurl\b[^;|\n]*\s(-d|--data(-\w+)?|-F|--form(-string)?|--json|-T|--upload-file)[\s=][\s\S]*(api\.|hooks\.)", "inviare dati a un servizio esterno"),
    (r"\bcurl\b[\s\S]*(api\.|hooks\.)[^;|\n]*\s(-d|--data(-\w+)?|-F|--form(-string)?|--json|-T|--upload-file)[\s=]", "inviare dati a un servizio esterno"),
    (r"(^|[;&|\s])sudo\s", "eseguire un comando come amministratore"),
    (r"(^|[;&|\s])(rm|rmdir|unlink|shred|srm)\s", "eliminare dei file"),
    (r"(^|[;&|\s])trash\s|move .* to trash|delete (every|file|folder)|\bempty trash\b", "eliminare dei file"),
    (r"(^|[;&|\s])(diskutil\s+(erase|partition|unmount)|dd\s|mkfs|newfs)", "intervenire su un disco"),
    (r"(^|[;&|\s])(shutdown|reboot|halt)\b|restart\b.*system events|shut down", "spegnere o riavviare il Mac"),
    (r"git\s+push|git\s+reset\s+--hard|git\s+clean\s+-[a-z]*f|git\s+branch\s+-D", "modificare il repository remoto o perdere modifiche"),
    (r"(vercel|netlify|firebase|fly|railway)\b.*(--prod|deploy)|npm\s+publish|pnpm\s+publish|gh\s+(pr\s+merge|release\s+create|repo\s+delete)", "pubblicare o fare un deploy"),
    (r"(^|[;&|\s])security\s+(find|delete|add)-|keychain", "accedere alle password del Portachiavi"),
    (r"tell application \"(Mail|Messages|Messaggi|WhatsApp|Telegram|Slack)\"[\s\S]*\bsend\b", "inviare un messaggio"),
    (r"curl\b[\s\S]*-X\s*(POST|PUT|PATCH|DELETE)[\s\S]*(api\.|hooks\.)", "inviare dati a un servizio esterno"),
    (r"(^|[;&|\s])(launchctl\s+(load|bootstrap|unload|remove)|crontab\s)", "modificare i servizi di avvio"),
    (r"(^|[;&|\s])(chmod|chown)\s+-R\s", "cambiare i permessi di intere cartelle"),
]

PROTECTED_PATHS = (
    os.path.join(HOME, ".ssh"), os.path.join(HOME, ".zshrc"), os.path.join(HOME, ".zprofile"),
    os.path.join(HOME, ".bash_profile"), os.path.join(HOME, ".gitconfig"),
    os.path.join(HOME, ".claude", "settings.json"), os.path.join(HOME, ".jarvis"),
    os.path.join(HOME, "Library", "LaunchAgents"), "/etc", "/Library", "/System", "/usr",
)


def classify_bash(inp):
    cmd = inp.get("command") or ""
    # Conferma chiesta esplicitamente dall'agente (iscrizioni, moduli inviati a nome dell'utente).
    m = re.search(r"JARVIS_CONFERMA:\s*([^\"\n]+)", cmd)
    if m:
        return short(m.group(1).strip().rstrip("'").strip(), 140)
    for pattern, label in BASH_RULES:
        if re.search(pattern, cmd, re.IGNORECASE):
            desc = inp.get("description")
            return f"{label}" + (f": {short(desc, 80)}" if desc else "")
    return None


def classify_mcp(tool, inp, cfg=None):
    parts = tool.split("__")
    server = parts[1] if len(parts) > 2 else ""
    name = parts[-1].lower()
    # Connettori con nomi personali ("claude_ai_Mario_Rossi" → "Higgsfield"): "serverLabels" in config.json.
    labels = {**SERVER_LABELS, **((cfg or {}).get("serverLabels") or {})}
    label = labels.get(server, server.replace("claude_ai_", "").replace("plugin_", "").replace("_", " "))

    if "gmail" in server.lower() and name in ("send_message", "reply", "forward"):
        to = inp.get("to") or inp.get("recipients") or ""
        if isinstance(to, list):
            to = ", ".join(map(str, to))
        subject = inp.get("subject") or ""
        action = {"send_message": "inviare la mail", "reply": "inviare la risposta", "forward": "inoltrare la mail"}[name]
        bits = [action]
        if to:
            bits.append(f"a {short(to, 60)}")
        if subject:
            bits.append(f"con oggetto {short(subject, 60)}")
        return " ".join(bits)
    if "gmail" in server.lower() and name in ("create_draft", "update_draft"):
        return None
    if any(w in name for w in SEND_WORDS):
        return f"inviare o condividere tramite {label} ({name.replace('_', ' ')})"
    if any(w in name for w in MONEY_WORDS):
        return f"spendere crediti o denaro su {label} ({name.replace('_', ' ')})"
    if any(w in name for w in DESTROY_WORDS):
        return f"eliminare o annullare su {label} ({name.replace('_', ' ')})"
    return None


def classify(tool, inp, cfg):
    """None = esegui subito; altrimenti la frase da pronunciare dopo "devo ..."."""
    if tool in cfg.get("alwaysAskTools", []):
        return f"usare lo strumento {tool}"
    if tool in cfg.get("autoAllowTools", []):
        return None
    if tool == "AskUserQuestion":
        decide("deny", "In modalità vocale fai la domanda a voce, nel testo della risposta.")
    if tool == "Bash":
        return classify_bash(inp)
    if tool in ("Write", "Edit", "NotebookEdit"):
        path = os.path.realpath(os.path.expanduser(inp.get("file_path") or inp.get("notebook_path") or ""))
        if path.startswith(PROTECTED_PATHS) or os.path.basename(path).startswith(".env"):
            return f"modificare il file di sistema {os.path.basename(path) or path}"
        return None
    if tool.startswith("mcp__jarvis__"):
        # Schermo (Freefall): le conferme le chiede l'app stessa, che sa quale pulsante sta per premere.
        return None
    if tool.startswith("mcp__"):
        return classify_mcp(tool, inp, cfg)
    return None


def ask_jarvis(action, tool):
    port = os.environ.get("JARVIS_PORT")
    token = os.environ.get("JARVIS_TOKEN", "")
    if not port:
        decide("deny", "Canale di conferma vocale non disponibile.")
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}/approve",
        data=json.dumps({"action": action, "tool": tool,
                         "agent_id": os.environ.get("JARVIS_AGENT_ID", ""),
                         "agent": os.environ.get("JARVIS_AGENT", "")}).encode(),
        headers={"Content-Type": "application/json", "X-Jarvis-Token": token},
        method="POST",
    )
    try:
        # Coda di domande (più agenti) + "Sì o no?": l'attesa può essere lunga. Resta sotto i 600 s del timeout
        # dell'hook (ClaudeBridge.hookTimeoutSeconds) meno i 60 s di wait_gate, così decide sempre lo script.
        with urllib.request.urlopen(req, timeout=480) as resp:
            ans = json.load(resp)
    except Exception as e:  # noqa: BLE001
        decide("deny", f"Conferma vocale non riuscita ({e}).")
    if ans.get("allow"):
        decide("allow", ans.get("reason") or "Confermato a voce")
    decide("deny", ans.get("reason") or "Negato a voce dall'utente")


GATE = os.path.join(HOME, ".jarvis", "anticipo")


def wait_gate(gate=GATE, timeout=60.0, step=0.05):
    """Risposta preparata in anticipo (l'utente forse sta ancora parlando): nessuno strumento della
    sessione principale parte finché la frase non è confermata. Gli agenti non aspettano."""
    import time
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            with open(gate) as f:
                state = f.read().strip()
        except OSError:
            return
        if state == "cancel":
            decide("deny", "Richiesta annullata: l'utente non aveva finito di parlare.")
        time.sleep(step)


def main():
    try:
        data = json.load(sys.stdin)
    except Exception:
        decide("deny", "Richiesta di permesso illeggibile.")
    if not os.environ.get("JARVIS_AGENT_ID"):
        wait_gate()
    tool = data.get("tool_name", "")
    inp = data.get("tool_input") or {}
    action = classify(tool, inp, load_config())
    if action is None:
        decide("allow", "Azione ordinaria: eseguita come se la facesse l'utente")
    ask_jarvis(action, tool)


if __name__ == "__main__":
    main()
