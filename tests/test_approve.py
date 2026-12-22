import importlib.util
import pathlib
import os
import unittest

spec = importlib.util.spec_from_file_location("approve", pathlib.Path(__file__).parent.parent / "hooks" / "approve.py")
approve = importlib.util.module_from_spec(spec)
spec.loader.exec_module(approve)


class Conferme(unittest.TestCase):
    def test_da_confermare(self):
        for cmd in ("curl -d a=1 https://api.example.com", "curl https://api.example.com --json '{}'",
                    "osascript -e 'tell application \"Mail\" to send m'", "sudo ls", "git push",
                    "python3 -c 'import os; os.remove(\"~/Documents/contratto.pdf\")'"):
            self.assertIsNotNone(approve.classify_bash({"command": cmd}), cmd)

    def test_libere(self):
        for cmd in ("find . -name x", "curl -s https://api.example.com | cut -d: -f1", "ls -la"):
            self.assertIsNone(approve.classify_bash({"command": cmd}), cmd)

    def test_conferma_esplicita(self):
        cmd = 'echo "JARVIS_CONFERMA: creare l\'account su scala.org a nome di Mario Rossi"'
        self.assertEqual(approve.classify_bash({"command": cmd}),
                         "creare l'account su scala.org a nome di Mario Rossi")
        cmd = "echo 'JARVIS_CONFERMA: creare un account su scala.org a nome di Mario Rossi'"
        self.assertEqual(approve.classify_bash({"command": cmd}),
                         "creare un account su scala.org a nome di Mario Rossi")


    def test_schermo(self):
        # Le conferme dello schermo le chiede l'app (Schermo.swift), non l'hook.
        for tool in ("mcp__jarvis__guarda", "mcp__jarvis__agisci"):
            self.assertIsNone(approve.classify(tool, {"comandi": "press #3"}, {}), tool)
        self.assertIsNotNone(approve.classify("mcp__claude_ai_Gmail__send_message", {"to": "a@b.c"}, {}))


class Cancellazioni(unittest.TestCase):
    """Regola dell'utente (16/12): file di lavoro e codice senza chiedere; documenti, video e archivi personali sì."""

    def setUp(self):
        import os, tempfile
        self.tmp = tempfile.TemporaryDirectory()
        base = os.path.realpath(self.tmp.name)
        self.saved = (approve.SAFE_ROOTS, approve.PERSONAL_ROOTS, approve.TOP_FOLDERS)
        self.personal = os.path.join(base, "Desktop")
        approve.SAFE_ROOTS = ()
        approve.PERSONAL_ROOTS = (self.personal,)
        approve.TOP_FOLDERS = {self.personal}
        self.proj = os.path.join(base, "progetti", "sito")
        def make(path, data="x"):
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w") as f:
                f.write(data)
        make(os.path.join(self.proj, "package.json"), "{}")
        make(os.path.join(self.proj, "src", "app.ts"))
        make(os.path.join(self.proj, "src", "vecchio.ts"))
        make(os.path.join(self.proj, ".next", "static", "hero.mp4"))
        make(os.path.join(self.proj, "public", "video", "hero.mp4"))
        make(os.path.join(self.proj, "docs", "brief.pdf"))
        make(os.path.join(self.personal, "JOB", "fattura.txt"))
        make(os.path.join(self.personal, "JOB", "lavori", "note.md"))
        make(os.path.join(self.personal, "codice", "Package.swift"))
        make(os.path.join(self.personal, "codice", "Sources", "a.swift"))
        self.base = base

    def tearDown(self):
        approve.SAFE_ROOTS, approve.PERSONAL_ROOTS, approve.TOP_FOLDERS = self.saved
        self.tmp.cleanup()

    def ask(self, cmd, cwd=None):
        return approve.classify_bash({"command": cmd}, cwd or self.proj)

    def test_lavoro_senza_conferma(self):
        for cmd in ("rm src/vecchio.ts", "rm -rf .next", "rm -rf node_modules dist", "rm -f inesistente.txt",
                    "find . -name '*.log' -delete", "ls | xargs rm", "cp src/app.ts src/vecchio.ts",
                    "mv src/app.ts src/vecchio.ts", "rm -rf /tmp/prova", "rm -rf $TMPDIR/build",
                    "python3 -c 'import shutil; shutil.rmtree(\"a\")'"):
            self.assertIsNone(self.ask(cmd), cmd)
        # Codice dentro un archivio personale: è un progetto, si modifica liberamente.
        self.assertIsNone(self.ask("rm Sources/a.swift", os.path.join(self.personal, "codice")))

    def test_importanti(self):
        for cmd, word in (("rm docs/brief.pdf", "brief.pdf"), ("rm -rf public", "public"),
                          ("rm public/video/hero.mp4", "hero.mp4"), ("trash docs/brief.pdf", "Cestino"),
                          ("cp src/app.ts docs/brief.pdf", "sovrascrivere"), ("find . -name '*.pdf' -delete", "find"),
                          ("rm -rf " + self.personal, "cartella personale"), ("rm -rf $COSA", "risolvere")):
            r = self.ask(cmd)
            self.assertIsNotNone(r, cmd)
            self.assertIn(word, r, cmd)
        self.assertIn("archivio personale", self.ask("rm JOB/fattura.txt", self.personal))
        self.assertIn("archivio personale", self.ask("rm -r JOB/lavori", self.personal))
        self.assertIn("archivio personale", self.ask("ls | xargs rm", os.path.join(self.personal, "JOB")))

    def test_scrittura(self):
        pdf = os.path.join(self.proj, "docs", "brief.pdf")
        self.assertIn("sovrascrivere", approve.classify("Write", {"file_path": pdf}, {}))
        self.assertIsNone(approve.classify("Write", {"file_path": os.path.join(self.proj, "src", "app.ts")}, {}))
        self.assertIsNone(approve.classify("Write", {"file_path": os.path.join(self.proj, "docs", "nuovo.pdf")}, {}))
        self.assertIsNone(approve.classify("Edit", {"file_path": os.path.join(self.proj, "src", "app.ts")}, {}))

    def test_messaggi(self):
        self.assertEqual(approve.kind_of("inviare la mail a x"), "messaggio")
        self.assertEqual(approve.kind_of("inviare un messaggio"), "messaggio")
        self.assertEqual(approve.kind_of("eliminare brief.pdf (un documento o un video)"), "")


class Anticipo(unittest.TestCase):
    def test_cancello(self):
        import contextlib, io, os, tempfile, threading, time
        with tempfile.TemporaryDirectory() as d:
            gate = os.path.join(d, "anticipo")
            approve.wait_gate(gate, timeout=1)  # file assente: passa subito
            with open(gate, "w") as f:
                f.write("hold")
            # Confermato: il file sparisce e lo strumento procede.
            threading.Timer(0.2, lambda: os.remove(gate)).start()
            t = time.monotonic()
            approve.wait_gate(gate, timeout=3)
            self.assertGreaterEqual(time.monotonic() - t, 0.15)
            # Annullato: rifiuto.
            with open(gate, "w") as f:
                f.write("cancel")
            out = io.StringIO()
            with contextlib.redirect_stdout(out), self.assertRaises(SystemExit):
                approve.wait_gate(gate, timeout=3)
            self.assertIn('"deny"', out.getvalue())


if __name__ == "__main__":
    unittest.main()
