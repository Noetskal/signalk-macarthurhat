#!/usr/bin/env bash
# MacArthur HAT v1.2 ohne OpenPlotter an Signal K anschließen (Raspberry Pi 4 und 5)
#
# Anleitung: https://github.com/Noetskal/signalk-macarthurhat
set -euo pipefail

# Die Pfade lassen sich zum Testen überschreiben.
BOOT=/boot/firmware; [[ -e "$BOOT/config.txt" ]] || BOOT=/boot
CONFIG_TXT="${CONFIG_TXT:-$BOOT/config.txt}"
CMDLINE_TXT="${CMDLINE_TXT:-$BOOT/cmdline.txt}"
QUADLET="${QUADLET:-$HOME/.config/containers/systemd/signalk-server.container}"
MODEL_FILE="${MODEL_FILE:-/proc/device-tree/model}"
ETC="${ETC:-/etc}"
TOKEN_FILE="${TOKEN_FILE:-$HOME/.signalk-doctor/signalk-token}"
SUDO="${SUDO-sudo}"

BEGIN="# === BEGIN MACARTHUR HAT ==="
END="# === END MACARTHUR HAT ==="
CAN_UNIT="$ETC/systemd/system/macarthur-can0.service"
MODULES="$ETC/modules-load.d/macarthur-i2c.conf"
LIB="${LIB:-/usr/local/lib/macarthur-hat}"
SCHALTER_UNIT="$ETC/systemd/system/macarthur-schalter.service"
SEATALK_UNIT="$ETC/systemd/system/macarthur-seatalk.service"
SEATALK_PORT=10141
HOTSPOT=macarthur-hotspot
HOTSPOT_IP=10.42.0.1
HOTSPOT_UNIT="$ETC/systemd/system/macarthur-hotspot.service"
HOTSPOT_DNS="$ETC/NetworkManager/dnsmasq-shared.d/macarthur-hat.conf"
BEFEHL="${BEFEHL:-/usr/local/bin/macarthur-hat}"
QUELLE="${QUELLE:-https://raw.githubusercontent.com/Noetskal/signalk-macarthurhat/main/macarthur-setup.sh}"
STAND="${STAND:-https://api.github.com/repos/Noetskal/signalk-macarthurhat/commits/main}"

# AUSWAHL enthält die gewählten Anschlüsse mit den Namen aus auswahl_fragen.
STANDARD="ais nmea0183 nmea2000 1wire i2c"
AUSWAHL=""

# Der passende Aufruf für Hinweise. Nach dem Einrichten gibt es den Befehl macarthur-hat.
start() {
    if [[ -x "$BEFEHL" ]]; then basename "$BEFEHL"
    elif [[ -f "$0" ]]; then echo "bash $0"
    else echo "bash <(curl -fsSL $QUELLE)"; fi
}

hilfe() {
    cat <<EOF
MacArthur HAT v1.2 ohne OpenPlotter an Signal K anschließen (Raspberry Pi 4 und 5)

Starten, führt durch die Einrichtung und prüft sie nach dem Neustart:
  $(start)
Einzelne Schritte:
  $(start) einrichten   Anschlüsse auswählen und einschalten
  $(start) pruefen      testen, Signal-K-Verbindungen anlegen
  $(start) hotspot      WLAN-Hotspot einrichten, ein- und ausschalten
                 (dazu: hotspot aendern, hotspot netzwerkport, hotspot loeschen)
  $(start) aktualisieren  neueste Version des Skripts von GitHub holen
  $(start) entfernen    alles wieder zurücknehmen

Als normaler Benutzer starten, nicht mit sudo. Das Skript fragt vor jeder
Änderung an der Boot-Konfiguration und legt Sicherungskopien an.
EOF
}

hat() { [[ " $AUSWAHL " == *" $1 "* ]]; }

# --- Oberfläche: im Terminal mit Pfeiltasten, sonst (UI=0) einfache Textfragen ---
UI=0 SPALTEN=80 ANTWORT=""
N="" FETT="" GRAU="" BLAU="" GRUEN="" GELB="" ROT=""
S_AKTIV="◆" S_FERTIG="◇" S_BALKEN="│" S_ANFANG="┌" S_ENDE="└" S_AN="◉" S_AUS="◯" S_ZEIGER="❯" S_OK="✔" S_WARN="▲" S_FEHLER="✖"
S_WARTEN=(◒ ◐ ◓ ◑)

