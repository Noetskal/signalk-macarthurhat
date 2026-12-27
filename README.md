# signalk-macarthurhat

Richtet das [MacArthur HAT](https://macarthur-hat-documentation.readthedocs.io/) v1.2 ohne OpenPlotter für Signal K ein.

Voraussetzungen: Raspberry Pi 5 und Signal K über den [Universal Installer](https://github.com/dirkwa/signalk-universal-installer).

## Einrichten

Auf dem Pi als normaler Benutzer ausführen, nicht mit `sudo`:

    bash <(curl -fsSL https://raw.githubusercontent.com/Noetskal/signalk-macarthurhat/main/macarthur-setup.sh) einrichten
    sudo reboot

Das Skript zeigt die Änderung an der Boot-Konfiguration, fragt nach und legt Sicherungskopien an.

Nach dem Neustart testen. Die angeschlossenen Geräte müssen dabei Strom haben:

    bash <(curl -fsSL https://raw.githubusercontent.com/Noetskal/signalk-macarthurhat/main/macarthur-setup.sh) pruefen

`pruefen` sucht die angeschlossenen Geräte und legt nach Rückfrage die Verbindungen in Signal K an. `entfernen` nimmt die Einrichtung wieder zurück. Unverändert bleiben dabei Gruppen, installierte Pakete, `cmdline.txt` und die Verbindungen in Signal K.

## Was eingerichtet wird

| Funktion | Anschluss | Gerät |
|---|---|---|
| AIS (MAIANA) | UART0 | `/dev/ttyAMA0` |
| NMEA 0183, Anschluss 1 | UART2 | `/dev/ttyAMA2` |
| NMEA 0183, Anschluss 2 | UART4 | `/dev/ttyAMA4` |
| NMEA 2000 | SPI0 CE1, GPIO25 | `can0`, 250 kbit/s |
| 1-Wire | GPIO19 | `/sys/bus/w1/devices` |
| I2C-Sensoren | GPIO2, GPIO3 | `/dev/i2c-1` |

Seatalk1 und der Ein/Aus-Schalter werden nicht eingerichtet.

## Passende Plugins

- MAIANA: [signalk-maiana](https://github.com/Noetskal/signalk-maiana)
- BME680 und MPU-9250/6500: [signalk-i2c](https://github.com/Noetskal/signalk-i2c)
- 1-Wire: [signalk-1wire-temperature](https://github.com/johansolve/signalk-1wire-temperature)

Lizenz: MIT
