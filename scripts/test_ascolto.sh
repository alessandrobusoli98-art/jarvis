#!/bin/zsh
# Prova d'integrazione dell'ascolto: Listener vero (SpeechTranscriber + Whisper) con voci di sistema, in tempo reale.
# Richiede macOS 26+, la voce italiana Alice e, per la parte Whisper, whisper-cpp con il modello in ~/.jarvis/modelli.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/ascolto
A=build/ascolto
say -v Reed -o $A/coda.wav --file-format=WAVE --data-format=LEI16@22050 "Quale scheda, Signore: ne apro una nuova, chiudo quella attuale o passo a un'altra?"
say -v Alice -o $A/frase1.wav --file-format=WAVE --data-format=LEI16@22050 "Nuova scheda"
say -v Alice -o $A/frase2.wav --file-format=WAVE --data-format=LEI16@22050 "Apri il sito di Raise Your Audience e controlla il banner dei cookie"
swiftc -O -o $A/test-ascolto Sources/Jarvis/Listener.swift Sources/Jarvis/TextRules.swift Sources/Jarvis/Whisper.swift \
  tests/ascolto/main.swift 2> $A/build.log || { cat $A/build.log; exit 1; }
$A/test-ascolto $A
