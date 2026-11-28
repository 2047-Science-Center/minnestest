#!/usr/bin/env bash
# Startar FLYKTEN i kiosk på NUC:ens skärm — EN skärm, EN Chrome-instans.
# Station 2 med båda sidorna på EN NUC (SIDA=AB): två fönster, ett per skärm — se st2-kiosk.sh.
#
# VIKTIGT: Talfångsten (Web Speech) fungerar bara i OFFICIELL Google Chrome på
# Linux (Chromium saknar Googles röst-API-nyckel och gör då tyst ingenting), och
# kräver internet. URL:en måste vara http://localhost (räknas som säker kontext).
#
# Körs i en grafisk session (X11). Konfig via miljövariabler eller kiosk.env.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$HERE/kiosk.env" ] && . "$HERE/kiosk.env"

URL_BASE="${URL_BASE:-http://localhost:8080}"        # gateway-tjänsten (samma origin)
# Station 2: vilken sida den här NUC:en är (A = Människa eller maskin, B = Lögndetektorn) + ev. extra
# parametrar som skalet skickar vidare till spelet (t.ex. lur=Opis på sida B = frågorna i luren).
SIDA="${SIDA:-}"
EXTRA_QUERY="${EXTRA_QUERY:-}"
APP_URL="$URL_BASE/"
q=""
[ -n "$SIDA" ] && q="sida=$SIDA"
[ -n "$EXTRA_QUERY" ] && q="${q:+$q&}$EXTRA_QUERY"
[ -n "$q" ] && APP_URL="$URL_BASE/?$q"
PROFILE_DIR="${PROFILE_DIR:-$HOME/.flykten-kiosk}"

# Touch → skärm-mappning (valfritt; bara relevant om touchen hamnar fel).
#  - En panel, port-baserat (håller över omstart): sätt TOUCH_PATH + OUTPUT.
#  - Namn-baserat: sätt TOUCH_NAME (ur `xinput list`) + OUTPUT.
# OUTPUT = skärmnamn ur `xrandr --listmonitors` (t.ex. HDMI-1 / DP-1).
TOUCH_PATH="${TOUCH_PATH:-}"
TOUCH_NAME="${TOUCH_NAME:-}"
OUTPUT="${OUTPUT:-}"
# Självläkande touch: applicera om var N:e sek (läker efter hotplug/strömblink).
MAP_TOUCH_WATCH="${MAP_TOUCH_WATCH:-5}"

# --- Hitta officiell Google Chrome (krävs för Web Speech) ---
BROWSER="${BROWSER_BIN:-}"
if [ -z "$BROWSER" ]; then
  for b in google-chrome-stable google-chrome; do
    if command -v "$b" >/dev/null 2>&1; then BROWSER="$b"; break; fi
  done
fi
if [ -z "$BROWSER" ]; then
  echo "kiosk.sh: hittade ingen google-chrome i PATH." >&2
  echo "  Web Speech kräver OFFICIELL Google Chrome (inte Chromium)." >&2
  echo "  Installera: se deploy/nuc/NUC-INSTALL.md, eller sätt BROWSER_BIN i kiosk.env." >&2
  exit 1
fi

# --- Valfritt: peka ut Anker-högtalaren som mic + ljud-ut (annars systemets default) ---
#   Hitta namnen med:  pactl list short sources   /   pactl list short sinks
if [ -n "${MIC_SOURCE:-}" ] && command -v pactl >/dev/null 2>&1; then
  pactl set-default-source "$MIC_SOURCE" || echo "kiosk.sh: kunde inte sätta mic '$MIC_SOURCE'." >&2
fi
if [ -n "${AUDIO_SINK:-}" ] && command -v pactl >/dev/null 2>&1; then
  pactl set-default-sink "$AUDIO_SINK" || echo "kiosk.sh: kunde inte sätta ljud-ut '$AUDIO_SINK'." >&2
fi

# --- Station 2: varje lur som egen namngiven enhet (XY-lur-A1/A2/B, st2-ljud.sh), om LUR_* är satta ---
if [ -n "${LUR_A1:-}${LUR_B:-}" ] && command -v pactl >/dev/null 2>&1; then
  "$HERE/st2-ljud.sh" koppla || echo "kiosk.sh: kunde inte koppla lurarna (kör deploy/nuc/st2-ljud.sh lista)." >&2
  # Vakten lagar XY-lurar-A om en A-lur glappar (annars blir den luren tyst tills omstart). Ersätter en gammal vakt.
  [ -n "${LUR_A1:-}" ] && { nohup "$HERE/st2-ljud.sh" vakt >"${XDG_RUNTIME_DIR:-/tmp}/st2-ljud-vakt.log" 2>&1 & }
fi

