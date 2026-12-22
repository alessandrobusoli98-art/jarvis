#!/usr/bin/env python3
"""Hook PreToolUse di Jarvis.

Regola: Jarvis agisce come l'utente. Browser, schermo, clic, app, file, comandi
passano subito. Si chiede un sì o un no a voce solo per le azioni sensibili:
inviare o pubblicare qualcosa a nome dell'utente (mail e messaggi sempre, anche
se l'utente ha detto di non chiedere conferma), spendere soldi o crediti,
toccare credenziali o configurazioni di sistema, e cancellare o sovrascrivere
file importanti: documenti (PDF, Word, Excel…), video, file di progetti grafici,
archivi personali (Scrivania, Documenti, Immagini, Filmati, iCloud, dischi
esterni fuori dai progetti di codice). File di lavoro, codice, build, cache e
file temporanei si modificano, sovrascrivono e cancellano senza chiedere.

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
    (r"\bcurl\b[^;|\n]*\s(-d|--data(-\w+)?|-F|--form(-string)?|--json|-T|--upload-file)[\s=][\s\S]*(api\.|hooks\.)", "inviare dati a un servizio esterno"),
    (r"\bcurl\b[\s\S]*(api\.|hooks\.)[^;|\n]*\s(-d|--data(-\w+)?|-F|--form(-string)?|--json|-T|--upload-file)[\s=]", "inviare dati a un servizio esterno"),
    (r"(^|[;&|\s])sudo\s", "eseguire un comando come amministratore"),
    (r"(^|[;&|\s])(diskutil\s+(erase|partition|unmount)|dd\s|mkfs|newfs)", "intervenire su un disco"),
    (r"(^|[;&|\s])(shutdown|reboot|halt)\b|restart\b.*system events|shut down", "spegnere o riavviare il Mac"),
    (r"git\s+push|git\s+reset\s+--hard|git\s+clean\s+-[a-z]*f|git\s+branch\s+-D", "modificare il repository remoto o perdere modifiche"),
    (r"(vercel|netlify|firebase|fly|railway)\b.*(--prod|deploy)|npm\s+publish|pnpm\s+publish|gh\s+(pr\s+merge|release\s+create|repo\s+delete)", "pubblicare o fare un deploy"),
    (r"(^|[;&|\s])security\s+(find|delete|add)-|keychain", "accedere alle password del Portachiavi"),
    (r"curl\b[\s\S]*-X\s*(POST|PUT|PATCH|DELETE)[\s\S]*(api\.|hooks\.)", "inviare dati a un servizio esterno"),
    (r"(^|[;&|\s])(launchctl\s+(load|bootstrap|unload|remove)|crontab\s)", "modificare i servizi di avvio"),
    (r"(^|[;&|\s])(chmod|chown)\s+-R\s", "cambiare i permessi di intere cartelle"),
    (r"\bempty trash\b|svuota[^\n]*cestino", "svuotare il Cestino"),
]

# Mail e messaggi: chiedono sempre, anche quando l'utente ha detto "senza chiedere conferma".
MESSAGE_RULE = (r"tell application \"(Mail|Messages|Messaggi|WhatsApp|Telegram|Slack)\"[\s\S]*\bsend\b", "inviare un messaggio")

# --- Cancellare o sovrascrivere: si chiede solo per i file importanti ---
DOC_VIDEO_EXT = {
    "pdf", "doc", "docx", "pages", "odt", "rtf", "xls", "xlsx", "numbers", "ods", "ppt", "pptx", "key", "odp",
    "mp4", "mov", "m4v", "avi", "mkv", "webm", "mts", "m2ts", "braw", "r3d", "prproj", "fcpbundle", "aep",
    "psd", "psb", "ai", "indd", "idml", "sketch", "fig", "afdesign", "afphoto", "blend", "eps",
}
PHOTO_EXT = {"jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf"}
# Cartelle di lavoro rigenerabili: dentro queste tutto si cancella senza chiedere.
JUNK_DIRS = {
    "node_modules", ".next", ".nuxt", ".svelte-kit", ".turbo", ".vercel", ".cache", ".parcel-cache", "dist", "build",
    "out", ".build", "DerivedData", ".venv", "venv", "__pycache__", ".pytest_cache", ".mypy_cache", "coverage",
    "target", "Pods", ".gradle", "tmp", ".tmp", "temp",
}
PROJECT_MARKERS = (".git", "package.json", "Package.swift", "project.yml", "pyproject.toml", "Cargo.toml", "go.mod",
                   "Gemfile", "composer.json", "requirements.txt", "deno.json", "pnpm-workspace.yaml")
SAFE_ROOTS = ("/tmp/", "/private/tmp/", "/private/var/folders/", "/var/folders/",
              os.path.join(HOME, "Library", "Caches") + "/", os.path.join(HOME, "Library", "Developer") + "/")
# Archivi personali: fuori dai progetti di codice ogni file qui conta (i Download solo per tipo di file).
PERSONAL_ROOTS = tuple(os.path.join(HOME, d) for d in (
    "Desktop", "Documents", "Pictures", "Movies", "Music", ".Trash",
    os.path.join("Library", "Mobile Documents"), os.path.join("Library", "CloudStorage"))) + ("/Volumes/",)
TOP_FOLDERS = {HOME, os.path.join(HOME, "Downloads")} | {r.rstrip("/") for r in PERSONAL_ROOTS}
DELETE_CMDS = {"rm", "rmdir", "unlink", "shred", "srm", "trash"}

PROTECTED_PATHS = (
    os.path.join(HOME, ".ssh"), os.path.join(HOME, ".zshrc"), os.path.join(HOME, ".zprofile"),
    os.path.join(HOME, ".bash_profile"), os.path.join(HOME, ".gitconfig"),
    os.path.join(HOME, ".claude", "settings.json"), os.path.join(HOME, ".jarvis"),
    os.path.join(HOME, "Library", "LaunchAgents"), "/etc", "/Library", "/System", "/usr",
)


def ext(path):
    return os.path.splitext(path)[1].lower().lstrip(".")


def in_project(path):
    """Il file sta dentro un progetto di codice (cartella con .git, package.json, Package.swift…)."""
    d = path if os.path.isdir(path) else os.path.dirname(path)
    while d and d not in ("/", HOME, "/Volumes"):
        try:
            names = set(os.listdir(d))
        except OSError:
            names = set()
        if names.intersection(PROJECT_MARKERS) or any(n.endswith(".xcodeproj") for n in names):
            return True
        d = os.path.dirname(d)
    return False


def importance(path):
    """Perché cancellare o sovrascrivere `path` va chiesto all'utente; None se è un file di lavoro."""
    p = os.path.realpath(os.path.expanduser(path))
    if not os.path.lexists(p):
        return None
    if p.rstrip("/") in TOP_FOLDERS:
        return "una cartella personale intera"
    if p.startswith(PROTECTED_PATHS):
        return "un file di sistema o di configurazione"
    if p.startswith(SAFE_ROOTS) or JUNK_DIRS.intersection(p.split("/")):
        return None
    personal = p.startswith(PERSONAL_ROOTS) and not in_project(p)
    if not os.path.isdir(p):
        e = ext(p)
        if e in DOC_VIDEO_EXT:
            return "un documento o un video"
        if personal:
            return "un file del suo archivio personale"
        if e in PHOTO_EXT and not in_project(p):
            return "una foto"
        return None
    if personal:
        return "una cartella del suo archivio personale"
    seen = 0
    for root, dirs, files in os.walk(p):
        dirs[:] = [d for d in dirs if d not in JUNK_DIRS and d != ".git"]
        for f in files:
            seen += 1
            if ext(f) in DOC_VIDEO_EXT:
                return "una cartella con documenti o video"
        if seen > 20000:
            return "una cartella molto grande"
    return None


