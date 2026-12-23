#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swiftc Sources/Jarvis/TextRules.swift Sources/Jarvis/AgentTimeline.swift Sources/Jarvis/Istantanei.swift Sources/Jarvis/SicurezzaSchermo.swift Sources/Jarvis/RegolaChiamata.swift Sources/Jarvis/RegoleAscolto.swift tests/main.swift -o build/text-tests
build/text-tests
PYTHONDONTWRITEBYTECODE=1 python3 tests/test_approve.py