oberflaeche() {
    local groesse
    [[ -t 0 && -t 1 && "${TERM:-dumb}" != dumb ]] || return 0
    groesse=$(stty size 2>/dev/null) || return 0
    (( ${groesse% *} >= 16 && ${groesse#* } >= 30 )) || return 0
    [[ "$(locale charmap 2>/dev/null)" == UTF-8 ]] || export LC_ALL=C.UTF-8
    UI=1
    N=$'\e[0m' FETT=$'\e[1m' GRAU=$'\e[90m' BLAU=$'\e[36m' GRUEN=$'\e[32m' GELB=$'\e[33m' ROT=$'\e[31m'
    # Die Textkonsole am Bildschirm des Pi kennt nicht alle Zeichen.
    if [[ "$TERM" == linux ]]; then
        S_AKTIV="*" S_FERTIG="+" S_AN="[x]" S_AUS="[ ]" S_ZEIGER=">" S_OK="+" S_WARN="!" S_FEHLER="x" S_WARTEN=("|" "/" "-" "\\")
    fi
    trap 'printf "\e[?25h"' EXIT
    trap 'printf "\n"; exit 130' INT
}

# Text wortweise umbrechen: umbrechen <Text> <Breite>
umbrechen() {
    local absatz wort zeile
    while IFS= read -r absatz; do
        zeile=""
        # Eingerückte Zeilen bleiben, wie sie sind.
        if [[ "$absatz" == " "* ]]; then printf '%s\n' "$absatz"; continue; fi
        for wort in $absatz; do
            if [[ -n "$zeile" ]] && (( ${#zeile} + ${#wort} + 1 > $2 )); then printf '%s\n' "$zeile"; zeile=""; fi
            zeile+="${zeile:+ }$wort"
        done
        printf '%s\n' "$zeile"
    done <<<"$1"
}

breite() { local g; g=$(stty size 2>/dev/null) && SPALTEN=${g#* }; (( SPALTEN <= 100 )) || SPALTEN=100; }
kurz()   { local n=$((SPALTEN - ${2:-4})); if (( ${#1} > n )); then printf '%s' "${1:0:n-1}…"; else printf '%s' "$1"; fi; }

# absatz <erstes Zeichen> <Text> [Farbe]: Text mit Balken am linken Rand. HOEHE zählt die Zeilen mit.
HOEHE=0
absatz() {
    local z vorne=$1
    while IFS= read -r z; do
        printf '%s  %s%s%s\n' "$vorne" "${3:-}" "$z" "$N"
        vorne="$GRAU$S_BALKEN$N"; HOEHE=$((HOEHE + 1))
    done < <(umbrechen "$2" $((SPALTEN - 4)))
}
meldung() {
    local z vorne=$1
    breite
    while IFS= read -r z; do
        printf '%s  %s %s\n' "$GRAU$S_BALKEN$N" "$vorne" "$z"; vorne=" "
    done < <(umbrechen "$2" $((SPALTEN - 6)))
}

ok()     { if [[ $UI = 1 ]]; then meldung "$GRUEN$S_OK$N" "$*"; else printf '[OK]  %s\n' "$*"; fi; }
info()   { if [[ $UI = 1 ]]; then meldung "$GRAU·$N" "$*"; else printf '[i]   %s\n' "$*"; fi; }
warn()   { if [[ $UI = 1 ]]; then meldung "$GELB$S_WARN$N" "$*"; else printf '[!]   %s\n' "$*"; fi; }
fehler() {
    if [[ $UI = 1 ]]; then breite; { printf '%s\n' "$GRAU$S_BALKEN$N"; absatz "$ROT$S_FEHLER$N" "$*"; } >&2
    else printf '[X]   %s\n' "$*" >&2; fi
    exit 1
}
titel() {
    if [[ $UI = 1 ]]; then printf '%s\n%s  %s\n' "$GRAU$S_BALKEN$N" "$GRUEN$S_FERTIG$N" "$FETT$*$N"
    else printf '\n== %s ==\n' "$*"; fi
}
anfang() { if [[ $UI = 1 ]]; then printf '\n%s  %s\n' "$GRAU$S_ANFANG$N" "$BLAU$FETT$1$N $GRAU$2$N"; else printf '%s, %s\n' "$1" "$2"; fi; }
ende()   { if [[ $UI = 1 ]]; then printf '%s\n%s  %s\n\n' "$GRAU$S_BALKEN$N" "$GRAU$S_ENDE$N" "$1"; else printf '\n%s\n' "$1"; fi; }

# Eine Taste lesen, Ergebnis in TASTE.
taste() {
    local k r=""
    IFS= read -rsn1 k || { TASTE=esc; return; }
    case "$k" in
        $'\e') IFS= read -rsn2 -t 0.1 r || true
               case "$r" in '[A'|OA) TASTE=hoch ;; '[B'|OB) TASTE=runter ;; '[C'|OC|'[D'|OD) TASTE=seite ;; *) TASTE=esc ;; esac ;;
        "")    TASTE=enter ;;
        *)     TASTE=$k ;;
    esac
}

# Eine offene Frage zeichnen, danach durch Frage und Antwort ersetzen.
frage_auf()  { breite; HOEHE=0; printf '\e[?25l%s\n' "$GRAU$S_BALKEN$N"; }
frage_kopf() {
    absatz "$BLAU$S_AKTIV$N" "${1%%$'\n'*}" "$FETT"
    [[ "$1" != *$'\n'* ]] || absatz "$GRAU$S_BALKEN$N" "${1#*$'\n'}"
}
frage_fuss() { printf '%s\n' "$GRAU$S_ENDE  $(kurz "$1")$N"; HOEHE=$((HOEHE + 1)); }
frage_weg()  { printf '\e[%sA\r\e[J' "$HOEHE"; HOEHE=0; }
frage_zu()   {
    frage_weg
    absatz "$GRUEN$S_FERTIG$N" "${1%%$'\n'*}"
    absatz "$GRAU$S_BALKEN$N" "$2" "$GRAU"
    printf '\e[?25h'
}

# frage <Text> [ja]: mit "ja" ist Ja vorausgewählt. Die erste Zeile ist die Überschrift.
frage() {
    local a ja=0
    if [[ $UI = 0 ]]; then
        read -r -p "$1 [j/N] " a || a=""
        [[ "$a" =~ ^[jJyY] ]]; return
    fi
    [[ "${2:-}" != ja ]] || ja=1
    frage_auf
    while :; do
        frage_kopf "$1"
        if [[ $ja = 1 ]]; then a="$BLAU●$N ${FETT}Ja$N   $GRAU○ Nein$N"; else a="$GRAU○ Ja$N   $BLAU●$N ${FETT}Nein$N"; fi
        printf '%s  %s\n' "$GRAU$S_BALKEN$N" "$a"; HOEHE=$((HOEHE + 1))
        frage_fuss "Pfeiltasten, Enter: weiter"
        taste
        case "$TASTE" in
            hoch|runter|seite|" ") ja=$((1 - ja)) ;;
            j|J|y|Y) ja=1; break ;;
            n|N|esc) ja=0; break ;;
            enter)   break ;;
        esac
        frage_weg
    done
    frage_zu "$1" "$([[ $ja = 1 ]] && echo Ja || echo Nein)"
    [[ $ja = 1 ]]
}

# eingabe <Text> <Vorgabe> [geheim]: Ergebnis in ANTWORT. "geheim" verdeckt sie danach.
eingabe() {
    if [[ $UI = 0 ]]; then
        read -r -p "$1${2:+ [$2]}: " ANTWORT || return 1
        ANTWORT=${ANTWORT:-$2}; return
    fi
    frage_auf; printf '\e[?25h'
    frage_kopf "$1"
    IFS= read -re -i "$2" -p "$(printf '\001%s\002%s\001%s\002  ' "$GRAU" "$S_BALKEN" "$N")" ANTWORT || { printf '\n'; return 1; }
    HOEHE=$((HOEHE + 1)); frage_zu "$1" "$([[ "${3:-}" == geheim ]] && echo "••••••••" || echo "$ANTWORT")"
}

# liste <eine|mehrere> <Text> <Vorgaben> <Wert> <Beschriftung> ...: Ergebnis in ANTWORT.
liste() {
    local art=$1 text=$2 an=" $3 " i pos=0 zeichen farbe namen="" werte=() texte=() neu; shift 3
    while (( $# )); do werte+=("$1"); texte+=("$2"); shift 2; done
    if [[ $UI = 0 ]]; then liste_text "$@"; return; fi
    if [[ $art == eine ]]; then
        for i in "${!werte[@]}"; do [[ "$an" != *" ${werte[i]} "* ]] || pos=$i; done
    fi
    frage_auf
    while :; do
        frage_kopf "$text"
        for i in "${!werte[@]}"; do
            if [[ $art == eine ]]; then zeichen=""
            elif [[ "$an" == *" ${werte[i]} "* ]]; then zeichen="$GRUEN$S_AN$N "
            else zeichen="$GRAU$S_AUS$N "; fi
            if (( i == pos )); then farbe="$BLAU$S_ZEIGER$N $zeichen$FETT"; else farbe="  $zeichen"; fi
            printf '%s  %s%s%s\n' "$GRAU$S_BALKEN$N" "$farbe" "$(kurz "${texte[i]}" 10)" "$N"; HOEHE=$((HOEHE + 1))
        done
        if [[ $art == eine ]]; then frage_fuss "Pfeiltasten, Enter: weiter"
        else frage_fuss "Pfeiltasten, Leertaste: an/aus, Enter: weiter"; fi
        taste
        case "$TASTE" in
            hoch)   pos=$(( (pos + ${#werte[@]} - 1) % ${#werte[@]} )) ;;
            runter) pos=$(( (pos + 1) % ${#werte[@]} )) ;;
            " ")    if [[ $art == mehrere ]]; then
                        if [[ "$an" == *" ${werte[pos]} "* ]]; then an=${an/" ${werte[pos]} "/ }; else an+="${werte[pos]} "; fi
                    fi ;;
            enter)  break ;;
            esc)    frage_zu "$text" "Abgebrochen"; return 1 ;;
        esac
        frage_weg
    done
    neu=""
    if [[ $art == eine ]]; then neu=${werte[pos]}; namen=${texte[pos]}
    else
        for i in "${!werte[@]}"; do
            [[ "$an" != *" ${werte[i]} "* ]] || { neu+="${neu:+ }${werte[i]}"; namen+="${namen:+, }${texte[i]%% (*}"; }
        done
    fi
    ANTWORT=$neu
    frage_zu "$text" "${namen:-nichts ausgewählt}"
}

# Dasselbe mit Nummern. Benutzt die Variablen von liste.
liste_text() {
    local a n nummern=""
    for i in "${!werte[@]}"; do [[ "$an" != *" ${werte[i]} "* ]] || nummern+="${nummern:+ }$((i + 1))"; done
    printf '%s\n' "$text"
    for i in "${!werte[@]}"; do printf '  %s  %s\n' "$((i + 1))" "${texte[i]}"; done
    while :; do
        read -r -p "Nummer$([[ $art == eine ]] || echo "n mit Leerzeichen"), Enter für [$nummern]: " a || a=""
        a=${a//,/ }; [[ -n "${a// /}" ]] || a=$nummern
        neu=" "
        for n in $a; do
            [[ "$n" =~ ^[1-9]$ ]] && (( n <= ${#werte[@]} )) || { warn "Bitte nur Nummern von 1 bis ${#werte[@]} eingeben."; continue 2; }
            [[ "$neu" == *" ${werte[n-1]} "* ]] || neu+="${werte[n-1]} "
        done
        break
    done
    # Immer in der Reihenfolge der Liste.
    ANTWORT=""
    for i in "${!werte[@]}"; do [[ "$neu" != *" ${werte[i]} "* ]] || ANTWORT+="${ANTWORT:+ }${werte[i]}"; done
    [[ $art != eine ]] || ANTWORT=${ANTWORT%% *}
}

# lauf <Text> <Befehl> ...: führt einen Schritt aus und zeigt nur das Ergebnis und Warnungen.
lauf() {
    local text=$1 log pid rc=0 i=0 z; shift
    if [[ $UI = 0 ]]; then titel "$text"; "$@"; return; fi
    log=$(mktemp); breite
    printf '%s\n\e[?25l' "$GRAU$S_BALKEN$N"
    (set -e; UI=0; "$@") >"$log" 2>&1 </dev/null & pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        printf '\r\e[K%s  %s' "$BLAU${S_WARTEN[i++ % 4]}$N" "$(kurz "$text")"; sleep 0.12
    done
    wait "$pid" || rc=$?
    printf '\r\e[K\e[?25h'
    if [[ $rc = 0 ]]; then printf '%s  %s\n' "$GRUEN$S_FERTIG$N" "$text"
    else
        printf '%s  %s\n' "$ROT$S_FEHLER$N" "$text"
        while IFS= read -r z; do printf '%s  %s\n' "$GRAU$S_BALKEN$N" "$z"; done < <(tail -8 "$log")
    fi
    while IFS= read -r z; do warn "${z#\[!\]   }"; done < <(grep '^\[!\]' "$log" || true)
    rm -f "$log"
    return $rc
}

# Gibt eine Datei ohne unseren Block aus.
ohne_block() {
    awk -v b="$BEGIN" -v e="$END" '$0==b{s=1;next} $0==e{s=0;next} !s' "$1"
}

marker_pruefen() {
    awk -v b="$BEGIN" -v e="$END" '
        $0==b{if(n)x=1;n=1;i=1} $0==e{if(!i)x=1;i=0} END{exit (x||i)}' "$1" \
        || fehler "$1: die MACARTHUR-Markierungen sind beschädigt. Bitte von Hand korrigieren."
}

# Aktive Zeilen, die auf diesem Pi gelten, ohne unseren Block und ohne Leerzeichen.
aktive_zeilen() {
    ohne_block "$CONFIG_TXT" | tr -d '\r' | awk -v pi="[pi$PI]" '
        BEGIN{g=1}
        /^[ \t]*\[/{g=(index($0,"[all]") || index($0,pi));next}
        g&&!/^[ \t]*(#|$)/{gsub(/[ \t]/,"");print}'
}

# Sicherungskopie anlegen, dann den Inhalt von stdin schreiben.
schreiben() {
    local ziel=$1 rechte=$2 tmp
    tmp=$(mktemp); cat >"$tmp"
    if [[ -e "$ziel" ]] && cmp -s "$tmp" "$ziel"; then
        rm -f "$tmp"; ok "$ziel ist schon richtig"; return 0
    fi
    if [[ -e "$ziel" ]]; then
        $rechte cp "$ziel" "$ziel.bak.$(date +%Y%m%d-%H%M%S)"
    fi
    $rechte mkdir -p "$(dirname "$ziel")"
    $rechte cp "$tmp" "$ziel"
    [[ -z "$rechte" ]] || $rechte chmod 0644 "$ziel"
    cmp -s "$tmp" "$ziel" || fehler "$ziel wurde nicht richtig geschrieben. Sicherung: $ziel.bak.*"
    rm -f "$tmp"; ok "$ziel geschrieben"
}

# Modell erkennen. Pi 4 und Pi 5 haben dieselben Pins, aber andere UART-Nummern.
modell() {
    local m
    m=$(tr -d '\0' <"$MODEL_FILE" 2>/dev/null) || m=""
    case "$m" in
        *"Raspberry Pi 5"*|*"Compute Module 5"*) PI=5; NMEA_PORTS=(/dev/ttyAMA2 /dev/ttyAMA4) ;;
        *"Raspberry Pi 4"*|*"Compute Module 4"*) PI=4; NMEA_PORTS=(/dev/ttyAMA3 /dev/ttyAMA5) ;;
        *) fehler "Das Skript ist nur für den Raspberry Pi 4 und 5. Erkannt: ${m:-unbekannt}" ;;
    esac
}

# Bisherige Auswahl aus der Boot-Konfiguration lesen.
auswahl_lesen() {
    AUSWAHL=$(sed -n 's/^# Auswahl: //p' "$CONFIG_TXT" | tail -1)
    [[ -z "$AUSWAHL" ]] || return 0
    # Eingerichtet mit einer früheren Fassung, die immer alles eingeschaltet hat.
    if grep -qxF "$BEGIN" "$CONFIG_TXT"; then
        AUSWAHL=$STANDARD
        [[ ! -e "$SEATALK_UNIT" ]] || AUSWAHL+=" seatalk1"
        [[ ! -e "$SCHALTER_UNIT" ]] || AUSWAHL+=" schalter"
    fi
}

auswahl_fragen() {
    local text="Welche Anschlüsse des HAT möchtest du benutzen?"
    [[ $PI != 4 ]] || text+=$'\n'"Auf dem Pi 4 schaltet AIS das eingebaute Bluetooth ab, weil es dieselbe Schnittstelle braucht."
    while :; do
        liste mehrere "$text" "${AUSWAHL:-$STANDARD}" \
            ais      "AIS (MAIANA)" \
            nmea0183 "NMEA 0183 (Wind, GPS, Funkgerät)" \
            nmea2000 "NMEA 2000" \
            1wire    "1-Wire (Temperatur)" \
            i2c      "I2C-Sensoren (Luftdruck, Kompass)" \
            seatalk1 "Seatalk1 (nur Empfang)" \
            schalter "Ein/Aus-Schalter (12V SW fährt den Pi herunter)" \
            || fehler "Abgebrochen, es wurde nichts geändert."
        [[ -z "$ANTWORT" ]] || break
        text="Bitte mindestens einen Anschluss auswählen."
    done
    if [[ " $ANTWORT " == *" schalter "* ]] && ! hat schalter; then
        text=$ANTWORT
        if frage "Versorgt das 12-V-Strommodul des HAT den Pi mit Strom?"$'\n'"Nur dann ist der Schalter sinnvoll. Bei Nein lasse ich ihn weg."; then ANTWORT=$text
        else ANTWORT=${text/schalter/}; ANTWORT=${ANTWORT% }; fi
    fi
    AUSWAHL=$ANTWORT
    [[ -n "$AUSWAHL" ]] || fehler "Kein Anschluss ausgewählt, es wurde nichts geändert."
    [[ $UI = 1 ]] || ok "Auswahl: $AUSWAHL"
}

# Gerätedateien, die Signal K für die Auswahl braucht.
geraete() {
    if hat ais; then echo /dev/ttyAMA0; fi
    if hat nmea0183; then printf '%s\n' "${NMEA_PORTS[@]}"; fi
    if hat i2c; then echo /dev/i2c-1; fi
}

boot_zeilen() {
    if hat ais; then
        if [[ $PI = 4 ]]; then printf '%s\n' enable_uart=1 dtoverlay=disable-bt
        else echo dtparam=uart0=on; fi
    fi
    if hat nmea0183; then
        if [[ $PI = 4 ]]; then printf '%s\n' dtoverlay=uart3 dtoverlay=uart5
        else printf '%s\n' dtoverlay=uart2-pi5 dtoverlay=uart4-pi5; fi
    fi
    if hat nmea2000; then
        printf '%s\n' dtparam=spi=on dtoverlay=mcp251xfd,spi0-1,oscillator=20000000,interrupt=25
    fi
    if hat 1wire; then echo dtoverlay=w1-gpio,gpiopin=19; fi
    if hat i2c; then echo dtparam=i2c_arm=on; fi
    # Hält das Strommodul an, solange der Pi läuft, und schaltet es am Ende ab.
    if hat schalter; then echo dtoverlay=gpio-poweroff,gpiopin=26,active_low=1; fi
}

# Overlays, die Pins der gewählten Anschlüsse belegen oder dasselbe Gerät anders einrichten.
konflikte() {
    local m="nichts"
    if [[ $PI = 4 ]]; then
        if hat ais; then m+="|miniuart-bt|midi-uart0"; fi
        if hat nmea0183; then m+="|uart[35]|midi-uart[35]|i2c[35]|pwm|w1-gpio(-pullup)?(,pullup.*)?$"; fi
        if hat nmea2000; then m+="|uart4|midi-uart4|i2c4"; fi
    else
        if hat ais; then m+="|midi-uart0"; fi
        if hat nmea0183; then m+="|uart[24]|midi-uart[24]|i2c[23]-pi5|pwm|w1-gpio(-pullup)?(,pullup.*)?$"; fi
        if hat nmea2000; then m+="|uart3|midi-uart3"; fi
        if hat i2c; then m+="|i2c1-pi5"; fi
    fi
    if hat nmea2000; then m+="|mcp251|spi0"; fi
    if hat 1wire; then m+="|w1-gpio|spi1-|pwm"; fi
    if hat seatalk1; then m+="|spi1-"; fi
    if hat schalter; then m+="|spi1-|gpio-poweroff|gpio-shutdown"; fi
    aktive_zeilen | grep -E "^dtoverlay=($m)" \
        | grep -vxF -f <(boot_zeilen; boot_zeilen | sed -n 's/-pi5$//p'; echo "#") || true
}

boot_block() {
    local da z
    da=$(aktive_zeilen)
    printf '%s\n[all]\n' "$BEGIN"
    echo "# Auswahl: $AUSWAHL"
    while IFS= read -r z; do
        # Schon an anderer Stelle eingeschaltet: nicht doppelt laden.
        if grep -qxF "$z" <<<"$da" \
            || { [[ "$z" == dtoverlay=uart?-pi5 ]] && grep -qxF "${z%-pi5}" <<<"$da"; } \
            || { [[ "$z" == dtparam=uart0=on ]] && grep -qE '^dtoverlay=uart0(-pi5)?$' <<<"$da"; }; then
            echo "# schon weiter oben: $z"
        else
            echo "$z"
        fi
    done < <(boot_zeilen)
    echo "$END"
}

can_dienst() {
    cat <<'EOF'
[Unit]
Description=NMEA 2000 auf can0 starten (MacArthur HAT)
BindsTo=sys-subsystem-net-devices-can0.device
After=sys-subsystem-net-devices-can0.device

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/ip link set can0 type can bitrate 250000 restart-ms 100
ExecStart=/usr/sbin/ip link set can0 txqueuelen 1000
ExecStart=/usr/sbin/ip link set can0 up
ExecStop=/usr/sbin/ip link set can0 down

[Install]
WantedBy=sys-subsystem-net-devices-can0.device
EOF
}

# Fährt den Pi herunter, wenn 12V SW abgeschaltet wird. GPIO21 ist an, solange
# dort 12 V anliegen. Reagiert nur, wenn seit dem Start schon einmal 12 V da
# waren: Ohne Boot, nur am USB-Netzteil, bleibt der Pi also an.
schalter_programm() {
    cat <<'EOF'
#!/bin/sh
pinctrl set 21 ip pn
bereit=0 an=0 aus=0
while sleep 1; do
    case "$(pinctrl get 21)" in
        *"| hi"*) an=$((an + 1)); aus=0 ;;
        *"| lo"*) aus=$((aus + 1)); an=0 ;;
        *)        an=0; aus=0 ;;
    esac
    if [ "$bereit" = 0 ] && [ "$an" -ge 3 ]; then
        bereit=1
        echo "12V SW ist an, der Schalter wird überwacht"
    fi
    if [ "$bereit" = 1 ] && [ "$aus" -ge 3 ]; then
        echo "12V SW ist aus, der Pi fährt herunter"
        systemctl poweroff
        exit 0
    fi
done
EOF
}

schalter_dienst() {
    cat <<EOF
[Unit]
Description=Ein/Aus-Schalter am MacArthur HAT

[Service]
ExecStart=/bin/sh $LIB/schalter.sh
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

# Liest Seatalk1 an GPIO20 und schickt $STALK-Sätze an Signal K. Das läuft als
# eigener Dienst, weil einem Signal-K-Container die Python-Bibliothek gpiod fehlt.
seatalk_programm() {
    cat <<'EOF'
"""Seatalk1 von GPIO20 lesen und als $STALK-Sätze per UDP an Signal K schicken."""
import socket
import sys
import time
from datetime import timedelta

GPIO = 20
BIT_NS = 1_000_000_000 / 4800


class Decoder:
    """4800 Baud, 1 Startbit, 8 Datenbits, 1 Befehlsbit, 1 Stoppbit. level: 1 ist Ruhe."""

    def __init__(self, send):
        self.send = send
        self.level = 1
        self.start = None
        self.message = []

    def edge(self, t, level):
        self.advance(t)
        if self.start is None and level == 0 and self.level == 1:
            self.start, self.count, self.value = t, 0, 0
        self.level = level

    def advance(self, t):
        """Wertet alle Bits aus, deren Mitte vor t liegt."""
        while self.start is not None and self.start + (self.count + 0.5) * BIT_NS <= t:
            n, self.count = self.count, self.count + 1
            if n == 0 and self.level == 1:
                self.start = None  # nur eine Störung
            elif 1 <= n <= 9:
                self.value |= self.level << (n - 1)
            elif n == 10:
                self.start = None
                if self.level == 1:
                    self.byte(self.value)
                else:
                    self.message = []

    def byte(self, value):
        if value & 0x100:
            self.message = [value & 0xFF]
        elif self.message:
            self.message.append(value)
        m = self.message
        # Die unteren vier Bits des zweiten Bytes geben die Länge an.
        if len(m) >= 3 and len(m) == 3 + (m[1] & 0x0F):
            self.message = []
            body = "STALK," + ",".join("%02X" % b for b in m)
            checksum = 0
            for c in body.encode():
                checksum ^= c
            self.send("$%s*%02X\r\n" % (body, checksum))


def find_chip(gpiod):
    import glob
    for path in sorted(glob.glob("/dev/gpiochip*")):
        if gpiod.is_gpiochip_device(path):
            with gpiod.Chip(path) as chip:
                if chip.get_info().label in ("pinctrl-rp1", "pinctrl-bcm2711"):
                    return path
    sys.exit("GPIO des Raspberry Pi nicht gefunden")


def main():
    import gpiod
    from gpiod.line import Bias, Edge

    out = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    seen = False

    def send(sentence):
        nonlocal seen
        if not seen:
            seen = True
            print("Erste Seatalk1-Daten:", sentence.strip(), flush=True)
        out.sendto(sentence.encode(), ("127.0.0.1", int(sys.argv[1])))

    decoder = Decoder(send)
    settings = gpiod.LineSettings(edge_detection=Edge.BOTH, bias=Bias.DISABLED)
    with gpiod.request_lines(find_chip(gpiod), consumer="seatalk1",
                             config={GPIO: settings}, event_buffer_size=1024) as line:
        while True:
            if line.wait_edge_events(timedelta(milliseconds=20) if decoder.start else None):
                for e in line.read_edge_events():
                    # Das HAT dreht das Signal um: Ruhe ist am Pin 0.
                    rising = e.event_type is e.Type.RISING_EDGE
                    decoder.edge(e.timestamp_ns, 0 if rising else 1)
            else:
                # Seit 20 ms keine Flanke, also ist das letzte Byte vollständig.
                decoder.advance(time.monotonic_ns() - 5_000_000)


if __name__ == "__main__":
    main()
EOF
}

seatalk_dienst() {
    cat <<EOF
[Unit]
Description=Seatalk1 am MacArthur HAT für Signal K

[Service]
User=$(id -un)
SupplementaryGroups=gpio
ExecStart=/usr/bin/python3 -I $LIB/seatalk.py $SEATALK_PORT
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
}

# Container-Datei mit unseren Geräten im Block USER ADDITIONS.
container_datei() {
    local rest zeilen="" g
    rest=$(ohne_block "$QUADLET")
    for g in $(geraete); do
        grep -qE "^AddDevice=-?$g(:|\$)" <<<"$rest" || zeilen+="AddDevice=-$g"$'\n'
    done
    awk -v b="$BEGIN" -v e="$END" -v z="$zeilen" '
        /^# === END USER ADDITIONS ===/ && z!="" {print b; printf "%s", z; print e}
        {print}' <<<"$rest"
}

voraussetzungen() {
    [[ $EUID -ne 0 || -n "${TESTLAUF:-}" ]] || fehler "Bitte ohne sudo starten, als der Benutzer, unter dem Signal K läuft."
    modell
    [[ -r "$CONFIG_TXT" ]] || fehler "$CONFIG_TXT nicht gefunden."
    marker_pruefen "$CONFIG_TXT"
    # Mit dem Universal Installer läuft Signal K im Container, sonst meist direkt auf dem Pi.
    CONTAINER=0
    if [[ -e "$QUADLET" ]]; then
        CONTAINER=1
        [[ -w "$QUADLET" ]] || fehler "$QUADLET ist nicht beschreibbar."
        grep -q '^# === END USER ADDITIONS ===' "$QUADLET" || fehler "$QUADLET hat keinen Block USER ADDITIONS."
        marker_pruefen "$QUADLET"
    fi
    auswahl_lesen
}

neustart_hinweis() {
    if [[ $CONTAINER = 1 ]]; then echo "systemctl --user restart signalk-server"
    else echo "sudo systemctl restart signalk"; fi
}

# dienst <Datei>: Unit von stdin schreiben und beim Start aktivieren.
dienst() {
    schreiben "$1" "$SUDO"
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable "$(basename "$1")"
}

dienst_entfernen() {
    [[ -e "$1" ]] || return 0
    $SUDO systemctl disable --now "$(basename "$1")" || true
    $SUDO rm -f "$1"
    $SUDO systemctl daemon-reload
    ok "$(basename "$1") entfernt"
}

# Zeigt, was sich an der Boot-Konfiguration ändert, und fragt nach.
aenderung_bestaetigen() {
    local z neu alt
    if [[ $UI = 0 ]]; then
        diff -u --label vorher --label nachher "$CONFIG_TXT" "$1" || true
        frage "Diese Änderung schreiben?"; return
    fi
    neu=$(diff "$CONFIG_TXT" "$1" | sed -n 's/^> *\([^[# ]\)/\1/p' || true)
    alt=$(diff "$CONFIG_TXT" "$1" | sed -n 's/^< *\([^[# ]\)/\1/p' || true)
    titel "Änderung an $CONFIG_TXT"
    while IFS= read -r z; do [[ -z "$z" ]] || printf '%s  %s\n' "$GRAU$S_BALKEN$N" "$GRUEN+ $z$N"; done <<<"$neu"
    while IFS= read -r z; do [[ -z "$z" ]] || printf '%s  %s\n' "$GRAU$S_BALKEN$N" "$ROT- $z$N"; done <<<"$alt"
    frage "So schreiben?"$'\n'"Vorher wird eine Sicherungskopie angelegt." ja
}

# Legt das Skript als Befehl macarthur-hat ab, damit es an Bord ohne Internet startet.
# GitHub liefert die Datei unter main noch bis zu fünf Minuten nach einer Änderung in der
# alten Fassung aus. Deshalb erst den neuesten Stand erfragen und genau diesen laden.
neueste_holen() {
    local stand
    stand=$(curl -fsSL -m 20 -H "Accept: application/vnd.github.sha" "$STAND") || return 1
    [[ "$stand" =~ ^[0-9a-f]{40}$ ]] || return 1
    curl -fsSL -m 20 "${QUELLE/\/main\//\/$stand\/}" -o "$1"
}

befehl_installieren() {
    local t
    [[ ! "$0" -ef "$BEFEHL" ]] || return 0
    t=$(mktemp)
    if [[ -f "$0" ]]; then cp "$0" "$t"; else neueste_holen "$t" || curl -fsSL -m 20 "$QUELLE" -o "$t" || true; fi
    if [[ -s "$t" ]] && bash -n "$t" 2>/dev/null; then
        $SUDO install -D -m 0755 "$t" "$BEFEHL"
        ok "Ab jetzt startest du das Skript mit: $(basename "$BEFEHL")"
    else warn "Der Befehl $(basename "$BEFEHL") konnte nicht angelegt werden."; fi
    rm -f "$t"
}

# Der Befehl ist eine Kopie auf dem Pi und bleibt sonst auf dem alten Stand.
aktualisieren() {
    voraussetzungen
    local t; t=$(mktemp)
    if ! neueste_holen "$t" || [[ ! -s "$t" ]] || ! bash -n "$t" 2>/dev/null; then
        rm -f "$t"; fehler "Die neueste Version ließ sich nicht laden. Hat der Pi Internet?"
    fi
    if cmp -s "$t" "$BEFEHL"; then ok "$(basename "$BEFEHL") ist schon auf dem neuesten Stand"
    else $SUDO install -D -m 0755 "$t" "$BEFEHL"; ok "$(basename "$BEFEHL") ist aktualisiert"; fi
    rm -f "$t"
}

dienste_einrichten() {
    if ! hat nmea2000; then dienst_entfernen "$CAN_UNIT"
    elif grep -qsE '^Name=can(0|\*)' "$ETC"/systemd/network/*.network; then ok "can0 wird schon von systemd-networkd gestartet"
    else can_dienst | dienst "$CAN_UNIT"; fi

    if hat i2c; then echo i2c-dev | schreiben "$MODULES" "$SUDO"
    else $SUDO rm -f "$MODULES"; fi

    if hat schalter; then
        schalter_programm | schreiben "$LIB/schalter.sh" "$SUDO"
        schalter_dienst | dienst "$SCHALTER_UNIT"
    else dienst_entfernen "$SCHALTER_UNIT"; fi

    if hat seatalk1; then
        seatalk_programm | schreiben "$LIB/seatalk.py" "$SUDO"
        seatalk_dienst | dienst "$SEATALK_UNIT"
    else dienst_entfernen "$SEATALK_UNIT"; fi

    # Ältere Systeme starten auf dem Pi 4 einen Bluetooth-Dienst an UART0.
    if hat ais && [[ $PI = 4 ]]; then $SUDO systemctl disable hciuart 2>/dev/null || true; fi
}

rechte_und_pakete() {
    local pakete=(jq curl)
    if hat i2c; then pakete+=(i2c-tools); fi
    if hat nmea2000; then pakete+=(can-utils); fi
    if hat seatalk1; then pakete+=(python3-libgpiod); fi
    $SUDO usermod -aG dialout,i2c "$(id -un)"
    $SUDO apt-get install -y "${pakete[@]}" \
        || warn "Pakete konnten nicht installiert werden. Vor 'pruefen' nachholen: sudo apt install ${pakete[*]}"
    if hat seatalk1 && ! python3 -c 'import gpiod; gpiod.request_lines' 2>/dev/null; then
        warn "Seatalk1 braucht python3-libgpiod ab Version 2. Mit der installierten Version läuft es nicht."
    fi
}

container_einrichten() {
    local neu
    neu=$(mktemp); container_datei >"$neu"
    schreiben "$QUADLET" "" <"$neu"; rm -f "$neu"
}

boot_schreiben() {
    if [[ -n "$1" ]]; then schreiben "$CONFIG_TXT" "$SUDO" <"$1"; fi
    if [[ -n "$2" ]]; then
        sed -E "s/(^| )console=${2}[^ ]*/\1/g; s/  +/ /g; s/^ //" "$CMDLINE_TXT" | schreiben "$CMDLINE_TXT" "$SUDO"
    fi
}

einrichten() {
    voraussetzungen
    local k neu boot="" konsole="" wlan=0
    anfang "MacArthur HAT" "Raspberry Pi $PI, Signal K $([[ $CONTAINER = 1 ]] && echo "im Container" || echo "ohne Universal Installer")"

    # Zuerst alle Fragen, danach die Arbeit.
    auswahl_fragen
    if hat schalter && ! command -v pinctrl >/dev/null; then
        fehler "pinctrl fehlt: sudo apt install raspi-utils. Es wurde nichts geändert."
    fi
    k=$(konflikte)
    if [[ -n "$k" ]]; then
        fehler "Diese Zeilen in $CONFIG_TXT passen nicht zur Auswahl. Bitte mit # auskommentieren und neu starten. Es wurde nichts geändert."$'\n'"$(sed 's/^/  /' <<<"$k")"
    fi

    if hotspot_da; then info "WLAN-Hotspot: $(hotspot_status). Ändern mit: $(start) hotspot"
    elif hotspot_moeglich && frage "Soll der Pi zusätzlich einen WLAN-Hotspot aufbauen?"$'\n'"Er läuft neben dem normalen WLAN des Pi."; then
        if hotspot_fragen; then wlan=1; fi
    fi

    neu=$(mktemp)
    { ohne_block "$CONFIG_TXT" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; echo; boot_block; } >"$neu"
    if cmp -s "$neu" "$CONFIG_TXT"; then ok "$CONFIG_TXT ist schon richtig"
    else aenderung_bestaetigen "$neu" || fehler "Abgebrochen, es wurde nichts geändert."; boot=$neu; fi

    if hat ais; then
        # Eine Anmeldekonsole auf UART0 würde das AIS stören. Auf dem Pi 4 heißt UART0 dort auch serial0.
        k='ttyAMA0'; [[ $PI != 4 ]] || k='(ttyAMA0|serial0)'
        if grep -qE "(^| )console=$k" "$CMDLINE_TXT"; then
            if frage "Anmeldekonsole auf der AIS-Schnittstelle abschalten?"$'\n'"Sie würde das AIS stören." ja; then konsole=$k
            else warn "Die Konsole bleibt an, das AIS wird so nicht funktionieren."; fi
        fi
    fi

    [[ -z "$SUDO" ]] || $SUDO -v
    if [[ -n "$boot$konsole" ]]; then lauf "Boot-Konfiguration schreiben" boot_schreiben "$boot" "$konsole"; fi
    rm -f "$neu"
    lauf "Dienste einrichten" dienste_einrichten
    lauf "Rechte vergeben und Programme installieren" rechte_und_pakete
    if [[ $CONTAINER = 1 ]]; then lauf "Geräte an Signal K durchreichen" container_einrichten
    else
        titel "Signal K"
        info "Kein Container des Universal Installers gefunden. Läuft Signal K direkt auf dem Pi, ist nichts weiter nötig."
        info "Läuft es in einem anderen Container, dort bitte selbst durchreichen: $(geraete | tr '\n' ' ')"
        if hat nmea2000 || hat seatalk1; then info "Für NMEA 2000 und Seatalk1 braucht dieser Container außerdem das Netzwerk des Pi (network=host)."; fi
    fi
    lauf "Befehl macarthur-hat anlegen" befehl_installieren
    if [[ $wlan = 1 ]]; then hotspot_anlegen || true; fi

    if frage "Jetzt neu starten?"$'\n'"Erst danach funktionieren die Anschlüsse." ja; then
        ende "Nach dem Neustart wieder anmelden und eingeben: $BLAU$(start)$N"
        $SUDO reboot; return 0
    fi
    ende "Später neu starten mit sudo reboot, danach prüfen mit: $BLAU$(start) pruefen$N"
}

# Sucht NMEA 0183 auf einem Port. Gibt die Baudrate aus, wenn Daten kommen.
nmea_suchen() {
    local port=$1 baud daten
    for baud in 4800 38400 9600; do
        stty -F "$port" "$baud" raw -echo 2>/dev/null || return 1
        daten=$(timeout 4 cat "$port" 2>/dev/null | tr -d '\0' | grep -aE '^[$!][A-Z]{2,}[A-Z0-9]*,' | head -3 || true)
        if [[ -n "$daten" ]]; then
            printf '%s\n' "$daten" | cut -c1-80 | sed 's/^/      /' >&2
            echo "$baud"; return 0
        fi
    done
    return 1
}

sk_port() {
    local p
    p=${SIGNALK_PORT:-}
    if [[ -z "$p" && $CONTAINER = 1 ]]; then p=$(sed -n 's/^Environment=PORT=\([0-9][0-9]*\).*/\1/p' "$QUADLET" | head -1); fi
    echo "${p:-3000}"
}

# Ohne Token klappt der Zugriff nur, wenn in Signal K keine Anmeldung eingerichtet ist.
sk_api() {
    local kopf=()
    if [[ -s "$TOKEN_FILE" ]]; then kopf=(-H "Authorization: Bearer $(cat "$TOKEN_FILE")"); fi
    curl -sS -m 10 "${kopf[@]}" "$@" "http://127.0.0.1:$(sk_port)/skServer/providers"
}

verbindungen_lesen() { sk_api -f | jq -ce 'arrays'; }

# verbindung <id> <Gerät> <JSON>: legt an, wenn weder ID noch Gerät belegt sind.
verbindung() {
    local id=$1 geraet=$2 json=$3 code
    if [[ -z "$VERBINDUNGEN" ]]; then
        info "Bitte in Signal K unter Data Connections anlegen: ID $id, $(jq -r '[.type, .options.type, (.options | .device // .interface // "Port \(.port)"), (.options.baudrate // empty | "\(.) Baud")] | join(", ")' <<<"$json")"
        return
    fi
    if belegt "$id" "$geraet"; then ok "Verbindung für $geraet gibt es schon"; return; fi
    OFFEN+=("$id"); OFFEN_TEXT+=("$id für $geraet"); OFFEN_JSON+=("$json")
    info "Verbindung für $geraet fehlt noch"
}

# Fragt am Ende einmal nach allen fehlenden Verbindungen und legt sie an.
verbindungen_anlegen() {
    local i code punkte=() alle=""
    (( ${#OFFEN[@]} > 0 )) || return 0
    for i in "${!OFFEN[@]}"; do punkte+=("$i" "${OFFEN_TEXT[i]}"); alle+=" $i"; done
    [[ $UI = 1 || -t 0 || -p /dev/stdin ]] || alle=""
    liste mehrere "Diese Verbindungen fehlen in Signal K. Welche soll ich anlegen?" "$alle" "${punkte[@]}" || return 0
    for i in $ANTWORT; do
        code=$(sk_api -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data "${OFFEN_JSON[i]}") || code=000
        if [[ "$code" == 200 ]]; then ok "Verbindung '${OFFEN[i]}' angelegt"; NEU=1
        else warn "Verbindung '${OFFEN[i]}' nicht angelegt (HTTP $code). Bitte in Signal K von Hand anlegen."; fi
    done
}

belegt() {
    [[ -n "$VERBINDUNGEN" ]] && jq -e --arg i "$1" --arg g "$2" \
        'any(.[]; .id==$i or ([.. | strings] | index($g)) != null)' <<<"$VERBINDUNGEN" >/dev/null
}

seriell_json() {
    printf '{"id":"%s","enabled":true,"type":"NMEA0183","logging":false,"options":{"type":"serial","device":"%s","baudrate":%s,"validateChecksum":true}}' "$1" "$2" "$3"
}

# Liest ein Register: reg <Adresse> <Register>
reg() { $SUDO i2cget -y 1 "$1" "$2" 2>/dev/null || true; }

i2c_erkennen() {
    local a gefunden=0
    while IFS= read -r a; do
        gefunden=1
        case "$a" in
            76|77) case "$(reg "0x$a" 0xd0)" in
                    0x60) ok "0x$a: BME280 (Temperatur, Feuchte, Luftdruck)" ;;
                    0x58) ok "0x$a: BMP280 (Temperatur, Luftdruck)" ;;
                    0x61) ok "0x$a: BME680/BME688 (Temperatur, Feuchte, Luftdruck, Gas)" ;;
                    *)    info "0x$a: vermutlich ein Luftdrucksensor, Typ nicht erkannt" ;;
                esac ;;
            68|69) if [[ "$(reg "0x$a" 0x00)" == 0xea ]]; then ok "0x$a: ICM-20948 (Kompass, Krängung, Trimm)"
                else case "$(reg "0x$a" 0x75)" in
                    0x71|0x73) ok "0x$a: MPU-9250/9255 (Kompass, Krängung, Trimm)" ;;
                    0x70) ok "0x$a: MPU-6500 (nur Krängung und Trimm, dieser Chip hat keinen Kompass)" ;;
                    *) info "0x$a: Lagesensor oder Uhr, Typ nicht erkannt" ;;
                esac; fi ;;
            28|29) if [[ "$(reg "0x$a" 0x00)" == 0xa0 ]]; then ok "0x$a: BNO055 (Kompass, Krängung, Trimm)"
                else info "0x$a: Typ nicht erkannt"; fi ;;
            4a|4b) info "0x$a: möglicherweise BNO08x (Kompass, Krängung, Trimm)" ;;
            44|45) info "0x$a: möglicherweise SHT3x/SHT4x (Temperatur, Feuchte)" ;;
            UU)    info "Eine Adresse ist schon von einem Kernel-Treiber belegt" ;;
            *)     info "0x$a: Typ nicht erkannt" ;;
        esac
    done < <($SUDO i2cdetect -y 1 2>/dev/null | awk 'NR>1{for(i=2;i<=NF;i++) if($i!="--") print $i}')
    [[ $gefunden = 1 ]] || warn "Kein I2C-Sensor gefunden. Verkabelung prüfen."
}

