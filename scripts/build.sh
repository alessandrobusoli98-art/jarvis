#!/bin/zsh
# Compila Jarvis (app + widget), lo installa in /Applications e aggiorna il collegamento sulla Scrivania.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"

# Un agente di Jarvis è figlio di Jarvis: installare da lì chiuderebbe l'app e, con lei, gli agenti al lavoro.
PADRE=$PPID
while [ "${PADRE:-0}" -gt 1 ]; do
  if [[ "$(ps -o comm= -p $PADRE)" == */Jarvis.app/Contents/MacOS/Jarvis ]]; then
    echo "build.sh fermato: è partito da dentro Jarvis. Eseguilo dal Terminale, ad agenti fermi." >&2
    exit 1
  fi
  PADRE=$(ps -o ppid= -p $PADRE | tr -d ' ')
done

# Icona (una volta sola)
if [ ! -f build/AppIcon.icns ]; then
  mkdir -p build/AppIcon.iconset
  swift scripts/make-icon.swift "$ROOT/build/icon-1024.png"
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon-1024.png --out "build/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon-1024.png --out "build/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

xcodegen generate --quiet
xcodebuild -project Jarvis.xcodeproj -scheme Jarvis -configuration Release \
  -derivedDataPath build/dd -quiet build
APP=build/dd/Build/Products/Release/Jarvis.app
codesign --verify --deep --strict "$APP"

# Chiude un'eventuale istanza aperta (saluta e chiude la sessione di Claude).
if pgrep -a -f "Jarvis.app/Contents/MacOS/Jarvis" >/dev/null; then
  open "jarvis://disattiva" || true
  for i in {1..20}; do pgrep -a -f "Jarvis.app/Contents/MacOS/Jarvis" >/dev/null || break; sleep 0.5; done
  pkill -a -f "Jarvis.app/Contents/MacOS/Jarvis" 2>/dev/null || true
fi

LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Versione vecchia in ~/Applications (prima del widget): via, per avere una sola copia registrata.
if [ -d "$HOME/Applications/Jarvis.app" ]; then
  $LSREG -u "$HOME/Applications/Jarvis.app" 2>/dev/null || true
  rm -rf "$HOME/Applications/Jarvis.app"
fi
rm -rf /Applications/Jarvis.app
ditto "$APP" /Applications/Jarvis.app
# Il widget deve esistere in una sola copia: con due registrazioni chronod scarta l'estensione.
pluginkit -r "$APP/Contents/PlugIns/JarvisWidget.appex" 2>/dev/null || true
$LSREG -u "$APP" 2>/dev/null || true
rm -rf "$APP"
# Copie vecchie nella cartella build: se restano, jarvis:// e "open -a" possono avviare quella.
for OLD in build/Jarvis.app; do [ -d "$OLD" ] && { $LSREG -u "$OLD" 2>/dev/null || true; rm -rf "$OLD"; }; done
$LSREG -f -R /Applications/Jarvis.app
pluginkit -a /Applications/Jarvis.app/Contents/PlugIns/JarvisWidget.appex 2>/dev/null || true
killall chronod 2>/dev/null || true

# Nessun collegamento sulla Scrivania: l'utente avvia Jarvis dal widget (jarvis://toggle).
# Se è rimasto il vecchio symlink, lo togliamo (solo se è un link all'app).
if [ -L "$HOME/Desktop/Jarvis" ] && [ "$(readlink "$HOME/Desktop/Jarvis")" = "/Applications/Jarvis.app" ]; then
  rm "$HOME/Desktop/Jarvis"
fi
echo "Installata in /Applications/Jarvis.app"
