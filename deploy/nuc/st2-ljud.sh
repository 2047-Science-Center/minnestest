#!/usr/bin/env bash
# Station 2: varje telefonlur får en EGEN namngiven ljudenhet, bunden till sitt USB-uttag (bus_path),
# så att apparna kan hitta luren på ETIKETTEN (Chrome-enhetens namn) i stället för på ett ostabilt id:
#   in  (mik):  XY-lur-A1, XY-lur-A2, (XY-lur-A3), XY-lur-B     ← module-remap-source på lurens mik
#   ut  (lur):  XY-lurar-A = alla A-lurarnas hörsnäckor        ← module-combine-sink (sida A:s ljud)
#               XY-lur-B                                       ← module-remap-sink på B-lurens hörsnäcka
# ALLT appljud går i lurarna, inte i skärmarna (Josef 2026-11-25): st2-kiosk.sh lägger fönster A på
# xy_lurar_A och fönster B på xy_lur_B_ut om inget annat SINK_A/SINK_B är satt.
# Människa eller maskin (sida A) lyssnar per tur på den aktiva spelarens XY-lur-A<n>; Lögndetektorn
# (sida B) hör bara XY-lur-B och spelar VALdis frågor i XY-lur-B (?lur=XY-lur-B).
#
# INGEN MIXNING (bänktest 2026-11-25): loopback → null-sink → remap fastnade i PipeWire och gav 0 byte
# från A-mikarna så länge mixen fanns. En remap-källa direkt på EN lurs mik flödar (verifierat samma kväll).
#
# Runtime: modulerna försvinner vid omstart av ljudet/NUC:en. kiosk.sh kör "koppla" före Chrome. Ingen sudo.
#   bash deploy/nuc/st2-ljud.sh lista     # USB-ljudenheter med port (lyft/koppla en lur i taget)
#   bash deploy/nuc/st2-ljud.sh koppla    # skapa XY-lur-* ur LUR_A1/LUR_A2/LUR_A3/LUR_B i kiosk.env
#   bash deploy/nuc/st2-ljud.sh status    # vad som är kopplat
#   bash deploy/nuc/st2-ljud.sh loss      # ta bort XY-lur-* (och en gammal xy_mik_A-mix)
#   bash deploy/nuc/st2-ljud.sh format    # EN GÅNG per NUC: WirePlumber-regeln (16 bit ut + inget strömminne, se nedan)
#   bash deploy/nuc/st2-ljud.sh koll      # finns alla lurar i kiosk.env på USB (in + ut)? Annars felkod + vilken
#
# USB-BANDBREDD (bänktest 2026-11-25): tre JieLi-donglar i samma hubb är full-speed (12 Mbit/s) och delar hubbens
# tidsbudget. Med alla tre in+ut igång i 24 bit fick den sista utgången "set_hw_params: Enheten är full" (ENOSPC)
# → inget ljud i den luren, och kärnan kopplade till slut bort donglen ("Not enough bandwidth" → USB disconnect).
# Per dongel reserveras ut 288 B (24 bit) / 192 B (16 bit) + in 192 B + HID 8 B per ms; hubbens tak ≈ 1350 B.
# Tre i 24 bit ≈ 1460 = för mycket. Tre i 16 bit ≈ 1180 = på gränsen. LÅST LÄGE: högst TVÅ donglar i hubben,
# B-luren direkt i en egen port på NUC:en (egen bandbredd). "format" lägger WirePlumber-regeln
# (~/.config/wireplumber/main.lua.d/51-xy-lurar.lua, ingen sudo): S16_LE ut (Altset 2) + restore-target av
# (annars flyttar WirePlumber "Google Chrome"-ljud dit det senast spelade — båda fönstren heter så). Ta bort filen = ångra.
#
# kiosk.env: en unik bit av USB-PORTEN per lur, t.ex. LUR_A1=usb-0:2.2: (se "lista"). Volym:
#   LUR_VOL_UT=100%  (JieLi-donglarna startar på 40 %, för lågt i luren)   LUR_VOL_IN=50%
set -euo pipefail
export LC_ALL=C   # pactl -f json med svensk locale ger decimalkomma → trasig JSON

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$HERE/kiosk.env" ] && . "$HERE/kiosk.env"
LUR_VOL_UT="${LUR_VOL_UT:-100%}"
LUR_VOL_IN="${LUR_VOL_IN:-50%}"