pruefen() {
    voraussetzungen
    [[ -n "$AUSWAHL" ]] || fehler "Noch nicht eingerichtet. Zuerst: $(start) einrichten"
    command -v jq >/dev/null || fehler "jq fehlt: sudo apt install jq"
    local g p baud daten=0 i id frames n
    NEU=0; OFFEN=(); OFFEN_TEXT=(); OFFEN_JSON=()
    VERBINDUNGEN=$(verbindungen_lesen 2>/dev/null) || VERBINDUNGEN=""
    anfang "MacArthur HAT prüfen" "Raspberry Pi $PI: $AUSWAHL"

    if [[ -n "$(geraete)" ]]; then
        titel "Geräte"
        for g in $(geraete); do
            if [[ ! -e "$g" ]]; then warn "$g fehlt auf dem Pi. Schon 'einrichten' und neu gestartet?"
            elif [[ $CONTAINER = 0 ]]; then
                if [[ -r "$g" && -w "$g" ]]; then ok "$g"
                else warn "$g ist da, aber $(id -un) hat keinen Zugriff. Schon neu gestartet?"; fi
            elif podman exec signalk-server sh -c "[ -r $g ] && [ -w $g ]" 2>/dev/null; then ok "$g"
            else warn "$g ist auf dem Pi da, aber im Container nicht nutzbar: systemctl --user daemon-reload && systemctl --user restart signalk-server"; fi
        done
    fi

    if hat ais; then
        titel "AIS (ttyAMA0)"
        if [[ -e /dev/ttyAMA0 ]]; then verbindung maiana /dev/ttyAMA0 "$(seriell_json maiana /dev/ttyAMA0 38400)"; fi
        info "Plugin für die MAIANA: https://github.com/Noetskal/signalk-maiana"
    fi

    if hat nmea0183; then
        titel "NMEA 0183"
        for i in 0 1; do
            p=${NMEA_PORTS[i]}; id=nmea0183-$((i + 1))
            [[ -e "$p" ]] || continue
            if belegt "-" "$p"; then ok "Verbindung für $p gibt es schon"; daten=1; continue; fi
            info "Höre auf $p (Anschluss $((i + 1))) ..."
            if baud=$(nmea_suchen "$p"); then
                ok "Daten auf $p mit $baud Baud"; daten=1
                verbindung "$id" "$p" "$(seriell_json "$id" "$p" "$baud")"
            fi
        done
        [[ $daten = 1 ]] || warn "Keine NMEA-0183-Daten. Hat das Gerät Strom? Sonst RX+ und RX- am HAT tauschen, das ist laut Doku unschädlich."
    fi

    if hat seatalk1; then
        titel "Seatalk1"
        if ! systemctl is-active --quiet macarthur-seatalk; then
            warn "Der Dienst läuft nicht. Details: systemctl status macarthur-seatalk"
        elif [[ -n "$($SUDO journalctl -b -u macarthur-seatalk -g 'Erste Seatalk1-Daten' -o cat 2>/dev/null)" ]]; then ok "Daten empfangen"
        else warn "Noch keine Daten seit dem Start. Haben die Seatalk1-Geräte Strom, und ist 12V SW an?"; fi
        verbindung seatalk1 "UDP-Port $SEATALK_PORT, NMEA 0183" '{"id":"seatalk1","enabled":true,"type":"NMEA0183","logging":false,"options":{"type":"udp","port":"'$SEATALK_PORT'","validateChecksum":true}}'
    fi

    if hat schalter; then
        titel "Ein/Aus-Schalter"
        if systemctl is-active --quiet macarthur-schalter; then ok "Der Dienst läuft"
        else warn "Der Dienst läuft nicht. Details: systemctl status macarthur-schalter"; fi
        case "$(pinctrl get 21 2>/dev/null)" in
            *"| hi"*) ok "12V SW ist an" ;;
            *)        info "12V SW ist aus oder nicht angeschlossen. Der Pi bleibt trotzdem an." ;;
        esac
        case "$(pinctrl get 26 2>/dev/null)" in
            *"| hi"*) ok "Das Strommodul bleibt an, bis der Pi heruntergefahren ist" ;;
            *)        warn "GPIO26 ist nicht an. Der Schalter würde dem Pi sofort den Strom nehmen. Bitte nicht benutzen und diese Ausgabe weitergeben." ;;
        esac
    fi

    if hat nmea2000; then
        titel "NMEA 2000 (can0)"
        if [[ "$(ip -br link show can0 2>/dev/null)" =~ [[:space:]]UP[[:space:]] ]]; then
            ok "can0 läuft"
            frames=$(timeout 4 candump can0 2>/dev/null | head -50 | wc -l || true)
            if (( frames > 0 )); then ok "$frames Nachrichten empfangen"
            else warn "Keine Nachrichten. Hat das NMEA-2000-Netz Strom, stimmen die Abschlusswiderstände?"; fi
            verbindung nmea2000 can0 '{"id":"nmea2000","enabled":true,"type":"NMEA2000","logging":false,"options":{"type":"canbus-canboatjs","interface":"can0"}}'
        else
            warn "can0 läuft nicht. Details: systemctl status macarthur-can0; sudo dmesg | grep -i mcp251"
        fi
    fi

    if hat 1wire; then
        titel "1-Wire"
        n=0
        for g in /sys/bus/w1/devices/*-*; do
            [[ -e "$g/w1_slave" ]] || continue
            n=$((n+1)); p=$(sed -n 's/.*t=\(-\{0,1\}[0-9]*\).*/\1/p' "$g/w1_slave" || true)
            ok "${g##*/}: $(awk -v t="${p:-0}" 'BEGIN{printf "%.1f", t/1000}') °C"
        done
        if (( n > 0 )); then
            [[ $CONTAINER = 0 ]] || podman exec signalk-server ls /sys/bus/w1/devices >/dev/null 2>&1 \
                || warn "Die 1-Wire-Sensoren sind im Container nicht sichtbar."
            info "Dafür im Signal K Appstore installieren: signalk-1wire-temperature"
        else warn "Kein 1-Wire-Sensor gefunden."; fi
    fi

    if hat i2c; then
        titel "I2C"
        if [[ -e /dev/i2c-1 ]] && command -v i2cdetect >/dev/null; then i2c_erkennen
        else warn "I2C ist nicht bereit (/dev/i2c-1 oder i2c-tools fehlt)."; fi
        info "Plugin für BME680 und MPU-9250/6500: https://github.com/Noetskal/signalk-i2c"
    fi

    verbindungen_anlegen
    if [[ $NEU = 1 ]]; then
        if [[ $CONTAINER = 1 ]] && frage "Signal K jetzt neu starten?"$'\n'"Erst danach sind die neuen Verbindungen aktiv." ja; then
            lauf "Signal K neu starten" systemctl --user restart signalk-server || true
        else info "Neue Verbindungen aktivieren: $(neustart_hinweis)"; fi
    fi
    titel "Weitere Befehle"
    info "$(start) einrichten: Auswahl ändern"
    info "$(start) hotspot: WLAN-Hotspot"
    ende "Fertig"
}

