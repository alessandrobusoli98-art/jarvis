#!/usr/bin/env python3
"""Crea la voce originale di Jarvis con ElevenLabs Voice Design.

  python3 scripts/voice_design.py design        # genera 3 anteprime e le fa ascoltare
  python3 scripts/voice_design.py design --play # come sopra, riproducendole una dopo l'altra
  python3 scripts/voice_design.py create 2      # salva l'anteprima n. 2 dell'ultimo giro come voce "Jarvis"

La chiave va in ~/.jarvis/elevenlabs_key (oppure nella variabile ELEVENLABS_API_KEY).
"""
import argparse
import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

HOME = os.path.expanduser("~")
JARVIS_DIR = os.path.join(HOME, ".jarvis")
OUT_DIR = os.path.join(JARVIS_DIR, "voice-design")
CONFIG = os.path.join(JARVIS_DIR, "config.json")
API = "https://api.elevenlabs.io/v1"

DESCRIPTION = (
    "A mature Italian man in his late forties with a warm, slightly deep baritone voice. "
    "Flawless standard Italian diction, like a stage-trained narrator and dubbing professional. "
    "Calm, refined, authoritative and reassuring, with a measured, fluid pace and a hint of dry, elegant wit. "
    "Polished, discreet, impeccably polite, like a highly sophisticated personal assistant. "
    "Studio-quality recording, close microphone, no background noise, no reverb."
)

PREVIEW_TEXT = (
    "Buonasera, Signore. Ho preparato la bozza della mail per il cliente e ho aperto il calendario della settimana. "
    "La riunione delle quindici è confermata, anche se, se mi permette un'osservazione, la scaletta mi sembra piuttosto ottimista. "
    "Desidera che proceda con l'invio, o preferisce darle prima un'occhiata?"
)


def api_key():
    key = os.environ.get("ELEVENLABS_API_KEY", "").strip()
    if not key:
        try:
            with open(os.path.join(JARVIS_DIR, "elevenlabs_key")) as f:
                key = f.read().strip()
        except FileNotFoundError:
            pass
    if not key:
        sys.exit("Manca la chiave: salvala in ~/.jarvis/elevenlabs_key")
    return key


def post(path, body, query=""):
    req = urllib.request.Request(
        f"{API}{path}{query}",
        data=json.dumps(body).encode(),
        headers={"xi-api-key": api_key(), "Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=180) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        sys.exit(f"ElevenLabs {e.code}: {e.read().decode(errors='replace')[:800]}")


def design(args):
    round_dir = os.path.join(OUT_DIR, time.strftime("giro-%Y%m%d-%H%M%S"))
    os.makedirs(round_dir, exist_ok=True)
    body = {
        "voice_description": args.description,
        "model_id": args.model,
        "text": PREVIEW_TEXT,
        "guidance_scale": args.guidance,
        "loudness": 0.5,
    }
    if args.seed is not None:
        body["seed"] = args.seed
    print("Genero le anteprime…")
    res = post("/text-to-voice/design", body, "?output_format=mp3_44100_128")
    previews = res.get("previews", [])
    meta = {"description": args.description, "model": args.model, "previews": []}
    for i, p in enumerate(previews, 1):
        path = os.path.join(round_dir, f"anteprima-{i}.mp3")
        with open(path, "wb") as f:
            f.write(base64.b64decode(p["audio_base_64"]))
        meta["previews"].append({"n": i, "file": path, "generated_voice_id": p["generated_voice_id"]})
        print(f"  {i}. {path}  ({p.get('duration_secs', 0):.1f} s)")
    with open(os.path.join(round_dir, "anteprime.json"), "w") as f:
        json.dump(meta, f, indent=2, ensure_ascii=False)
    with open(os.path.join(OUT_DIR, "ultimo-giro.txt"), "w") as f:
        f.write(round_dir)
    if args.play:
        for p in meta["previews"]:
            print(f"▶ anteprima {p['n']}")
            subprocess.run(["afplay", p["file"]])
    else:
        subprocess.run(["open", round_dir])
    print("\nScegli con: python3 scripts/voice_design.py create <numero>")


def create(args):
    try:
        with open(os.path.join(OUT_DIR, "ultimo-giro.txt")) as f:
            round_dir = f.read().strip()
        with open(os.path.join(round_dir, "anteprime.json")) as f:
            meta = json.load(f)
    except FileNotFoundError:
        sys.exit("Nessun giro di anteprime: lancia prima 'design'.")
    chosen = next((p for p in meta["previews"] if p["n"] == args.n), None)
    if not chosen:
        sys.exit(f"Anteprima {args.n} inesistente (disponibili: {[p['n'] for p in meta['previews']]}).")
    others = [p["generated_voice_id"] for p in meta["previews"] if p["n"] != args.n]
    res = post("/text-to-voice", {
        "voice_name": args.name,
        "voice_description": meta["description"],
        "generated_voice_id": chosen["generated_voice_id"],
        "labels": {"language": "it", "use": "jarvis"},
        "played_not_selected_voice_ids": others,
    })
    voice_id = res["voice_id"]
    cfg = {}
    if os.path.exists(CONFIG):
        with open(CONFIG) as f:
            cfg = json.load(f)
    cfg["elevenLabsVoiceId"] = voice_id
    cfg["ttsProvider"] = "elevenlabs"
    with open(CONFIG, "w") as f:
        json.dump(cfg, f, indent=2, sort_keys=True, ensure_ascii=False)
    print(f"Voce \"{args.name}\" creata: {voice_id}\nSalvata in {CONFIG}. Riapri Jarvis per sentirla.")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    d = sub.add_parser("design", help="genera 3 anteprime")
    d.add_argument("--description", default=DESCRIPTION)
    d.add_argument("--model", default="eleven_ttv_v3", choices=["eleven_ttv_v3", "eleven_multilingual_ttv_v2"])
    d.add_argument("--guidance", type=float, default=5.0, help="più alto = più fedele alla descrizione")
    d.add_argument("--seed", type=int)
    d.add_argument("--play", action="store_true")
    d.set_defaults(func=design)
    c = sub.add_parser("create", help="salva un'anteprima come voce")
    c.add_argument("n", type=int)
    c.add_argument("--name", default="Jarvis")
    c.set_defaults(func=create)
    args = ap.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