# Alla USB-ljudnoder: typ<TAB>namn<TAB>port<TAB>beskrivning (kopia av xy-lurtest/lurar.sh usb_nodes).
# Våra egna XY-lur-* räknas inte (de har ingen device.bus).
usb_nodes() {
  { pactl -f json list sinks; echo '@@'; pactl -f json list sources; } 2>/dev/null | python3 -c '
import sys, json
raw = sys.stdin.read().split("@@")
def load(s):
    try: return json.loads(s)
    except Exception: return []
for typ, data in (("UT", load(raw[0])), ("IN", load(raw[1] if len(raw) > 1 else "[]"))):
    for n in data:
        name = n.get("name", "")
        if name.endswith(".monitor") or name.startswith("xy_"): continue
        p = n.get("properties", {})
        bus = p.get("device.bus") or ""
        if "usb" not in (bus + name).lower(): continue
        port = p.get("device.bus_path") or p.get("device.bus-path") or p.get("sysfs.path") or p.get("api.alsa.path") or "?"
        desc = p.get("device.description") or n.get("description") or ""
        print(f"{typ}\t{name}\t{port}\t{desc}")
'
}

# EN nod av typ (UT/IN) vars namn eller port innehåller $2 (exakt en träff krävs).
find_node() {
  local typ="$1" bit="$2" hits n
  hits=$(usb_nodes | awk -F'\t' -v t="$typ" -v b="$bit" '$1==t && (index($2,b) || index($3,b)) {print $2}')
  n=$(printf '%s\n' "$hits" | grep -c . || true)
  [ "$n" = 1 ] || { echo "st2-ljud: '$bit' gav $n träffar bland $typ-enheterna (måste vara 1). Kör: st2-ljud.sh lista" >&2; return 1; }
  printf '%s' "$hits"
}

loss() {
  local ids
  ids=$(pactl list short modules 2>/dev/null | awk '/xy_lur_|xy_lurar_A|xy_mix_A|xy_mik_A/ {print $1}')
  for id in $ids; do pactl unload-module "$id" 2>/dev/null || true; done
}

koppla() {
  local def_sink def_src lurar=() v id m s antal=0
  for v in LUR_A1 LUR_A2 LUR_A3 LUR_B; do [ -n "${!v:-}" ] && lurar+=("$v"); done
  [ "${#lurar[@]}" -gt 0 ] || { echo "st2-ljud: inga LUR_A1/LUR_A2/LUR_A3/LUR_B i kiosk.env — inget att koppla." >&2; return 1; }
  # Kontrollera ALLA först, så att en saknad lur inte lämnar en halv koppling.
  for v in "${lurar[@]}"; do find_node IN "${!v}" >/dev/null || return 1; done
  [ -z "${LUR_B:-}" ] || find_node UT "$LUR_B" >/dev/null || return 1

  def_sink=$(pactl get-default-sink 2>/dev/null || true)
  def_src=$(pactl get-default-source 2>/dev/null || true)
  loss
  for v in "${lurar[@]}"; do
    id="${v#LUR_}"                      # A1 / A2 / A3 / B
    m=$(find_node IN "${!v}")
    pactl set-source-volume "$m" "$LUR_VOL_IN" 2>/dev/null || true
    pactl load-module module-remap-source master="$m" source_name="xy_lur_$id" \
      source_properties="device.description=XY-lur-$id" >/dev/null
    s=$(find_node UT "${!v}" 2>/dev/null || true)
    [ -n "$s" ] && pactl set-sink-volume "$s" "$LUR_VOL_UT" 2>/dev/null || true
    antal=$((antal + 1))
  done
  # Sida A:s ljud i alla A-lurarna (bara UT kombineras — mikarna mixas aldrig).
  local sA=()
  for v in LUR_A1 LUR_A2 LUR_A3; do
    [ -n "${!v:-}" ] || continue
    s=$(find_node UT "${!v}" 2>/dev/null || true)
    [ -n "$s" ] && sA+=("$s")
  done
  if [ "${#sA[@]}" -gt 0 ]; then
    pactl load-module module-combine-sink sink_name=xy_lurar_A \
      sink_properties=device.description=XY-lurar-A slaves="$(IFS=,; echo "${sA[*]}")" >/dev/null
  fi
  # B-lurens hörsnäcka (allt Lögndetektorns ljud; frågorna även via setSinkId på etiketten XY-lur-B).
  if [ -n "${LUR_B:-}" ]; then
    s=$(find_node UT "$LUR_B")
    pactl load-module module-remap-sink master="$s" sink_name="xy_lur_B_ut" \
      sink_properties="device.description=XY-lur-B" >/dev/null
  fi
  # De nya enheterna får aldrig bli standard för resten av NUC:en.
  [ -n "$def_sink" ] && pactl set-default-sink "$def_sink" 2>/dev/null || true
  [ -n "$def_src" ] && pactl set-default-source "$def_src" 2>/dev/null || true
  echo "st2-ljud: $antal lurar kopplade (egna enheter, ingen mix):"
  status
}