def split_commands(cmd):
    import shlex
    for part in re.split(r"&&|\|\||;|\n|\|", cmd):
        try:
            words = shlex.split(part, comments=False, posix=True)
        except ValueError:
            words = part.split()
        while words and (words[0] in ("sudo", "command", "env", "nohup", "time") or "=" in words[0]):
            words = words[1:]
        if words:
            yield words


def expand_targets(args, cwd):
    import glob
    out = []
    for a in args:
        a = a.replace("$HOME", HOME).replace("${HOME}", HOME)
        if "$" in a or "`" in a:
            out.append((a, False))  # non risolvibile
            continue
        a = os.path.expanduser(a)
        if not os.path.isabs(a):
            a = os.path.join(cwd, a)
        hits = glob.glob(a) if any(c in a for c in "*?[") else [a]
        out.extend((h, True) for h in hits)
    return out


def describe(targets):
    names = ", ".join(short(os.path.basename(t.rstrip("/")) or t, 40) for t in targets[:3])
    return names + (f" e altri {len(targets) - 3}" if len(targets) > 3 else "")


def classify_delete(cmd, cwd):
    """Cancellazioni e sovrascritture da Bash: si chiede solo se toccano qualcosa di importante."""
    important, why = [], None
    for words in split_commands(cmd):
        name = os.path.basename(words[0])
        if name in DELETE_CMDS:
            args = [w for w in words[1:] if not w.startswith("-")]
            verb = "spostare nel Cestino" if name == "trash" else "eliminare"
        elif name in ("mv", "cp", "rsync", "ditto") and len(words) > 2 and not any(f in words for f in ("-n", "--ignore-existing")):
            dest = [w for w in words[1:] if not w.startswith("-")][-1:]
            args = dest if dest and not os.path.isdir(os.path.join(cwd, os.path.expanduser(dest[0]))) else []
            verb = "sovrascrivere"
        elif name == "xargs" and any(os.path.basename(w) in DELETE_CMDS for w in words[1:]):
            # File da cancellare letti dall'ingresso: conta la cartella di lavoro, se è un archivio personale.
            reason = importance(cwd)
            if reason and "archivio personale" in reason or reason == "una cartella personale intera":
                return f"eliminare dei file in {short(cwd, 60)} ({reason})"
            continue
        elif name == "find" and ("-delete" in words or "-exec" in words and any(w in ("rm", "unlink") for w in words)):
            pattern = " ".join(words).lower()
            if any("." + e in pattern for e in DOC_VIDEO_EXT):
                return "eliminare con find dei documenti o dei video"
            args = [w for w in words[1:2] if not w.startswith("-")]
            verb = "eliminare file dentro"
        else:
            continue
        for path, resolved in expand_targets(args, cwd):
            if not resolved:
                low = path.lower()
                if not any(k in low for k in ("tmp", "cache", "build", "dist", "node_modules")):
                    important.append(path); why = why or "un percorso che non so risolvere"
                continue
            reason = importance(path)
            if verb == "eliminare file dentro" and reason in ("una cartella con documenti o video", "una cartella molto grande"):
                reason = None  # find senza estensioni importanti: tocca solo i file che seleziona
            if reason:
                important.append(path); why = why or reason
        if important:
            return f"{verb} {describe(important)} ({why})"
    # Script che cancellano da dentro Python o Node: si chiede solo se nominano file importanti o archivi personali.
    if re.search(r"shutil\.rmtree|os\.(remove|unlink|rmdir|removedirs)\b|\.unlink\(|fs\.(rm|rmSync|unlink|unlinkSync)\b", cmd):
        low = cmd.lower()
        if any("." + e in low for e in DOC_VIDEO_EXT) or any(r.lower() in low for r in PERSONAL_ROOTS) \
                or re.search(r"~/(desktop|documents|pictures|movies|music)", low):
            return "eliminare dei file importanti con uno script"
    return None


