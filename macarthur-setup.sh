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
BEFEHL="${BEFEHL:-/usr/local/bin/macarthur-hat}"
QUELLE=https://raw.githubusercontent.com/Noetskal/signalk-macarthurhat/main/macarthur-setup.sh

# Reihenfolge wie im Auswahlmenü. AUSWAHL enthält die gewählten Namen.
FUNKTIONEN=(ais nmea0183 nmea2000 1wire i2c seatalk1 schalter)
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

Menü öffnen:
  $(start)
Oder direkt:
  $(start) einrichten   Anschlüsse auswählen und einschalten
  $(start) pruefen      nach dem Neustart testen, Signal-K-Verbindungen anlegen
  $(start) hotspot      WLAN-Hotspot einrichten, ein- und ausschalten
  $(start) entfernen    alles wieder zurücknehmen

Als normaler Benutzer starten, nicht mit sudo. Das Skript fragt vor jeder
Änderung an der Boot-Konfiguration und legt Sicherungskopien an.
EOF
}

F_OK="" F_WARN="" F_FEHLER="" F_AUS=""
if [[ -t 1 ]]; then F_OK=$'\e[32m' F_WARN=$'\e[33m' F_FEHLER=$'\e[31m' F_AUS=$'\e[0m'; fi

ok()     { printf '%s[OK]%s  %s\n' "$F_OK" "$F_AUS" "$*"; }
info()   { printf '[i]   %s\n' "$*"; }
warn()   { printf '%s[!]%s   %s\n' "$F_WARN" "$F_AUS" "$*"; }
fehler() { printf '%s[X]%s   %s\n' "$F_FEHLER" "$F_AUS" "$*" >&2; exit 1; }
titel()  { printf '\n== %s ==\n' "$*"; }
hat()    { [[ " $AUSWAHL " == *" $1 "* ]]; }

