#!/bin/zsh
# Pubblica su GitHub una fotografia di main (ramo `pubblico` → github/main). La storia di main resta privata.
#   ./scripts/pubblica.sh "messaggio"           controlla e basta: non crea nulla e non invia
#   ./scripts/pubblica.sh "messaggio" --invia   se il controllo passa, crea il commit e lo invia
# Le espressioni da cercare stanno fuori dal repository, una per riga, in ~/.jarvis/pubblica-vietati.txt
# (nomi di clienti e persone, numeri, indirizzi). Si ferma se trova righe che non sono già pubbliche.
set -euo pipefail
cd "$(dirname "$0")/.."
MSG="${1:-}"; INVIA="${2:-}"
VIETATI="${JARVIS_VIETATI:-$HOME/.jarvis/pubblica-vietati.txt}"
[ -n "$MSG" ] && [ "$MSG" != "--invia" ] || { echo "Uso: $0 \"messaggio\" [--invia]" >&2; exit 2; }
[ -s "$VIETATI" ] || { echo "Manca $VIETATI: senza elenco il controllo non vale." >&2; exit 2; }
[ -z "$(git status --porcelain)" ] || { echo "Ci sono modifiche fuori dai commit: verrebbe pubblicato solo ciò che è in main." >&2; exit 1; }

ALBERO=$(git rev-parse 'main^{tree}')
[ "$ALBERO" != "$(git rev-parse 'pubblico^{tree}')" ] || { echo "Nulla di nuovo da pubblicare."; exit 0; }
PULITI=$(mktemp); trap 'rm -f "$PULITI"' EXIT
grep -vE '^[[:space:]]*(#|$)' "$VIETATI" > "$PULITI"
# Righe "file:testo" con un'espressione vietata. git grep esce con 1 se non trova nulla, con altro se fallisce.
cerca() {
  local r=0 out
  out=$(git grep -IihE -f "$PULITI" "$1") || r=$?
  (( r <= 1 )) || { echo "Controllo non riuscito (git grep: $r)." >&2; return 1; }
  print -r -- "$out" | sort -u
}
PRIMA=$(cerca pubblico); ORA=$(cerca main)
NUOVE=$(comm -13 <(print -r -- "$PRIMA") <(print -r -- "$ORA") | sed '/^$/d')
if [ -n "$NUOVE" ]; then
  echo "Fermato: righe con possibili dati personali, non ancora pubbliche:" >&2
  print -r -- "$NUOVE" | cut -c1-200 >&2
  exit 1
fi
echo "Controllo superato. File diversi dalla versione pubblica:"
git diff --stat pubblico main | tail -30
[ "$INVIA" = "--invia" ] || { echo "Nessun invio. Per pubblicare: aggiungi --invia"; exit 0; }

# Autore preso dall'ultimo commit pubblico: nome e indirizzo privato non finiscono online.
export GIT_AUTHOR_NAME="$(git log -1 --format=%an pubblico)" GIT_AUTHOR_EMAIL="$(git log -1 --format=%ae pubblico)"
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
[[ "$GIT_AUTHOR_EMAIL" == *@users.noreply.github.com ]] || { echo "L'autore pubblico non usa l'indirizzo noreply." >&2; exit 1; }
NUOVO=$(git commit-tree "$ALBERO" -p pubblico -m "$MSG")
git push github "${NUOVO}:refs/heads/main"   # mai --force
git branch -f pubblico "$NUOVO"
echo "Pubblicato: $(git rev-parse --short pubblico)"
