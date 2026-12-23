#!/bin/zsh
# Prova del guasto del 22/12: un avvio del microfono rifiutato da macOS non deve fermare i timer di Jarvis.
# Non apre il microfono e non tocca Jarvis in esecuzione. Richiede macOS 27 (installTap con errore).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/microfono
swiftc -o build/microfono/test-microfono Sources/Jarvis/Listener.swift Sources/Jarvis/TextRules.swift Sources/Jarvis/Whisper.swift \
  tests/microfono/main.swift 2> build/microfono/build.log || { grep error: build/microfono/build.log; exit 1; }
build/microfono/test-microfono 2> build/microfono/err.log
