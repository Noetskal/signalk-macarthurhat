#!/usr/bin/env bash
# MacArthur HAT v1.2 ohne OpenPlotter: Raspberry Pi 5 + Signal K Universal Installer
#
# Anleitung: https://github.com/Noetskal/signalk-macarthurhat
set -euo pipefail

# Die Pfade lassen sich zum Testen überschreiben.
CONFIG_TXT="${CONFIG_TXT:-/boot/firmware/config.txt}"
CMDLINE_TXT="${CMDLINE_TXT:-/boot/firmware/cmdline.txt}"
QUADLET="${QUADLET:-$HOME/.config/containers/systemd/signalk-server.container}"
MODEL_FILE="${MODEL_FILE:-/proc/device-tree/model}"
ETC="${ETC:-/etc}"
TOKEN_FILE="${TOKEN_FILE:-$HOME/.signalk-doctor/signalk-token}"
SUDO="${SUDO-sudo}"

BEGIN="# === BEGIN MACARTHUR HAT ==="
END="# === END MACARTHUR HAT ==="
SCHALTER=0
CAN_UNIT="$ETC/systemd/system/macarthur-can0.service"
MODULES="$ETC/modules-load.d/macarthur-i2c.conf"
LIB="${LIB:-/usr/local/lib/macarthur-hat}"
SCHALTER_UNIT="$ETC/systemd/system/macarthur-schalter.service"
SEATALK_UNIT="$ETC/systemd/system/macarthur-seatalk.service"
SEATALK_PORT=10141
GERAETE=(/dev/ttyAMA0 /dev/ttyAMA2 /dev/ttyAMA4 /dev/i2c-1)

# Aus einer Datei oder über bash <(curl ...) gestartet: der passende Aufruf für Hinweise.
if [[ -f "$0" ]]; then START="bash $0"
else START="bash <(curl -fsSL https://raw.githubusercontent.com/Noetskal/signalk-macarthurhat/main/macarthur-setup.sh)"; fi

hilfe() {
    cat <<EOF
MacArthur HAT v1.2 ohne OpenPlotter (Raspberry Pi 5, Signal K Universal Installer)

Schnittstellen einschalten, danach neu starten:
  $START einrichten
Nach dem Neustart testen und Signal-K-Verbindungen anlegen:
  $START pruefen
Alles wieder zurücknehmen:
  $START entfernen

Als normaler Benutzer starten, nicht mit sudo. Das Skript fragt vor jeder
Änderung an der Boot-Konfiguration und legt Sicherungskopien an.
EOF
}

ok()     { printf '[OK]  %s\n' "$*"; }
info()   { printf '[i]   %s\n' "$*"; }
warn()   { printf '[!]   %s\n' "$*"; }
fehler() { printf '[X]   %s\n' "$*" >&2; exit 1; }
titel()  { printf '\n== %s ==\n' "$*"; }
# Einmal eingerichtete Zusatzfunktionen bleiben ohne neue Frage erhalten.
gewuenscht() { [[ -e "$1" ]] || frage "$2"; }
frage()  { local a; read -r -p "$1 [j/N] " a || a=""; [[ "$a" =~ ^[jJyY] ]]; }

# Gibt eine Datei ohne unseren Block aus.
ohne_block() {
    awk -v b="$BEGIN" -v e="$END" '$0==b{s=1;next} $0==e{s=0;next} !s' "$1"
}

marker_pruefen() {
    awk -v b="$BEGIN" -v e="$END" '
        $0==b{if(n)x=1;n=1;i=1} $0==e{if(!i)x=1;i=0} END{exit (x||i)}' "$1" \
        || fehler "$1: die MACARTHUR-Markierungen sind beschädigt. Bitte von Hand korrigieren."
}