# Fenster gibt es nur in einem ausreichend großen Terminal, sonst einfache Fragen als Text.
FENSTER=0 BREITE=76 ZEILEN=24
oberflaeche() {
    local groesse
    [[ -t 0 && -t 1 && "${TERM:-dumb}" != dumb ]] && command -v whiptail >/dev/null || return 0
    groesse=$(stty size 2>/dev/null) || return 0
    ZEILEN=${groesse% *}; BREITE=$((${groesse#* } - 4))
    (( ZEILEN >= 20 && BREITE >= 56 )) || return 0
    (( BREITE <= 76 )) || BREITE=76
    [[ "$(locale charmap 2>/dev/null)" == UTF-8 ]] || export LC_ALL=C.UTF-8
    FENSTER=1
}

# Zeigt ein Fenster auf einem eigenen Bildschirm, damit die Ausgabe davor stehen bleibt.
# Das Ergebnis geht nach stdout.
fenster() {
    local rc=0
    tput smcup >&2 2>/dev/null || true
    whiptail --backtitle "MacArthur HAT" "$@" 3>&1 1>&2 2>&3 || rc=$?
    tput rmcup >&2 2>/dev/null || true
    return $rc
}

# Höhe eines Fensters für diesen Text plus <Zusatz> Zeilen.
hoehe() {
    local n
    n=$(( $(fold -s -w $((BREITE - 4)) <<<"$1" | wc -l) + $2 ))
    echo $(( n < ZEILEN - 2 ? n : ZEILEN - 2 ))
}

# frage <Text> [ja]: mit "ja" ist im Fenster Ja vorausgewählt.
frage() {
    local a opt=()
    if [[ $FENSTER = 1 ]]; then
        [[ "${2:-}" == ja ]] || opt+=(--defaultno)
        # Nur bei Bedarf rollen: dann muss man erst mit Tab zu den Knöpfen wechseln.
        (( $(fold -s -w $((BREITE - 4)) <<<"$1" | wc -l) + 7 <= ZEILEN - 2 )) || opt+=(--scrolltext)
        fenster "${opt[@]}" --yes-button Ja --no-button Nein --yesno "$1" "$(hoehe "$1" 7)" "$BREITE"
        return
    fi
    read -r -p "$1 [j/N] " a || a=""
    [[ "$a" =~ ^[jJyY] ]]
}

# eingabe <Text> <Vorgabe>: gibt die Eingabe aus. Rückgabe 1 bei Abbruch.
eingabe() {
    local a
    if [[ $FENSTER = 1 ]]; then
        fenster --ok-button Weiter --cancel-button Abbrechen --inputbox "$1" "$(hoehe "$1" 8)" "$BREITE" "$2"
        return
    fi
    read -r -p "$1${2:+ [$2]}: " a || return 1
    echo "${a:-$2}"
}

# auswahl <Text> <Vorgabe> <Wert> <Beschriftung> ...: gibt den gewählten Wert aus.
auswahl() {
    local text=$1 vorgabe=$2 a i werte=(); shift 2
    if [[ $FENSTER = 1 ]]; then
        fenster --notags --ok-button Weiter --cancel-button "${ZURUECK:-Zurück}" --default-item "$vorgabe" \
            --menu "$text" "$(hoehe "$text" $(($# / 2 + 8)))" "$BREITE" $(($# / 2)) "$@"
        return
    fi
    printf '%s\n' "$text" >&2
    while (( $# )); do werte+=("$1"); printf '  %s  %s\n' "${#werte[@]}" "$2" >&2; shift 2; done
    read -r -p "Nummer, Enter für ${ZURUECK:-Zurück}: " a || return 1
    [[ "$a" =~ ^[0-9]$ ]] || return 1
    i=$((a - 1)); (( i >= 0 && i < ${#werte[@]} )) || return 1
    echo "${werte[i]}"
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

# Setzt AUSWAHL aus einer Liste, immer in derselben Reihenfolge und ohne Doppelte.
auswahl_setzen() {
    local n
    AUSWAHL=""
    for n in "${FUNKTIONEN[@]}"; do
        [[ " $1 " != *" $n "* ]] || AUSWAHL+="${AUSWAHL:+ }$n"
    done
}

auswahl_fenster() {
    local vorher=$1 text neu i punkte=()
    local namen=("AIS (MAIANA)" "NMEA 0183, zwei Anschlüsse (Wind, GPS, Funk)" "NMEA 2000"
        "1-Wire (Temperatur)" "I2C-Sensoren (Luftdruck, Kompass)" "Seatalk1, nur Empfang"
        "Ein/Aus-Schalter an 12V SW")
    text="Welche Anschlüsse des HAT möchtest du benutzen?"$'\n\n'"Pfeiltasten: bewegen. Leertaste: an oder aus. Enter: weiter."
    [[ $PI != 4 ]] || text+=$'\n'"Auf dem Pi 4 schaltet AIS das eingebaute Bluetooth ab."
    while :; do
        punkte=()
        for i in "${!FUNKTIONEN[@]}"; do
            if [[ " $vorher " == *" ${FUNKTIONEN[i]} "* ]]; then punkte+=("${FUNKTIONEN[i]}" "${namen[i]}" on)
            else punkte+=("${FUNKTIONEN[i]}" "${namen[i]}" off); fi
        done
        neu=$(fenster --title "Anschlüsse" --notags --separate-output --ok-button Weiter --cancel-button Abbrechen \
            --checklist "$text" "$(hoehe "$text" 15)" "$BREITE" 7 "${punkte[@]}") \
            || fehler "Abgebrochen, es wurde nichts geändert."
        auswahl_setzen "${neu//$'\n'/ }"
        if hat schalter && [[ " $vorher " != *" schalter "* ]] \
            && ! frage "Versorgt das 12-V-Strommodul des HAT den Pi mit Strom?"$'\n\n'"Nur dann ist der Schalter sinnvoll. Bei Nein lasse ich ihn weg."; then
            auswahl_setzen "${AUSWAHL/schalter/}"
        fi
        vorher=$AUSWAHL
        [[ -z "$AUSWAHL" ]] || break
        text="Bitte mindestens einen Anschluss mit der Leertaste ankreuzen."
    done
    ok "Auswahl: $AUSWAHL"
}

auswahl_fragen() {
    local vorher="${AUSWAHL:-$STANDARD}" nummern="" antwort i n neu
    if [[ $FENSTER = 1 ]]; then auswahl_fenster "$vorher"; return; fi
    for i in "${!FUNKTIONEN[@]}"; do
        [[ " $vorher " != *" ${FUNKTIONEN[i]} "* ]] || nummern+="${nummern:+ }$((i + 1))"
    done
    cat <<'EOF'
  1  AIS (MAIANA)
  2  NMEA 0183, zwei Anschlüsse (zum Beispiel Wind, GPS, Funkgerät)
  3  NMEA 2000
  4  1-Wire (Temperatur)
  5  I2C-Sensoren (zum Beispiel Luftdruck, Kompass)
  6  Seatalk1, nur Empfang
  7  Ein/Aus-Schalter: 12V SW fährt den Pi herunter. Nur wählen, wenn
     das 12-V-Strommodul des HAT den Pi versorgt.
EOF
    [[ $PI != 4 ]] || info "Auf dem Pi 4 schaltet Nummer 1 das eingebaute Bluetooth ab, weil es dieselbe Schnittstelle braucht."
    while :; do
        read -r -p "Nummern mit Leerzeichen, Enter für [$nummern]: " antwort || antwort=""
        neu=" "
        for n in ${antwort//,/ }; do
            [[ "$n" =~ ^[1-7]$ ]] || { warn "Bitte nur Nummern von 1 bis 7 eingeben."; continue 2; }
            neu+="${FUNKTIONEN[n-1]} "
        done
        [[ "$neu" != " " ]] || neu=" $vorher "
        break
    done
    auswahl_setzen "$neu"
    ok "Auswahl: $AUSWAHL"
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
    local text neu alt
    if [[ $FENSTER = 0 ]]; then
        diff -u --label vorher --label nachher "$CONFIG_TXT" "$1" || true
        frage "Diese Änderung schreiben?"; return
    fi
    neu=$(diff "$CONFIG_TXT" "$1" | grep -E '^> *[^[# ]' | sed 's/^> /  /' || true)
    alt=$(diff "$CONFIG_TXT" "$1" | grep -E '^< *[^[# ]' | sed 's/^< /  /' || true)
    text="Änderung an $CONFIG_TXT. Vorher wird eine Sicherungskopie angelegt."$'\n'
    [[ -z "$neu" ]] || text+=$'\n'"Kommt dazu:"$'\n'"$neu"$'\n'
    [[ -z "$alt" ]] || text+=$'\n'"Fällt weg:"$'\n'"$alt"$'\n'
    frage "$text"$'\n'"Schreiben?" ja
}

# Legt das Skript als Befehl macarthur-hat ab, damit es an Bord ohne Internet startet.
befehl_installieren() {
    local t
    [[ ! "$0" -ef "$BEFEHL" ]] || return 0
    t=$(mktemp)
    if [[ -f "$0" ]]; then cp "$0" "$t"; else curl -fsSL -m 20 "$QUELLE" -o "$t" || true; fi
    if [[ -s "$t" ]] && bash -n "$t" 2>/dev/null; then
        $SUDO install -D -m 0755 "$t" "$BEFEHL"
        ok "Ab jetzt startest du dieses Menü mit dem Befehl: $(basename "$BEFEHL")"
    else warn "Der Befehl $(basename "$BEFEHL") konnte nicht angelegt werden."; fi
    rm -f "$t"
}

einrichten() {
    voraussetzungen
    local k neu pakete=(jq curl)

    [[ $FENSTER = 1 ]] || titel "Welche Anschlüsse des HAT möchtest du benutzen?"
    auswahl_fragen
    if hat i2c; then pakete+=(i2c-tools); fi
    if hat nmea2000; then pakete+=(can-utils); fi
    if hat seatalk1; then pakete+=(python3-libgpiod); fi
    if hat schalter && ! command -v pinctrl >/dev/null; then
        fehler "pinctrl fehlt: sudo apt install raspi-utils. Es wurde nichts geändert."
    fi

    k=$(konflikte)
    if [[ -n "$k" ]]; then
        printf '%s\n' "$k"
        fehler "Diese Zeilen in $CONFIG_TXT passen nicht zur Auswahl. Bitte mit # auskommentieren und neu starten. Es wurde nichts geändert."
    fi

    titel "Boot-Konfiguration (Raspberry Pi $PI)"
    neu=$(mktemp)
    { ohne_block "$CONFIG_TXT" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; echo; boot_block; } >"$neu"
    if cmp -s "$neu" "$CONFIG_TXT"; then
        ok "$CONFIG_TXT ist schon richtig"
    else
        aenderung_bestaetigen "$neu" || fehler "Abgebrochen, es wurde nichts geändert."
        schreiben "$CONFIG_TXT" "$SUDO" <"$neu"
    fi
    rm -f "$neu"

    if hat ais; then
        # Eine Anmeldekonsole auf UART0 würde das AIS stören. Auf dem Pi 4 heißt UART0 dort auch serial0.
        k='ttyAMA0'; [[ $PI != 4 ]] || k='(ttyAMA0|serial0)'
        if grep -qE "(^| )console=$k" "$CMDLINE_TXT"; then
            if frage "Auf der AIS-Schnittstelle läuft eine Anmeldekonsole. Sie stört das AIS. Abschalten?" ja; then
                sed -E "s/(^| )console=${k}[^ ]*/\1/g; s/  +/ /g; s/^ //" "$CMDLINE_TXT" | schreiben "$CMDLINE_TXT" "$SUDO"
            else
                warn "Die Konsole bleibt an, das AIS wird so nicht funktionieren."
            fi
        fi
        # Ältere Systeme starten auf dem Pi 4 einen Bluetooth-Dienst an UART0.
        if [[ $PI = 4 ]]; then $SUDO systemctl disable hciuart 2>/dev/null || true; fi
    fi

    titel "Dienste"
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

    titel "Rechte und Testprogramme"
    $SUDO usermod -aG dialout,i2c "$(id -un)"
    $SUDO apt-get install -y "${pakete[@]}" \
        || warn "Pakete konnten nicht installiert werden. Vor 'pruefen' nachholen: sudo apt install ${pakete[*]}"
    if hat seatalk1 && ! python3 -c 'import gpiod; gpiod.request_lines' 2>/dev/null; then
        warn "Seatalk1 braucht python3-libgpiod ab Version 2. Mit der installierten Version läuft es nicht."
    fi

    titel "Signal K"
    if [[ $CONTAINER = 1 ]]; then
        neu=$(mktemp); container_datei >"$neu"
        schreiben "$QUADLET" "" <"$neu"; rm -f "$neu"
    else
        info "Kein Container des Universal Installers gefunden. Läuft Signal K direkt auf dem Pi, ist nichts weiter nötig."
        info "Läuft es in einem anderen Container, dort bitte selbst durchreichen: $(geraete | tr '\n' ' ')"
        if hat nmea2000 || hat seatalk1; then info "Für NMEA 2000 und Seatalk1 braucht dieser Container außerdem das Netzwerk des Pi (network=host)."; fi
    fi

    befehl_installieren
    titel "Fertig"
    echo "Nach dem Neustart wieder anmelden und testen mit:"
    echo "  $(start) pruefen"
    if frage "Eingerichtet. Damit die Anschlüsse funktionieren, muss der Pi neu starten."$'\n\n'"Melde dich danach wieder an und starte: $(start) pruefen"$'\n\n'"Jetzt neu starten?" ja; then
        $SUDO reboot; exit 0
    fi
    echo "Später neu starten mit:  sudo reboot"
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
    local i code neu="" punkte=() text="Diese Verbindungen fehlen in Signal K. Welche soll ich anlegen?"
    (( ${#OFFEN[@]} > 0 )) || return 0
    titel "Verbindungen in Signal K"
    if [[ $FENSTER = 1 ]]; then
        for i in "${!OFFEN[@]}"; do punkte+=("$i" "${OFFEN_TEXT[i]}" on); done
        neu=$(fenster --title "Signal K" --notags --separate-output --ok-button Anlegen --cancel-button Überspringen \
            --checklist "$text" "$(hoehe "$text" $((${#OFFEN[@]} + 7)))" "$BREITE" "${#OFFEN[@]}" "${punkte[@]}") || neu=""
        neu=${neu//$'\n'/ }
    else
        for i in "${!OFFEN[@]}"; do
            if frage "Signal-K-Verbindung ${OFFEN_TEXT[i]} anlegen?"; then neu+=" $i"; fi
        done
    fi
    for i in $neu; do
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
    info "Raspberry Pi $PI, Auswahl: $AUSWAHL"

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
        if [[ $CONTAINER = 1 ]] && frage "Die neuen Verbindungen werden nach einem Neustart von Signal K aktiv. Jetzt neu starten?" ja; then
            if systemctl --user restart signalk-server; then ok "Signal K neu gestartet"; else warn "Neustart fehlgeschlagen: $(neustart_hinweis)"; fi
        else echo "Neue Verbindungen aktivieren:  $(neustart_hinweis)"; fi
    fi
    titel "Fertig"
}

# --- WLAN-Hotspot über NetworkManager, wie in der Oberfläche von Raspberry Pi OS ---

nm()             { LC_ALL=C.UTF-8 $SUDO nmcli "$@"; }
hotspot_wert()   { LC_ALL=C.UTF-8 nmcli -e no -g "$1" connection show "$HOTSPOT" 2>/dev/null; }
hotspot_da()     { command -v nmcli >/dev/null && [[ -n "$(hotspot_wert connection.uuid)" ]]; }
hotspot_aktiv()  { [[ "$(hotspot_wert GENERAL.STATE)" == activated ]]; }
hotspot_status() {
    if ! hotspot_da; then echo "nicht eingerichtet"
    elif hotspot_aktiv; then echo "an ($(hotspot_wert 802-11-wireless.ssid))"
    elif [[ "$(hotspot_wert connection.autoconnect)" == yes ]]; then echo "startet beim nächsten Neustart"
    else echo "aus"; fi
}

# Läuft diese SSH-Sitzung über den WLAN-Adapter?
ssh_ueber() {
    local ip
    ip=$(awk '{print $3}' <<<"${SSH_CONNECTION:-}")
    [[ -n "$ip" && "$(ip -o addr show dev "$1" 2>/dev/null)" == *" $ip/"* ]]
}

hotspot_adapter() {
    local d liste=()
    while IFS= read -r d; do
        [[ "$(LC_ALL=C nmcli -g WIFI-PROPERTIES.AP device show "$d" 2>/dev/null)" == yes ]] && liste+=("$d" "$d")
    done < <(LC_ALL=C nmcli -t -f DEVICE,TYPE device | sed -n 's/:wifi$//p')
    case ${#liste[@]} in
        0) fehler "Kein WLAN-Adapter gefunden, der einen Hotspot aufbauen kann." ;;
        2) echo "${liste[0]}" ;;
        *) auswahl "Welcher WLAN-Adapter soll den Hotspot aufbauen? wlan0 ist meist der eingebaute." "${liste[0]}" "${liste[@]}" ;;
    esac
}

# Ohne WLAN-Land sperrt Raspberry Pi OS das WLAN.
hotspot_land() {
    local land vorgabe
    command -v raspi-config >/dev/null || return 0
    [[ -z "$($SUDO raspi-config nonint get_wifi_country 2>/dev/null)" ]] || return 0
    vorgabe=$(sed -n 's/^[a-z]*_\([A-Z][A-Z]\).*/\1/p' <<<"${LANG:-}")
    land=$(eingabe "In welchem Land wird das WLAN benutzt? Zwei Buchstaben, zum Beispiel DE" "${vorgabe:-DE}") || return 1
    $SUDO raspi-config nonint do_wifi_country "${land^^}" || fehler "Das Land '$land' wurde nicht angenommen."
}

hotspot_einrichten() {
    local dev ssid pw text neu=1 werte
    dev=$(hotspot_adapter) || return 0
    text="Name des Hotspots"
    ssid=$(hotspot_wert 802-11-wireless.ssid) || ssid=$(uname -n)
    while :; do
        ssid=$(eingabe "$text" "$ssid") || return 0
        (( $(printf %s "$ssid" | wc -c) >= 1 && $(printf %s "$ssid" | wc -c) <= 32 )) && break
        text="Der Name darf höchstens 32 Zeichen haben. Umlaute zählen doppelt."
    done
    text="Passwort des Hotspots, mindestens 8 Zeichen, ohne Umlaute"; pw=""
    while :; do
        pw=$(eingabe "$text" "$pw") || return 0
        LC_ALL=C bash -c '[[ $1 =~ ^[\ -~]{8,63}$ ]]' _ "$pw" && break
        text="Bitte 8 bis 63 Zeichen, ohne Umlaute und Sonderzeichen wie ß oder €."
    done
    hotspot_land || return 0
    [[ -x /usr/sbin/dnsmasq ]] || command -v dnsmasq >/dev/null || $SUDO apt-get install -y dnsmasq-base \
        || fehler "dnsmasq-base fehlt und ließ sich nicht installieren. Es wurde kein Hotspot angelegt."

    # WPA2 mit abgeschaltetem PMF, damit sich auch ältere Geräte verbinden können.
    werte=(connection.interface-name "$dev" 802-11-wireless.ssid "$ssid"
        connection.autoconnect yes connection.autoconnect-priority 100
        802-11-wireless.mode ap 802-11-wireless.band bg
        wifi-sec.key-mgmt wpa-psk wifi-sec.proto rsn wifi-sec.pairwise ccmp wifi-sec.group ccmp
        wifi-sec.pmf disable wifi-sec.psk "$pw"
        ipv4.method shared ipv4.addresses "$HOTSPOT_IP/24" ipv6.method ignore)
    if hotspot_da; then
        # Ein laufender Hotspot bleibt mit den alten Werten an, bis er neu gestartet wird.
        neu=0; nm connection modify "$HOTSPOT" "${werte[@]}" || fehler "Der Hotspot konnte nicht geändert werden."
    else
        nm connection add type wifi ifname "$dev" con-name "$HOTSPOT" ssid "$ssid" "${werte[@]}" >/dev/null \
            || fehler "Der Hotspot konnte nicht angelegt werden."
    fi
    ok "Hotspot '$ssid' $([[ $neu = 1 ]] && echo angelegt || echo geändert). Er startet ab jetzt bei jedem Neustart."
    befehl_installieren
    hotspot_an "$dev"
}

hotspot_an() {
    local dev=$1 ssid netz text warten=30
    ssid=$(hotspot_wert 802-11-wireless.ssid)
    netz=$(LC_ALL=C nmcli -e no -g GENERAL.CONNECTION device show "$dev" 2>/dev/null) || netz=""
    text="Hotspot '$ssid' jetzt einschalten?"
    ! hotspot_aktiv || text="Hotspot jetzt mit den neuen Einstellungen als '$ssid' neu starten? Verbundene Geräte müssen sich neu anmelden."
    [[ -z "$netz" || "$netz" == "$HOTSPOT" ]] || text+=$'\n\n'"Der Pi trennt sich dabei vom WLAN '$netz'. Internet hat er dann nur noch über Kabel oder einen zweiten WLAN-Adapter."
    if ssh_ueber "$dev"; then
        warten=0
        text+=$'\n\n'"Deine SSH-Verbindung bricht dabei ab. Verbinde dich danach mit dem Hotspot und starte: ssh $(id -un)@$HOTSPOT_IP"
    fi
    if ! frage "$text" ja; then info "Das gilt ab dem nächsten Neustart des Pi."; return 0; fi
    nm radio wifi on || true
    # Diese Hinweise vor dem Einschalten, falls die Verbindung gleich abbricht.
    info "Signal K im Hotspot: http://$HOTSPOT_IP:$(sk_port)"
    info "SSH im Hotspot:      ssh $(id -un)@$HOTSPOT_IP"
    if nm -w "$warten" connection up "$HOTSPOT" >/dev/null; then
        if [[ $warten = 0 ]]; then info "Der Hotspot wird eingeschaltet."; else ok "Der Hotspot ist an"; fi
    else warn "Der Hotspot startet nicht. Details: sudo journalctl -b -u NetworkManager | tail -30"; fi
}

hotspot_aus() {
    local dev=$1
    if ssh_ueber "$dev" && ! frage "Deine SSH-Verbindung läuft über den Hotspot und bricht beim Ausschalten ab. Trotzdem ausschalten?"; then return 0; fi
    nm connection modify "$HOTSPOT" connection.autoconnect no
    if hotspot_aktiv; then nm -w 0 connection down "$HOTSPOT" >/dev/null || true; fi
    ok "Der Hotspot ist aus und bleibt es auch nach einem Neustart. Der Pi verbindet sich wieder mit bekannten WLANs."
}

hotspot() {
    voraussetzungen
    local dev wahl schalten=(an "Einschalten")
    command -v nmcli >/dev/null && [[ "$(LC_ALL=C nmcli -t -f RUNNING general 2>/dev/null)" == running ]] \
        || fehler "Der Hotspot braucht NetworkManager. Den gibt es ab Raspberry Pi OS Bookworm."
    if ! hotspot_da; then hotspot_einrichten; return; fi
    dev=$(hotspot_wert connection.interface-name)
    ! hotspot_aktiv || schalten=(aus "Ausschalten")
    wahl=$(auswahl "WLAN-Hotspot: $(hotspot_status)" "${schalten[0]}" "${schalten[@]}" \
        aendern "Name und Passwort ändern" loeschen "Löschen") || return 0
    case "$wahl" in
        an)       nm connection modify "$HOTSPOT" connection.autoconnect yes; hotspot_an "$dev" ;;
        aus)      hotspot_aus "$dev" ;;
        aendern)  hotspot_einrichten ;;
        loeschen) hotspot_loeschen ;;
    esac
}

hotspot_loeschen() {
    frage "WLAN-Hotspot löschen? Verbindungen über den Hotspot brechen dabei ab." || return 0
    nm connection delete "$HOTSPOT" >/dev/null && ok "Hotspot gelöscht"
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
    if hotspot_da; then hotspot_loeschen; fi
}

menue() {
    local wahl vorwahl text
    while :; do
        voraussetzungen
        text="Raspberry Pi $PI, Signal K $([[ $CONTAINER = 1 ]] && echo "im Container" || echo "ohne Universal Installer")"
        text+=$'\n'"Anschlüsse: ${AUSWAHL:-noch nicht eingerichtet}"$'\n'"Hotspot: $(hotspot_status)"
        vorwahl=pruefen; [[ -n "$AUSWAHL" ]] || vorwahl=einrichten
        wahl=$(ZURUECK=Beenden auswahl "$text" "$vorwahl" \
            einrichten "Anschlüsse auswählen und einrichten" \
            pruefen    "Prüfen und mit Signal K verbinden" \
            hotspot    "WLAN-Hotspot" \
            neustart   "Pi neu starten" \
            entfernen  "Einrichtung zurücknehmen") || return 0
        if [[ "$wahl" == neustart ]]; then
            if frage "Pi jetzt neu starten?" ja; then $SUDO reboot; return 0; fi
            continue
        fi
        # In einer Subshell, damit ein Abbruch nur ins Menü zurückführt.
        set +e; (set -e; "$wahl"); set -e
        echo; read -r -p "Enter: zurück zum Menü " _ || return 0
        [[ "$wahl" != entfernen ]] || return 0
    done
}

oberflaeche

case "${1:-}" in
    einrichten) einrichten ;;
    pruefen)    pruefen ;;
    hotspot)    hotspot ;;
    entfernen)  entfernen ;;
    "")         if [[ -t 0 && -t 1 ]]; then menue; else hilfe; exit 1; fi ;;
    *)          hilfe; exit 1 ;;
esac