# --- WLAN-Hotspot neben dem normalen WLAN ---
# Der WLAN-Chip des Pi kann beides gleichzeitig, aber nur auf demselben Kanal.
# Der Hotspot läuft deshalb auf einem zweiten, virtuellen Adapter (ap0), und ein
# kleiner Dienst stellt ihn immer auf den Kanal des normalen WLANs ein.
# Zuverlässiger ist ein zweiter WLAN-Adapter: Dann gehört einer allein dem Hotspot.

nm()            { LC_ALL=C.UTF-8 $SUDO nmcli "$@"; }
hotspot_wert()  { LC_ALL=C.UTF-8 nmcli -e no -g "$1" connection show "$HOTSPOT" 2>/dev/null; }
hotspot_da()    { [[ -e "$HOTSPOT_UNIT" ]] && command -v nmcli >/dev/null && [[ -n "$(hotspot_wert connection.uuid)" ]]; }
hotspot_aktiv() { [[ "$(hotspot_wert GENERAL.STATE)" == activated ]]; }
hotspot_moeglich() {
    command -v nmcli >/dev/null && [[ "$(LC_ALL=C nmcli -t -f RUNNING general 2>/dev/null)" == running ]] && [[ -n "$(wlan_adapter)" ]]
}
wlan_adapter()  { LC_ALL=C nmcli -t -f DEVICE,TYPE device 2>/dev/null | sed -n 's/:wifi$//p' | grep -vx ap0 || true; }
# Steckplatz eines Adapters. Er bleibt gleich, auch wenn wlan0 und wlan1 beim Start tauschen.
adapter_platz() { readlink -f "${SYS:-/sys}/class/net/$1/device" 2>/dev/null || true; }
adapter_art()   { if [[ "$(adapter_platz "$1")" == */usb[0-9]* ]]; then echo USB; else echo eingebaut; fi; }
hotspot_status() {
    local ssid; ssid=$(hotspot_wert 802-11-wireless.ssid)
    if hotspot_aktiv; then echo "'$ssid' ist an"
    elif systemctl is-enabled --quiet macarthur-hotspot; then echo "'$ssid' ist eingeschaltet, läuft aber gerade nicht"
    else echo "'$ssid' ist aus"; fi
}