status() {
  pactl list short sources 2>/dev/null | awk '$2 ~ /^xy_lur_/ {print "  in  " $2}'
  pactl list short sinks 2>/dev/null | awk '$2 ~ /^xy_lur/ {print "  ut  " $2}'
}

format() {
  local d="$HOME/.config/wireplumber/main.lua.d" f
  f="$d/51-xy-lurar.lua"
  mkdir -p "$d"
  cat >"$f" <<'LUA'
-- X&Y station 2 (minnestest deploy/nuc/st2-ljud.sh format): telefonlurarnas JieLi-donglar i 16 bit ut,
-- annars räcker inte USB-bandbredden till tre lurar (in+ut) i samma hubb. Ta bort filen = ångra.
table.insert(alsa_monitor.rules, {
  matches = { { { "node.name", "matches", "alsa_output.usb-JieLi_Technology_USB_Audio*" } } },
  apply_properties = { ["audio.format"] = "S16LE" },
})
-- Inget strömminne: ljudet går dit kiosken säger (PULSE_SINK / setSinkId), inte dit "Google Chrome" spelade senast.
stream_defaults.properties["restore-target"] = false
LUA
  echo "st2-ljud: skrev $f — startar om ljudet (pipewire + wireplumber)."
  systemctl --user restart wireplumber pipewire pipewire-pulse
  sleep 3
  pactl list short sinks 2>/dev/null | grep -i jieli || true
}

# Alla lurar i kiosk.env finns på USB med både in och ut? Skriver vad som saknas. 0 = allt finns.
koll() {
  local v fel=0
  for v in LUR_A1 LUR_A2 LUR_A3 LUR_B; do
    [ -n "${!v:-}" ] || continue
    if ! find_node IN "${!v}" >/dev/null 2>&1 || ! find_node UT "${!v}" >/dev/null 2>&1; then
      echo "st2-ljud: ${v#LUR_}-luren (port ${!v}) saknas på USB." >&2
      fel=1
    fi
  done
  if [ "$fel" = 1 ]; then
    echo "  → Stäng av NUC:en, kolla att donglen sitter i rätt uttag, starta igen. Koppla aldrig om med NUC:en igång." >&2
    echo "  → Kärnans förklaring: journalctl -k -b | grep -iE 'bandwidth|disconnect'" >&2
  else
    echo "st2-ljud: alla lurar finns på USB."
  fi
  return "$fel"
}

# --- Vakten: laga XY-lurar-A efter ett glapp (Josef 2026-11-28) ---
# Glappar en A-lur (donglen kopplas ur och in igen) hittar mikarna (remap-source) och B-lurens hörsnäcka
# (remap-sink) tillbaka av sig själva. Men combine-sinken XY-lurar-A tappar den lurens hörsnäcka för gott
# ("mod.combine-stream: target not found", minnest-01 13:16): den luren blir tyst tills stationen startas om.
# Vakten ser när en ljudenhet kommer eller går, väntar tills det lugnat sig och bygger då om BARA XY-lurar-A
# (mikarna rörs inte, så appens öppna lurspår lever kvar) och flyttar tillbaka Chromes ljud dit.
#   bash deploy/nuc/st2-ljud.sh vakt     # kiosk.sh startar den efter "koppla" (en åt gången, pid-fil)
#   bash deploy/nuc/st2-ljud.sh laga     # en kontroll + lagning nu (för hand)

# Lurens hörsnäcka finns men saknas i XY-lurar-A? 0 = trasig (behöver lagas), 1 = hel eller inget att göra.
a_trasig() {
  local v s ut finns=0
  [ -n "${LUR_A1:-}" ] || return 1
  ut=$(pw-link -o 2>/dev/null) || return 1
  pactl list short sinks 2>/dev/null | awk '{print $2}' | grep -qx xy_lurar_A && finns=1
  for v in LUR_A1 LUR_A2 LUR_A3; do
    [ -n "${!v:-}" ] || continue
    s=$(find_node UT "${!v}" 2>/dev/null) || continue   # luren är borta just nu: vänta tills den är tillbaka
    [ "$finns" = 1 ] || return 0
    printf '%s\n' "$ut" | grep -qxF "output.xy_lurar_A_${s}:output_FL" || return 0
  done
  return 1
}