def classify_bash(inp, cwd=None):
    cmd = inp.get("command") or ""
    # Conferma chiesta esplicitamente dall'agente (iscrizioni, moduli inviati a nome dell'utente).
    m = re.search(r"JARVIS_CONFERMA:\s*([^\"\n]+)", cmd)
    if m:
        return short(m.group(1).strip().rstrip("'").strip(), 140)
    if re.search(MESSAGE_RULE[0], cmd, re.IGNORECASE):
        return MESSAGE_RULE[1]
    found = classify_delete(cmd, cwd or os.getcwd())
    if found:
        return found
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


def classify(tool, inp, cfg, cwd=None):
    """None = esegui subito; altrimenti la frase da pronunciare dopo "devo ..."."""
    if tool in cfg.get("alwaysAskTools", []):
        return f"usare lo strumento {tool}"
    if tool in cfg.get("autoAllowTools", []):
        return None
    if tool == "AskUserQuestion":
        decide("deny", "In modalità vocale fai la domanda a voce, nel testo della risposta.")
    if tool == "Bash":
        return classify_bash(inp, cwd)
    if tool in ("Write", "Edit", "NotebookEdit"):
        path = os.path.realpath(os.path.expanduser(inp.get("file_path") or inp.get("notebook_path") or ""))
        if path.startswith(PROTECTED_PATHS) or os.path.basename(path).startswith(".env"):
            return f"modificare il file di sistema {os.path.basename(path) or path}"
        # Scrivere sopra un file esistente: si chiede solo per documenti, video e archivi personali.
        if tool == "Write" and os.path.isfile(path):
            reason = importance(path)
            if reason and reason != "un file di sistema o di configurazione":
                return f"sovrascrivere {short(os.path.basename(path), 50)} ({reason})"
        return None
    if tool.startswith("mcp__jarvis__"):
        # Schermo (Freefall): le conferme le chiede l'app stessa, che sa quale pulsante sta per premere.
        return None
    if tool.startswith("mcp__"):
        return classify_mcp(tool, inp, cfg)
    return None


def kind_of(action):
    a = action.lower()
    if a.startswith(("inviare la mail", "inviare la risposta", "inoltrare la mail", "inviare un messaggio")) \
            or a.startswith("inviare o condividere tramite"):
        return "messaggio"
    return ""


def ask_jarvis(action, tool):
    port = os.environ.get("JARVIS_PORT")
    token = os.environ.get("JARVIS_TOKEN", "")
    if not port:
        decide("deny", "Canale di conferma vocale non disponibile.")
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}/approve",
        data=json.dumps({"action": action, "tool": tool, "kind": kind_of(action),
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
    action = classify(tool, inp, load_config(), data.get("cwd"))
    if action is None:
        decide("allow", "Azione ordinaria: eseguita come se la facesse l'utente")
    ask_jarvis(action, tool)


if __name__ == "__main__":
    main()