hotspot_programm() {
    cat <<'EOF'
#!/bin/sh
# Hotspot auf ap0 neben dem normalen WLAN.
# Aufruf: hotspot.sh <WLAN-Adapter> [<Netzwerkport, der mit ins Hotspot-Netz soll>]
# Ist PLATZ gesetzt, gehört der Adapter an diesem Steckplatz allein dem Hotspot.
export LC_ALL=C
wlan=$1 port=${2:-} name=macarthur-hotspot kanal="" gemeldet="" ruhe=0 router=0

melden() { [ "$1" = "$gemeldet" ] || echo "$1"; gemeldet=$1; }

adapter_anlegen() {
    # Eigene, gleichbleibende MAC-Adresse aus der des WLAN-Adapters.
    mac=$(cat "${SYS:-/sys}/class/net/$wlan/address") || return 1
    mac=$(printf '%02x%s' $((0x${mac%%:*} ^ 2)) "${mac#??}")
    iw dev "$wlan" interface add ap0 type __ap addr "$mac" || return 1
    # Stromsparen führt in diesem Betrieb zu Abbrüchen.
    iw dev "$wlan" set power_save off
    sleep 2
    # NetworkManager soll hier kein anderes gespeichertes WLAN starten.
    nmcli device set ap0 autoconnect no managed yes
    kanal=""
}

# Sucht an einem Anschluss nach einem fremden DHCP-Server, also nach einem Router.
# 0: gefunden, seine Adresse wird ausgegeben. 1: keiner da. Alles andere: Prüfung ging nicht.
fremder_router() {
    python3 -I - "$1" <<'PY'
import os, socket, struct, sys, time

try:
    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(0x0800))
    s.bind((sys.argv[1], 0))
    mac = bytes.fromhex("026d68617401")
    xid = os.urandom(4)
    # DHCPDISCOVER, Antwort bitte an alle
    dhcp = struct.pack("!4B4s2H16x16s192x", 1, 1, 6, 0, xid, 0, 0x8000, mac)
    dhcp += bytes.fromhex("63825363" "350101" "37020103" "ff")
    dhcp = dhcp.ljust(300, b"\0")
    udp = struct.pack("!4H", 68, 67, 8 + len(dhcp), 0) + dhcp
    kopf = struct.pack("!2B3H2BH4s4s", 0x45, 0, 20 + len(udp), 0, 0, 64, 17, 0, b"\0" * 4, b"\xff" * 4)
    summe = sum(struct.unpack("!10H", kopf))
    summe = (summe & 0xFFFF) + (summe >> 16)
    summe = (summe & 0xFFFF) + (summe >> 16)
    kopf = kopf[:10] + struct.pack("!H", summe ^ 0xFFFF) + kopf[12:]
    for _ in range(2):
        s.send(b"\xff" * 6 + mac + b"\x08\x00" + kopf + udp)
        ende = time.monotonic() + 4
        while (rest := ende - time.monotonic()) > 0:
            s.settimeout(rest)
            try:
                d = s.recv(2048)[14:]
            except TimeoutError:
                break
            if len(d) < 48 or d[9] != 17:
                continue
            u = d[(d[0] & 15) * 4:]
            if u[2:4] == b"\0\x44" and u[8:9] == b"\x02" and u[12:16] == xid:
                print(socket.inet_ntoa(d[12:16]))
                sys.exit(0)
except Exception as fehler:
    print(fehler, file=sys.stderr)
    sys.exit(2)
sys.exit(1)
PY
}