# Aktive Zeilen, die auf dem Pi 5 gelten, ohne unseren Block und ohne Leerzeichen.
aktive_zeilen() {
    ohne_block "$CONFIG_TXT" | tr -d '\r' | awk '
        BEGIN{g=1}
        /^[ \t]*\[/{g=($0 ~ /\[(all|pi5)\]/);next}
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

boot_zeilen() {
    cat <<'EOF'
dtparam=uart0=on
dtoverlay=uart2-pi5
dtoverlay=uart4-pi5
dtparam=spi=on
dtoverlay=mcp251xfd,spi0-1,oscillator=20000000,interrupt=25
dtoverlay=w1-gpio,gpiopin=19
dtparam=i2c_arm=on
EOF
    # Hält das Strommodul an, solange der Pi läuft, und schaltet es am Ende ab.
    if [[ $SCHALTER = 1 ]]; then echo dtoverlay=gpio-poweroff,gpiopin=26,active_low=1; fi
}

# Overlays, die dieselben Pins belegen oder dasselbe Gerät anders einrichten.
konflikte() {
    aktive_zeilen | grep -E \
        '^dtoverlay=(uart[2-4]|midi-uart|mcp251|w1-gpio|spi0|spi1-|i2c0|i2c[1-3]-pi5|pwm|gpio-poweroff|gpio-shutdown)' \
        | grep -vxF -f <(boot_zeilen; echo dtoverlay=uart2; echo dtoverlay=uart4) || true
}

boot_block() {
    local da z
    da=$(aktive_zeilen)
    printf '%s\n[all]\n' "$BEGIN"
    echo "# UART0: MAIANA, UART2/UART4: NMEA 0183 1 und 2, SPI: NMEA 2000, GPIO19: 1-Wire, I2C: Sensoren"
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

# Liest Seatalk1 an GPIO20 und schickt $STALK-Sätze an Signal K. Das läuft auf
# dem Pi, weil dem Signal-K-Container die Python-Bibliothek gpiod fehlt.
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
                if chip.get_info().label == "pinctrl-rp1":
                    return path
    sys.exit("GPIO des Raspberry Pi 5 nicht gefunden")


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
    for g in "${GERAETE[@]}"; do
        grep -qE "^AddDevice=-?$g(:|\$)" <<<"$rest" || zeilen+="AddDevice=-$g"$'\n'
    done
    awk -v b="$BEGIN" -v e="$END" -v z="$zeilen" '
        /^# === END USER ADDITIONS ===/ && z!="" {print b; printf "%s", z; print e}
        {print}' <<<"$rest"
}

voraussetzungen() {
    [[ $EUID -ne 0 || -n "${TESTLAUF:-}" ]] || fehler "Bitte ohne sudo starten, als der Benutzer, unter dem Signal K läuft."
    grep -aq 'Raspberry Pi 5' "$MODEL_FILE" 2>/dev/null || fehler "Das Skript ist nur für den Raspberry Pi 5."
    [[ -r "$CONFIG_TXT" ]] || fehler "$CONFIG_TXT nicht gefunden."
    [[ -w "$QUADLET" ]] || fehler "$QUADLET nicht gefunden."
    grep -q '^# === END USER ADDITIONS ===' "$QUADLET" || fehler "$QUADLET hat keinen Block USER ADDITIONS."
    marker_pruefen "$CONFIG_TXT"; marker_pruefen "$QUADLET"
}

einrichten() {
    voraussetzungen
    local k neu seatalk=0 pakete=(i2c-tools can-utils jq curl)

    titel "Zusatzfunktionen"
    if gewuenscht "$SCHALTER_UNIT" "Bekommt der Pi seinen Strom vom 12-V-Strommodul des HAT, und soll der Schalter an 12V SW ihn herunterfahren?"; then
        command -v pinctrl >/dev/null || fehler "pinctrl fehlt: sudo apt install raspi-utils. Es wurde nichts geändert."
        SCHALTER=1; ok "Ein/Aus-Schalter: ja"
    else info "Ein/Aus-Schalter: nein"; fi
    if gewuenscht "$SEATALK_UNIT" "Ist am HAT Seatalk1 angeschlossen oder geplant?"; then
        seatalk=1; pakete+=(python3-libgpiod); ok "Seatalk1: ja"
    else info "Seatalk1: nein"; fi

    k=$(konflikte)
    if [[ -n "$k" ]]; then
        printf '%s\n' "$k"
        fehler "Diese Zeilen in $CONFIG_TXT passen nicht zum HAT. Bitte mit # auskommentieren und neu starten. Es wurde nichts geändert."
    fi

    titel "Boot-Konfiguration"
    neu=$(mktemp)
    { ohne_block "$CONFIG_TXT" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; echo; boot_block; } >"$neu"
    if cmp -s "$neu" "$CONFIG_TXT"; then
        ok "$CONFIG_TXT ist schon richtig"
    else
        diff -u --label vorher --label nachher "$CONFIG_TXT" "$neu" || true
        frage "Diese Änderung schreiben?" || fehler "Abgebrochen, es wurde nichts geändert."
        schreiben "$CONFIG_TXT" "$SUDO" <"$neu"
    fi
    rm -f "$neu"

    # Eine Anmeldekonsole auf UART0 würde die MAIANA stören.
    if grep -qE '(^| )console=ttyAMA0' "$CMDLINE_TXT"; then
        if frage "Auf der MAIANA-Schnittstelle läuft eine Anmeldekonsole. Abschalten?"; then
            sed -E 's/(^| )console=ttyAMA0[^ ]*/\1/g; s/  +/ /g; s/^ //' "$CMDLINE_TXT" | schreiben "$CMDLINE_TXT" "$SUDO"
        else
            warn "Die Konsole bleibt an, die MAIANA wird so nicht funktionieren."
        fi
    fi

    titel "NMEA 2000 und I2C beim Start"
    if grep -qsE '^Name=can(0|\*)' "$ETC"/systemd/network/*.network; then
        ok "can0 wird schon von systemd-networkd gestartet"
    else
        can_dienst | schreiben "$CAN_UNIT" "$SUDO"
        $SUDO systemctl daemon-reload
        $SUDO systemctl enable macarthur-can0.service
    fi
    echo i2c-dev | schreiben "$MODULES" "$SUDO"

    if [[ $SCHALTER = 1 ]]; then
        titel "Ein/Aus-Schalter"
        schalter_programm | schreiben "$LIB/schalter.sh" "$SUDO"
        schalter_dienst | schreiben "$SCHALTER_UNIT" "$SUDO"
        $SUDO systemctl daemon-reload
        $SUDO systemctl enable macarthur-schalter.service
    fi
    if [[ $seatalk = 1 ]]; then
        titel "Seatalk1"
        seatalk_programm | schreiben "$LIB/seatalk.py" "$SUDO"
        seatalk_dienst | schreiben "$SEATALK_UNIT" "$SUDO"
        $SUDO systemctl daemon-reload
        $SUDO systemctl enable macarthur-seatalk.service
    fi

    titel "Rechte und Testprogramme"
    $SUDO usermod -aG dialout,i2c "$(id -un)"
    $SUDO apt-get install -y "${pakete[@]}" \
        || warn "Pakete konnten nicht installiert werden. Vor 'pruefen' nachholen: sudo apt install ${pakete[*]}"

    titel "Signal-K-Container"
    neu=$(mktemp); container_datei >"$neu"
    schreiben "$QUADLET" "" <"$neu"; rm -f "$neu"

    titel "Fertig"
    echo "Jetzt neu starten:"
    echo "  sudo reboot"
    echo "Danach zum Testen:"
    echo "  $START pruefen"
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
    p=$(sed -n 's/^Environment=PORT=\([0-9][0-9]*\).*/\1/p' "$QUADLET" | head -1)
    echo "${p:-3000}"
}

verbindungen_lesen() {
    [[ -s "$TOKEN_FILE" ]] || return 1
    curl -fsS -m 10 -H "Authorization: Bearer $(cat "$TOKEN_FILE")" "http://127.0.0.1:$(sk_port)/skServer/providers"
}

# verbindung <id> <Gerät> <JSON>: legt an, wenn weder ID noch Gerät belegt sind.
verbindung() {
    local id=$1 geraet=$2 json=$3 code
    if [[ -z "$VERBINDUNGEN" ]]; then
        info "Bitte in Signal K unter Data Connections anlegen: ID $id, $geraet"
        return
    fi
    if belegt "$id" "$geraet"; then ok "Verbindung für $geraet gibt es schon"; return; fi
    frage "Signal-K-Verbindung '$id' für $geraet anlegen?" || return 0
    code=$(curl -sS -m 10 -o /dev/null -w '%{http_code}' -X POST \
        -H "Authorization: Bearer $(cat "$TOKEN_FILE")" -H 'Content-Type: application/json' \
        --data "$json" "http://127.0.0.1:$(sk_port)/skServer/providers") || code=000
    if [[ "$code" == 200 ]]; then ok "Verbindung '$id' angelegt"; NEU=1
    else warn "Verbindung '$id' nicht angelegt (HTTP $code). Bitte in Signal K von Hand anlegen."; fi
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
    local g p baud wind=0 id_c frames n
    NEU=0; VERBINDUNGEN=$(verbindungen_lesen 2>/dev/null) || VERBINDUNGEN=""
    command -v jq >/dev/null || fehler "jq fehlt: sudo apt install jq"

    titel "Geräte auf dem Pi und im Container"
    for g in "${GERAETE[@]}"; do
        if [[ ! -e "$g" ]]; then warn "$g fehlt auf dem Pi. Schon 'einrichten' und neu gestartet?"
        elif podman exec signalk-server sh -c "[ -r $g ] && [ -w $g ]" 2>/dev/null; then ok "$g"
        else warn "$g ist auf dem Pi da, aber im Container nicht nutzbar: systemctl --user daemon-reload && systemctl --user restart signalk-server"; fi
    done

    titel "MAIANA (ttyAMA0)"
    if [[ -e /dev/ttyAMA0 ]]; then verbindung maiana /dev/ttyAMA0 "$(seriell_json maiana /dev/ttyAMA0 38400)"; fi

    titel "Windsensor (NMEA 0183)"
    for p in /dev/ttyAMA2 /dev/ttyAMA4; do
        [[ -e "$p" ]] || continue
        if belegt "-" "$p"; then ok "Verbindung für $p gibt es schon"; wind=1; continue; fi
        info "Höre auf $p ..."
        if baud=$(nmea_suchen "$p"); then
            ok "Daten auf $p mit $baud Baud"; wind=1
            id_c=nmea0183-1; [[ "$p" == /dev/ttyAMA4 ]] && id_c=nmea0183-2
            verbindung "$id_c" "$p" "$(seriell_json "$id_c" "$p" "$baud")"
        fi
    done
    [[ $wind = 1 ]] || warn "Keine NMEA-0183-Daten. Hat der Sensor Strom? Sonst RX+ und RX- am HAT tauschen, das ist laut Doku unschädlich."

    if [[ -e "$SEATALK_UNIT" ]]; then
        titel "Seatalk1"
        if ! systemctl is-active --quiet macarthur-seatalk; then
            warn "Der Dienst läuft nicht. Details: systemctl status macarthur-seatalk"
        elif [[ -n "$($SUDO journalctl -b -u macarthur-seatalk -g 'Erste Seatalk1-Daten' -o cat 2>/dev/null)" ]]; then ok "Daten empfangen"
        else warn "Noch keine Daten seit dem Start. Haben die Seatalk1-Geräte Strom, und ist 12V SW an?"; fi
        verbindung seatalk1 "UDP-Port $SEATALK_PORT, NMEA 0183" '{"id":"seatalk1","enabled":true,"type":"NMEA0183","logging":false,"options":{"type":"udp","port":"'$SEATALK_PORT'","validateChecksum":true}}'
    fi

    if [[ -e "$SCHALTER_UNIT" ]]; then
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

    titel "1-Wire"
    n=0
    for g in /sys/bus/w1/devices/*-*; do
        [[ -e "$g/w1_slave" ]] || continue
        n=$((n+1)); p=$(sed -n 's/.*t=\(-\{0,1\}[0-9]*\).*/\1/p' "$g/w1_slave" || true)
        ok "${g##*/}: $(awk -v t="${p:-0}" 'BEGIN{printf "%.1f", t/1000}') °C"
    done
    if (( n > 0 )); then
        podman exec signalk-server ls /sys/bus/w1/devices >/dev/null 2>&1 \
            || warn "Die 1-Wire-Sensoren sind im Container nicht sichtbar."
        info "Dafür im Signal K Appstore installieren: signalk-1wire-temperature"
    else warn "Kein 1-Wire-Sensor gefunden."; fi

    titel "I2C"
    if [[ -e /dev/i2c-1 ]] && command -v i2cdetect >/dev/null; then i2c_erkennen
    else warn "I2C ist nicht bereit (/dev/i2c-1 oder i2c-tools fehlt)."; fi

    info "Plugin für BME680 und MPU-9250/6500: https://github.com/Noetskal/signalk-i2c"

    if [[ $NEU = 1 ]]; then titel "Fertig"; echo "Neue Verbindungen aktivieren:  systemctl --user restart signalk-server"; fi
}

entfernen() {
    voraussetzungen
    frage "Alle Änderungen des Skripts zurücknehmen?" || exit 0
    local t u; t=$(mktemp)
    ohne_block "$CONFIG_TXT" >"$t"; schreiben "$CONFIG_TXT" "$SUDO" <"$t"
    ohne_block "$QUADLET" >"$t"; schreiben "$QUADLET" "" <"$t"; rm -f "$t"
    for u in "$CAN_UNIT" "$SCHALTER_UNIT" "$SEATALK_UNIT"; do
        [[ -e "$u" ]] || continue
        $SUDO systemctl disable "$(basename "$u")" || true
        $SUDO rm -f "$u"
    done
    $SUDO systemctl daemon-reload
    $SUDO rm -f "$MODULES" "$LIB/schalter.sh" "$LIB/seatalk.py"
    ok "Zurückgenommen. Neu starten: sudo reboot"
    info "Unverändert bleiben: Gruppen, installierte Pakete, cmdline.txt (Sicherung daneben) und Signal-K-Verbindungen."
}

case "${1:-}" in
    einrichten) einrichten ;;
    pruefen)    pruefen ;;
    entfernen)  entfernen ;;
    *)          hilfe; exit 1 ;;
esac
