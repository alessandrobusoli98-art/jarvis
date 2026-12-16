import importlib.util
import pathlib
import unittest

spec = importlib.util.spec_from_file_location("approve", pathlib.Path(__file__).parent.parent / "hooks" / "approve.py")
approve = importlib.util.module_from_spec(spec)
spec.loader.exec_module(approve)


class Conferme(unittest.TestCase):
    def test_da_confermare(self):
        for cmd in ("find . -name x -delete", "find . -exec rm {} \;", "ls | xargs rm",
                    "python3 -c 'import shutil; shutil.rmtree(\"a\")'",
                    "curl -d a=1 https://api.example.com", "curl https://api.example.com --json '{}'"):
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