kabel_freigeben() {
    nmcli connection down macarthur-lan >/dev/null 2>&1
    [ "$(nmcli -g GENERAL.STATE connection show macarthur-kabel)" = activated ] \
        || nmcli -w 60 connection up macarthur-kabel >/dev/null 2>&1
    router=1
}

# Nimmt den Netzwerkport erst ins Hotspot-Netz, wenn das Kabel steckt und eine Minute
# lang kein Router zu finden war. Sonst würde der Pi in dessen Netz als zweiter
# DHCP-Server stören. Auch danach sucht er jede Minute und gibt den Port notfalls frei.
port_pruefen() {
    [ -n "$port" ] || return 0
    if [ "$(cat "${SYS:-/sys}/class/net/$port/carrier" 2>/dev/null)" != 1 ]; then ruhe=0 router=0; return 0; fi
    ruhe=$((ruhe + 1))
    if [ "$(nmcli -g GENERAL.STATE connection show macarthur-lan)" = activated ]; then
        [ $ruhe -ge 6 ] || return 0
        ruhe=0
        if gefunden=$(fremder_router br-hat); then
            echo "Router $gefunden am Netzwerkport gefunden, der Port verlässt den Hotspot"
            kabel_freigeben
        fi
        return 0
    fi
    if [ -n "$(ip route show default dev "$port")" ]; then
        [ $router = 1 ] || echo "Am Netzwerkport hängt ein Router, er bleibt außerhalb des Hotspots"
        ruhe=0 router=1; return 0
    fi
    [ $ruhe -ge 6 ] || return 0
    ruhe=0
    gefunden=$(fremder_router "$port")
    case $? in
        0)  [ $router = 1 ] || echo "Router $gefunden am Netzwerkport gefunden, er bleibt außerhalb des Hotspots"
            kabel_freigeben; return 0 ;;
        1)  router=0 ;;
        *)  echo "Der Netzwerkport ließ sich nicht prüfen, er bleibt außerhalb des Hotspots"; return 0 ;;
    esac
    if nmcli -w 20 connection up macarthur-lan >/dev/null; then echo "Der Netzwerkport gehört jetzt zum Hotspot"
    else echo "Der Netzwerkport ließ sich nicht zum Hotspot hinzufügen"; fi
}

# Findet den Adapter am Steckplatz, er kann nach jedem Start anders heißen.
eigener_adapter() {
    for g in "${SYS:-/sys}"/class/net/*; do
        if [ -e "$g/phy80211" ] && [ "$(readlink -f "$g/device")" = "$PLATZ" ]; then wlan=${g##*/}; return 0; fi
    done
    return 1
}

