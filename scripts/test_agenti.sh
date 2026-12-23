#!/bin/zsh
# Banco di prova degli agenti: AgentManager reale con un finto claude che riproduce un flusso stream-json registrato
# (Bash, sottoagente con task_*, testo, comando con segreti). Controlla stati, cronologia, mascheramento e verifica finale.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
# Un errore di compilazione ferma la prova (prima veniva nascosto e partiva un binario vecchio).
swiftc -suppress-warnings Sources/Jarvis/Agents.swift Sources/Jarvis/AgentTimeline.swift Sources/Jarvis/TextRules.swift \
  Sources/Jarvis/ExitAfterOutput.swift Sources/Jarvis/VociAperte.swift Sources/Jarvis/ControlloVoci.swift tests/agenti/stubs.swift tests/agenti/main.swift -o build/agenti-tests
FINTO_STREAM="$PWD/tests/agenti/flusso.jsonl" build/agenti-tests "$PWD/tests/agenti/finto-claude.sh"