# --- Station 2, EN sida per NUC (SIDA=A / SIDA=B): appens ljud i sidans lurar, aldrig i skärmen ---
# (SIDA=AB sköts per fönster av route-loopen i st2-kiosk.sh.) Sätts efter `koppla`, när xy_* finns.
if { [ "$SIDA" = A ] || [ "$SIDA" = B ]; } && [ -n "${LUR_A1:-}${LUR_B:-}" ] && command -v pactl >/dev/null 2>&1; then
  if [ "$SIDA" = A ]; then st2_ut=xy_lurar_A; st2_in=xy_lur_A1; else st2_ut=xy_lur_B_ut; st2_in=xy_lur_B; fi
  if LC_ALL=C pactl list short sinks 2>/dev/null | awk '{print $2}' | grep -qx "$st2_ut"; then
    pactl set-default-sink "$st2_ut" && pactl set-default-source "$st2_in" \
      && echo "kiosk.sh: sida $SIDA → ut $st2_ut, in $st2_in"
  else
    echo "kiosk.sh: $st2_ut saknas — lurarna kopplades inte (st2-ljud.sh koll)." >&2
  fi
fi

# --- Station 2 på EN NUC med två skärmar: SIDA=AB → två kioskfönster (st2-kiosk.sh) ---
if [ "$SIDA" = AB ]; then
  . "$HERE/st2-kiosk.sh"
  exit $?
fi

# --- Touch → skärm-mappning (om konfigurerad) ---
# Kör map-touch.sh i självläkande watch-läge i bakgrunden så mappningen sätts om
# efter inloggnings-reset, display-hotplug eller strömblink. Binds till fysisk
# USB-port (ID_PATH) → håller över omstart även för identiska paneler.
if command -v xinput >/dev/null 2>&1 && [ -n "$OUTPUT" ]; then
  if [ -n "$TOUCH_PATH" ] && command -v udevadm >/dev/null 2>&1; then
    MAP_TOUCH_WATCH="$MAP_TOUCH_WATCH" MAP_TOUCH_DELAY=3 \
      "$HERE/map-touch.sh" "$TOUCH_PATH" "$OUTPUT" &
  elif [ -n "$TOUCH_NAME" ]; then
    xinput map-to-output "$TOUCH_NAME" "$OUTPUT" \
      || echo "kiosk.sh: kunde inte mappa touch '$TOUCH_NAME' → $OUTPUT (kolla namnet med 'xinput list')." >&2
  fi
fi

# --- Vänta tills servern svarar ---
echo "kiosk.sh: väntar på $URL_BASE/healthz ..."
for _ in $(seq 1 60); do
  if curl -fsS "$URL_BASE/healthz" >/dev/null 2>&1; then break; fi
  sleep 1
done

# --- Starta Chrome i helskärm ---
# KIOSK=1 (standard) = riktigt kioskläge: --kiosk + --app → ingen "lämna helskärm"-knapp
# vid långtryck, inga fönsterkanter. Ut: håll övre vänstra hörnet 4 s (appens kioskExit)
# eller Alt+F4. KIOSK=0 = som förut (--start-fullscreen), för justeringar.
if [ "${KIOSK:-1}" = 1 ]; then FULLSCREEN_FLAG=--kiosk; else FULLSCREEN_FLAG=--start-fullscreen; fi
#   --use-fake-ui-for-media-stream  → auto-godkänn mikrofonen (riktig mic, ingen dialog)
#   --autoplay-policy=...           → attract-ljud + uppläst NPC-röst utan gest
#   --ozone-platform=x11            → helskärm funkar även på Wayland (XWayland)
OZONE="${OZONE:-x11}"
# Rätt skärm när flera är inkopplade: POS=x,y, annars skärmen OUTPUT:s läge ur xrandr (läget kan byta vid omstart,
# kontaktnamnet gör det inte). Utan båda: Chromes standard (primärskärmen).
if [ -z "${POS:-}" ] && [ -n "$OUTPUT" ] && command -v xrandr >/dev/null 2>&1; then
  POS="$(xrandr 2>/dev/null | awk -v o="$OUTPUT" '$1==o && $2=="connected" { for (i=3;i<=NF;i++) if ($i ~ /^[0-9]+x[0-9]+\+[0-9]+\+[0-9]+$/) { split($i,a,"+"); print a[2]","a[3]; exit } }')"
fi
POS_FLAG=()
[ -n "${POS:-}" ] && POS_FLAG=(--window-position="$POS") && echo "kiosk.sh: fönstret på ${OUTPUT:-skärmen} @ $POS"
exec "$BROWSER" \
  "${POS_FLAG[@]}" \
  "--ozone-platform=$OZONE" \
  "$FULLSCREEN_FLAG" --disable-pinch \
  --user-data-dir="$PROFILE_DIR" \
  --use-fake-ui-for-media-stream \
  --autoplay-policy=no-user-gesture-required \
  --no-first-run --no-default-browser-check \
  --noerrdialogs --disable-infobars \
  --disable-translate --disable-features=TranslateUI \
  --disable-session-crashed-bubble \
  --overscroll-history-navigation=0 \
  --check-for-update-interval=31536000 \
  --password-store=basic \
  --app="$APP_URL"