# Stromsparen macht den Pi zeitweise unerreichbar.
wach_halten() {
    ! iw dev "$1" get power_save 2>/dev/null | grep -q ': on' || iw dev "$1" set power_save off
}

# Überwacht das normale WLAN auf dem anderen Adapter. Hängt es, wird es neu verbunden:
# nach 30 Sekunden ohne Antwort des Routers oder zwei Minuten ohne Verbindung.
netz="" profil="" antwortet=0 stumm=0 getrennt=0
netz_pruefen() {
    netz=""
    for g in "${SYS:-/sys}"/class/net/*; do
        if [ -e "$g/phy80211" ] && [ "${g##*/}" != "$wlan" ]; then netz=${g##*/}; break; fi
    done
    [ -n "$netz" ] || return 0
    wach_halten "$netz"
    case "$(nmcli -g GENERAL.STATE device show "$netz")" in
        100*)
            getrennt=0
            neu=$(nmcli -g GENERAL.CON-UUID device show "$netz")
            [ "$neu" = "$profil" ] || { profil=$neu antwortet=0 stumm=0; }
            gw=$(ip route show default dev "$netz" | sed -n 's/^default via \([^ ]*\).*/\1/p;q')
            [ -n "$gw" ] || return 0
            if ping -c 1 -W 3 -I "$netz" "$gw" >/dev/null 2>&1; then antwortet=1 stumm=0; return 0; fi
            # Manche Router antworten nie, das ist kein Ausfall.
            [ $antwortet = 1 ] || return 0
            stumm=$((stumm + 1)); [ $stumm -ge 3 ] || return 0
            echo "Der Router antwortet über $netz nicht mehr, neu verbinden" ;;
        30*)
            getrennt=$((getrennt + 1))
            [ -n "$profil" ] && [ $getrennt -ge 12 ] || return 0
            echo "$netz ist nicht verbunden, neu verbinden" ;;
        *) return 0 ;;
    esac
    stumm=0 getrennt=0
    if nmcli -w 45 connection up "$profil" ifname "$netz" >/dev/null 2>&1; then echo "$netz ist wieder verbunden"
    else echo "$netz ließ sich nicht verbinden"; fi
}

if [ -n "${PLATZ:-}" ]; then
    iw dev ap0 del 2>/dev/null
    bereit=""
    while :; do
        port_pruefen
        if ! eigener_adapter; then melden "Der WLAN-Adapter für den Hotspot fehlt"; bereit=""
        elif [ "$bereit" != "$wlan" ] || [ "$(nmcli -g GENERAL.STATE connection show "$name")" != activated ]; then
            # Kein anderes gespeichertes WLAN auf diesem Adapter.
            nmcli device set "$wlan" autoconnect no managed yes
            if nmcli -w 30 connection up "$name" ifname "$wlan" >/dev/null; then bereit=$wlan; melden "Der Hotspot läuft auf $wlan"
            else bereit=""; melden "Der Hotspot startet nicht auf $wlan"; sleep 20; fi
        else wach_halten "$wlan"; fi
        netz_pruefen
        sleep "${PAUSE:-10}"
    done
fi

while :; do
    port_pruefen
    if [ ! -e "${SYS:-/sys}/class/net/ap0" ] && ! adapter_anlegen; then
        melden "Der zweite WLAN-Adapter ap0 lässt sich nicht anlegen"
        sleep 30; continue
    fi

    # Kanal des normalen WLANs. Ohne Verbindung bleibt der Hotspot, wo er ist.
    freq=$(iw dev "$wlan" link | sed -n 's/^[[:space:]]*freq: \([0-9]*\).*/\1/p')
    if [ -z "$freq" ]; then ziel=${kanal:-bg 6}
    elif [ "$freq" -lt 5000 ]; then ziel="bg $(((freq - 2407) / 5))"
    else ziel="a $(((freq - 5000) / 5))"; fi

    if [ "${ziel% *}" = a ] && [ "${ziel#* }" -ge 52 ] && [ "${ziel#* }" -le 144 ]; then
        # Auf diesen Kanälen müsste der Pi auf Radar achten, das kann er nicht.
        melden "Das WLAN läuft auf dem 5-GHz-Kanal ${ziel#* }. Dort darf der Pi keinen Hotspot aufbauen"
        [ -z "$kanal" ] || nmcli connection down "$name" >/dev/null 2>&1
        kanal=""; sleep 15; continue
    fi

    if [ "$ziel" != "$kanal" ] || [ "$(nmcli -g GENERAL.STATE connection show "$name")" != activated ]; then
        nmcli connection modify "$name" 802-11-wireless.band "${ziel% *}" 802-11-wireless.channel "${ziel#* }"
        if nmcli -w 30 connection up "$name" >/dev/null; then
            kanal=$ziel; melden "Der Hotspot läuft auf Kanal ${ziel#* }"
        else
            kanal=""; melden "Der Hotspot startet nicht auf Kanal ${ziel#* }"
            sleep 20
        fi
    fi
    sleep "${PAUSE:-10}"
done
EOF
}

# hotspot_dienst <WLAN-Adapter> [<Netzwerkport>]
hotspot_dienst() {
    cat <<EOF
[Unit]
Description=WLAN-Hotspot neben dem normalen WLAN
After=NetworkManager.service
Wants=NetworkManager.service

[Service]
${H_PLATZ:+Environment=PLATZ=$H_PLATZ
ExecStopPost=-/usr/bin/nmcli device set $1 autoconnect yes
}ExecStart=/bin/sh $LIB/hotspot.sh $*
ExecStopPost=-/usr/bin/nmcli connection down $HOTSPOT
ExecStopPost=-/usr/bin/nmcli connection down macarthur-lan
ExecStopPost=-/usr/bin/nmcli connection down macarthur-bruecke
ExecStopPost=-/usr/sbin/iw dev ap0 del
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
}

netzwerkport() { LC_ALL=C nmcli -t -f DEVICE,TYPE device 2>/dev/null | sed -n 's/:ethernet$//p' | head -1; }
port_dabei()   { grep -qs "hotspot.sh [^ ]* [^ ]" "$HOTSPOT_UNIT"; }

# Ergebnis in H_PORT, leer: gehört nicht zum Hotspot.
port_fragen() {
    local a=""
    H_PORT=$(netzwerkport)
    if [[ -z "$H_PORT" ]]; then info "Kein Netzwerkport gefunden, der Hotspot läuft nur über WLAN."; return 0; fi
    ! port_dabei || a=ja
    frage "Soll der Netzwerkport des Pi mit zum Hotspot gehören?"$'\n'"Dann sind Geräte am Kabel im selben Netz wie die im Hotspot. Hängt am Kabel ein Router, wähle Nein." $a || H_PORT=""
}

