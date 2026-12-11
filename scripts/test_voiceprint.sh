#!/bin/zsh
# Prova dell'impronta vocale con il modello vero (~/.jarvis/voce/ecapa.mlmodelc) su campioni wav.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/vp
cp tests/voiceprint_test.swift build/vp/main.swift
swiftc -O Sources/Jarvis/Config.swift Sources/Jarvis/TextRules.swift Sources/Jarvis/VoicePrint.swift build/vp/main.swift -o build/voiceprint-test
build/voiceprint-test "$1"