laga_a() {
  local sA=() v s id def
  for v in LUR_A1 LUR_A2 LUR_A3; do
    [ -n "${!v:-}" ] || continue
    s=$(find_node UT "${!v}" 2>/dev/null) || continue
    pactl set-sink-volume "$s" "$LUR_VOL_UT" 2>/dev/null || true
    sA+=("$s")
  done
  [ "${#sA[@]}" -gt 0 ] || return 0
  def=$(pactl get-default-sink 2>/dev/null || true)
  for id in $(pactl list short modules 2>/dev/null | awk '/sink_name=xy_lurar_A/ {print $1}'); do
    pactl unload-module "$id" 2>/dev/null || true
  done
  pactl load-module module-combine-sink sink_name=xy_lurar_A \
    sink_properties=device.description=XY-lurar-A slaves="$(IFS=,; echo "${sA[*]}")" >/dev/null
  [ "$def" = xy_lurar_A ] && pactl set-default-sink xy_lurar_A 2>/dev/null || true
  # Sida A på egen NUC (SIDA=A): Chromes ljud hamnade på en annan utgång när XY-lurar-A togs bort → tillbaka.
  # (SIDA=AB: route-loopen i st2-kiosk.sh flyttar själv tillbaka fönster A:s ljud inom 2 s.)
  if [ "${SIDA:-}" = A ]; then
    pactl -f json list sink-inputs 2>/dev/null | python3 -c '
import sys, json
try: d = json.load(sys.stdin)
except Exception: d = []
for x in d:
    p = x.get("properties", {})
    if "chrome" in (p.get("application.process.binary", "") + p.get("application.name", "")).lower():
        print(x.get("index"), x.get("sink"))
' | while read -r i sk; do
      # Rör inte en ström som appen själv lagt i en egen xy-utgång.
      pactl list short sinks 2>/dev/null | awk -v s="$sk" '$1==s {print $2}' | grep -q '^xy_lur_' && continue
      pactl move-sink-input "$i" xy_lurar_A 2>/dev/null || true
    done
  fi
  echo "st2-ljud: $(date +%H:%M:%S) XY-lurar-A lagad (${#sA[@]} lurar)."
}

laga() { if a_trasig; then laga_a; else echo "st2-ljud: XY-lurar-A är hel."; fi; }

vakt() {
  local pidfil="${XDG_RUNTIME_DIR:-/tmp}/st2-ljud-vakt.pid" gammal
  gammal=$(cat "$pidfil" 2>/dev/null || true)
  [ -n "$gammal" ] && [ "$gammal" != "$$" ] && kill "$gammal" 2>/dev/null || true
  echo $$ >"$pidfil"
  trap 'rm -f "$pidfil"' EXIT
  echo "st2-ljud: vakten igång (pid $$)."
  set +e
  local sig forra="" n=0
  while :; do
    # Billig koll var 2:a sekund: har listan med utgångar ändrats? Annars en full kontroll var 30:e sekund.
    sig=$(pactl list short sinks 2>/dev/null | awk '{print $2}' | sort | cksum)
    n=$((n + 1))
    if [ "$sig" != "$forra" ] || [ "$n" -ge 15 ]; then
      n=0
      [ "$sig" != "$forra" ] && [ -n "$forra" ] && sleep 3   # en lur kom/gick: låt det lugna sig först
      forra=$(pactl list short sinks 2>/dev/null | awk '{print $2}' | sort | cksum)
      if a_trasig; then sleep 2; a_trasig && laga_a; forra=$(pactl list short sinks 2>/dev/null | awk '{print $2}' | sort | cksum); fi
    fi
    sleep 2
  done
}

case "${1:-koppla}" in
  lista) usb_nodes | column -t -s $'\t' ;;
  koppla) koppla ;;
  status) status ;;
  loss) loss; echo "st2-ljud: XY-lur-* borttagna." ;;
  format) format ;;
  koll) koll ;;
  laga) laga ;;
  vakt) vakt ;;
  stoppa-vakt) p=$(cat "${XDG_RUNTIME_DIR:-/tmp}/st2-ljud-vakt.pid" 2>/dev/null) && kill "$p" 2>/dev/null; echo "st2-ljud: vakten stoppad." ;;
  *) echo "Användning: st2-ljud.sh lista|koppla|status|loss|format|koll|laga|vakt|stoppa-vakt" >&2; exit 1 ;;
esac