# Fragt Adapter, Name, Passwort, Netzwerkport und Land ab.
# Ergebnis in H_DEV, H_SSID, H_PW (leer: bisheriges behalten), H_PORT, H_LAND.
hotspot_fragen() {
    local text a adapter=() vorgabe
    # Der eingebaute Adapter zuerst, er ist die Vorgabe für den Hotspot.
    while IFS= read -r a; do
        if [[ -z "$a" ]]; then continue; fi
        if [[ $(adapter_art "$a") == USB ]]; then adapter+=("$a" "$a (USB)"); else adapter=("$a" "$a (eingebaut)" "${adapter[@]}"); fi
    done < <(wlan_adapter)
    H_DEV=${adapter[0]}
    if (( ${#adapter[@]} > 2 )); then
        liste eine "Welcher WLAN-Adapter soll den Hotspot aufbauen?"$'\n'"Der andere verbindet sich mit dem normalen WLAN. Bist du gerade über WLAN verbunden, kann die Verbindung abbrechen." "$H_DEV" "${adapter[@]}" || return 1
        H_DEV=$ANTWORT
    fi
    text="Name des Hotspots"
    H_SSID=$(hotspot_wert 802-11-wireless.ssid) || H_SSID=$(uname -n)
    while :; do
        eingabe "$text" "$H_SSID" || return 1
        H_SSID=$ANTWORT; a=$(printf %s "$H_SSID" | wc -c)
        (( a >= 1 && a <= 32 )) && break
        text="Bitte höchstens 32 Zeichen. Umlaute zählen doppelt."
    done
    text="Passwort des Hotspots"$'\n'"Mindestens 8 Zeichen, ohne Umlaute."; H_PW=""
    ! hotspot_da || text+=" Leer lassen, um das bisherige zu behalten."
    while :; do
        eingabe "$text" "$H_PW" geheim || return 1
        H_PW=$ANTWORT
        if [[ -z "$H_PW" ]] && hotspot_da; then break; fi
        LC_ALL=C bash -c '[[ $1 =~ ^[\ -~]{8,63}$ ]]' _ "$H_PW" && break
        text="Bitte 8 bis 63 Zeichen, ohne Umlaute und Zeichen wie ß oder €."
    done
    port_fragen
    # Ohne WLAN-Land sperrt Raspberry Pi OS das WLAN.
    H_LAND=""
    if command -v raspi-config >/dev/null && [[ -z "$($SUDO raspi-config nonint get_wifi_country 2>/dev/null)" ]]; then
        vorgabe=$(sed -n 's/^[a-z]*_\([A-Z][A-Z]\).*/\1/p' <<<"${LANG:-}")
        eingabe "In welchem Land wird das WLAN benutzt?"$'\n'"Zwei Buchstaben, zum Beispiel DE." "${vorgabe:-DE}" || return 1
        H_LAND=${ANTWORT^^}
    fi
}

profile_loeschen() {
    local c
    for c in "$HOTSPOT" macarthur-lan macarthur-bruecke macarthur-kabel; do
        ! nmcli -g connection.uuid connection show "$c" >/dev/null 2>&1 || nm connection delete "$c" >/dev/null
    done
}

# Der Pi soll in jedem Netz unter <name>.local erreichbar sein. In fremden Netzen antwortet er
# per mDNS (avahi). Manche Geräte finden solche Namen damit nicht, fragen im Hotspot aber auch
# den Namensserver des Hotspots. Den startet NetworkManager mit den Dateien in diesem Ordner.
hotspot_name() { uname -n | tr '[:upper:]' '[:lower:]' | sed 's/\..*//'; }
hotspot_dns() {
    local n; n=$(hotspot_name)
    printf 'address=/%s/%s\n' "$n.local" "$HOTSPOT_IP"
    # Fragen nach IPv6-Adressen selbst beantworten, sonst halten manche Geräte den Namen für unbekannt.
    printf 'local=/%s/\n' "$n.local"
}

hotspot_schreiben() {
    local netz i uuid ap=ap0 H_PLATZ=""
    if (( $(wlan_adapter | wc -l) > 1 )); then H_PLATZ=$(adapter_platz "$H_DEV"); fi
    [[ -z "$H_PLATZ" ]] || ap=""
    if [[ -n "$H_LAND" ]]; then
        $SUDO raspi-config nonint do_wifi_country "$H_LAND" || fehler "Das Land '$H_LAND' wurde nicht angenommen."
    fi
    [[ -x /usr/sbin/iw && ( -x /usr/sbin/dnsmasq || -n "${TESTLAUF:-}" ) ]] || $SUDO apt-get install -y iw dnsmasq-base \
        || fehler "iw oder dnsmasq-base fehlt und ließ sich nicht installieren."
    if [[ -z "$H_PW" ]]; then
        H_PW=$(nm -s -e no -g 802-11-wireless-security.psk connection show "$HOTSPOT") || fehler "Das bisherige Passwort ließ sich nicht lesen."
    fi
    # Nicht mittendrin aufhören, wenn dabei die SSH-Verbindung über den Hotspot abbricht.
    trap '' HUP
    profile_loeschen
    # Die Adresse liegt am Hotspot selbst oder, mit Netzwerkport, an einer Brücke für beide.
    # Den Start übernimmt der Dienst, deshalb kein autoconnect.
    netz=(ipv4.method shared ipv4.addresses "$HOTSPOT_IP/24" ipv6.method ignore)
    if [[ -n "$H_PORT" ]]; then
        nm connection add type bridge ifname br-hat con-name macarthur-bruecke connection.autoconnect no \
            bridge.stp no "${netz[@]}" >/dev/null || fehler "Die Netzwerkbrücke konnte nicht angelegt werden."
        netz=(connection.master br-hat connection.slave-type bridge)
        nm connection add type ethernet ifname "$H_PORT" con-name macarthur-lan connection.autoconnect no \
            "${netz[@]}" >/dev/null || fehler "Der Netzwerkport konnte nicht eingerichtet werden."
        # NetworkManager legt kein Standardprofil für den Port an, sobald es ein anderes gibt.
        # Ohne dieses hier bekäme der Pi an einem Router keine Verbindung mehr.
        nm connection add type ethernet ifname "$H_PORT" con-name macarthur-kabel connection.autoconnect yes \
            connection.autoconnect-priority -10 ipv4.method auto >/dev/null || fehler "Der Netzwerkport konnte nicht eingerichtet werden."
    fi
    # WPA2 mit abgeschaltetem PMF, damit sich auch ältere Geräte verbinden können.
    nm connection add type wifi ifname "${ap:-*}" con-name "$HOTSPOT" ssid "$H_SSID" connection.autoconnect no \
        802-11-wireless.mode ap 802-11-wireless.band bg 802-11-wireless.channel 6 \
        wifi-sec.key-mgmt wpa-psk wifi-sec.proto rsn wifi-sec.pairwise ccmp wifi-sec.group ccmp \
        wifi-sec.pmf disable wifi-sec.psk "$H_PW" "${netz[@]}" >/dev/null || fehler "Der Hotspot konnte nicht angelegt werden."
    if [[ -n "$H_PLATZ" ]]; then
        # Gespeicherte WLANs, die an einen Adapter gebunden sind, für den anderen freigeben.
        while IFS= read -r uuid; do
            [[ -z "$(LC_ALL=C nmcli -g connection.interface-name connection show "$uuid")" ]] \
                || nm connection modify "$uuid" connection.interface-name "" || true
        done < <(LC_ALL=C nmcli -g UUID,TYPE,NAME connection show | sed -n '/:macarthur-hotspot$/d;s/:802-11-wireless:.*//p')
    fi
    nm radio wifi on || true
    # Eine Sicherungskopie in diesem Ordner würde mitgelesen.
    $SUDO rm -f "$HOTSPOT_DNS"
    hotspot_dns | schreiben "$HOTSPOT_DNS" "$SUDO"
    hotspot_programm | schreiben "$LIB/hotspot.sh" "$SUDO"
    hotspot_dienst "$H_DEV" ${H_PORT:+"$H_PORT"} | dienst "$HOTSPOT_UNIT"
    $SUDO systemctl restart macarthur-hotspot
    # Bis zu 40 Sekunden auf den Start warten.
    for ((i = 0; i < 20; i++)); do
        if hotspot_aktiv; then return 0; fi
        sleep "${PAUSE:-2}"
    done
    warn "Der Hotspot ist eingerichtet, läuft aber noch nicht: $($SUDO journalctl -b -u macarthur-hotspot -n 1 -o cat 2>/dev/null)"
}

hotspot_adressen() {
    info "Signal K im Hotspot: http://$HOTSPOT_IP:$(sk_port)"
    info "Oder wie in anderen Netzen: http://$(hotspot_name).local:$(sk_port)"
    info "SSH im Hotspot: ssh $(id -un)@$HOTSPOT_IP"
}

hotspot_anlegen() { lauf "WLAN-Hotspot '$H_SSID' einrichten" hotspot_schreiben || return 1
    hotspot_adressen
    if (( $(wlan_adapter | wc -l) > 1 )); then info "Der Hotspot hat einen eigenen Adapter ($H_DEV), das normale WLAN läuft über den anderen."; fi
    [[ -z "$H_PORT" ]] || info "Geräte am Netzwerkport kommen etwa eine Minute nach dem Einstecken ins Hotspot-Netz."
}

hotspot_aendern() {
    local a
    # Bricht mit dem Hotspot auch diese Sitzung ab?
    if [[ " ${SSH_CONNECTION:-} " == *" $HOTSPOT_IP "* ]]; then
        frage "Trotzdem fortfahren?"$'\n'"Du bist über den Hotspot verbunden, deine Verbindung bricht dabei ab." || return 0
    fi
    case "$1" in
        an)       $SUDO systemctl enable --now macarthur-hotspot; ok "Der Hotspot wird eingeschaltet"; hotspot_adressen ;;
        aus)      $SUDO systemctl disable --now macarthur-hotspot; ok "Der Hotspot ist aus, auch nach einem Neustart" ;;
        aendern)  if hotspot_fragen; then hotspot_anlegen; fi ;;
        netzwerkport)
            # Alles andere bleibt, wie es ist.
            H_DEV=$(sed -n 's/^ExecStart=.*hotspot\.sh \([^ ]*\).*/\1/p' "$HOTSPOT_UNIT")
            for a in $(wlan_adapter); do ! grep -qxF "Environment=PLATZ=$(adapter_platz "$a")" "$HOTSPOT_UNIT" || H_DEV=$a; done
            H_SSID=$(hotspot_wert 802-11-wireless.ssid); H_PW=""; H_LAND=""
            if [[ -z "$(netzwerkport)" ]]; then warn "Kein Netzwerkport gefunden, es bleibt, wie es ist."; return 0; fi
            port_fragen
            if [[ "$([[ -n "$H_PORT" ]] && echo ja)" == "$(port_dabei && echo ja)" ]]; then ok "Es bleibt, wie es ist"
            else hotspot_anlegen; fi ;;
        loeschen) hotspot_loeschen; ok "Hotspot gelöscht" ;;
    esac
}

hotspot_loeschen() {
    dienst_entfernen "$HOTSPOT_UNIT"
    $SUDO rm -f "$LIB/hotspot.sh" "$HOTSPOT_DNS"
    profile_loeschen
}

hotspot() {
    voraussetzungen
    hotspot_moeglich || fehler "Der Hotspot braucht einen WLAN-Adapter und NetworkManager. Den gibt es ab Raspberry Pi OS Bookworm."
    anfang "WLAN-Hotspot" "läuft neben dem normalen WLAN des Pi"
    if (( $(wlan_adapter | wc -l) < 2 )); then info "Mit nur einem WLAN-Adapter kann das normale WLAN ausfallen. Zuverlässiger ist ein zweiter am USB-Anschluss."
    elif hotspot_da && ! grep -q 'PLATZ=' "$HOTSPOT_UNIT"; then info "Zweiter WLAN-Adapter gefunden. Den Hotspot darauf umstellen: $(start) hotspot aendern"; fi
    if ! hotspot_da; then
        [[ "${1:-}" != loeschen ]] || fehler "Es ist kein Hotspot eingerichtet."
        hotspot_fragen || fehler "Abgebrochen, es wurde nichts geändert."
        [[ -z "$SUDO" ]] || $SUDO -v
        hotspot_anlegen
    elif [[ -n "${1:-}" ]]; then hotspot_aendern "$1"
    else
        info "Der Hotspot $(hotspot_status)"
        if systemctl is-enabled --quiet macarthur-hotspot; then
            if frage "Hotspot ausschalten?"; then hotspot_aendern aus; fi
        elif frage "Hotspot einschalten?" ja; then hotspot_aendern an; fi
        info "Netzwerkport im Hotspot: $(port_dabei && echo ja || echo nein)"
        info "Netzwerkport ändern: $(start) hotspot netzwerkport"
        info "Name oder Passwort ändern: $(start) hotspot aendern"
        info "Löschen: $(start) hotspot loeschen"
    fi
    ende "Fertig"
}

entfernen() {
    voraussetzungen
    frage "Alle Änderungen des Skripts zurücknehmen?" || exit 0
    local t u; t=$(mktemp)
    ohne_block "$CONFIG_TXT" >"$t"; schreiben "$CONFIG_TXT" "$SUDO" <"$t"
    if [[ $CONTAINER = 1 ]]; then ohne_block "$QUADLET" >"$t"; schreiben "$QUADLET" "" <"$t"; fi
    rm -f "$t"
    for u in "$CAN_UNIT" "$SCHALTER_UNIT" "$SEATALK_UNIT"; do dienst_entfernen "$u"; done
    $SUDO rm -f "$MODULES" "$LIB/schalter.sh" "$LIB/seatalk.py" "$BEFEHL"
    ok "Zurückgenommen. Neu starten: sudo reboot"
    info "Unverändert bleiben: Gruppen, installierte Pakete, cmdline.txt (Sicherung daneben) und Signal-K-Verbindungen."
    # Zuletzt, weil damit die eigene Verbindung abbrechen kann.
    if hotspot_da && frage "Auch den WLAN-Hotspot löschen?"$'\n'"Verbindungen über den Hotspot brechen dabei ab."; then hotspot_loeschen; fi
}

oberflaeche

case "${1:-}" in
    einrichten) einrichten ;;
    pruefen)    pruefen ;;
    hotspot)    case "${2:-}" in ""|aendern|netzwerkport|loeschen) hotspot "${2:-}" ;; *) hilfe; exit 1 ;; esac ;;
    aktualisieren) aktualisieren ;;
    entfernen)  entfernen ;;
    "")         # Beim ersten Mal einrichten, danach prüfen.
                [[ -t 0 && -t 1 ]] || { hilfe; exit 1; }
                if grep -qsxF "$BEGIN" "$CONFIG_TXT"; then pruefen; else einrichten; fi ;;
    *)          hilfe; exit 1 ;;
esac
