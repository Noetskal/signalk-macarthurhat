# signalk-macarthurhat

Richtet das [MacArthur HAT](https://macarthur-hat-documentation.readthedocs.io/) v1.2 ohne OpenPlotter für Signal K ein.

Voraussetzungen: Raspberry Pi 5 und Signal K über den [Universal Installer](https://github.com/dirkwa/signalk-universal-installer).

## Einrichten

Auf dem Pi als normaler Benutzer ausführen, nicht mit `sudo`:

    bash <(curl -fsSL https://raw.githubusercontent.com/Noetskal/signalk-macarthurhat/main/macarthur-setup.sh) einrichten
    sudo reboot

Zuerst fragt das Skript, ob der Ein/Aus-Schalter und Seatalk1 eingerichtet werden sollen. Danach zeigt es die Änderung an der Boot-Konfiguration, fragt noch einmal nach und legt Sicherungskopien an.

Das geht auch ohne angeschlossene Geräte. Nach dem Neustart testen, für die Suche nach Geräten müssen diese Strom haben:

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
| Seatalk1, nur Empfang (auf Wunsch) | GPIO20 | UDP-Port 10141 |
| Ein/Aus-Schalter (auf Wunsch) | GPIO21, GPIO26 | Dienst `macarthur-schalter` |

### Ein/Aus-Schalter

Nur sinnvoll, wenn das 12-V-Strommodul des HAT den Pi versorgt. Wird 12V SW abgeschaltet, fährt der Pi nach etwa drei Sekunden herunter, danach nimmt das HAT ihm den Strom. Beim Einschalten startet er wieder.

Der Schalter wird erst überwacht, wenn seit dem Start 12 V an 12V SW anlagen. Am Schreibtisch mit USB-Netzteil bleibt der Pi also an. Netzteil und Strommodul nicht gleichzeitig anschließen.

Vor der ersten Benutzung `pruefen` ausführen. Es kontrolliert, ob das Strommodul bis zum Ende des Herunterfahrens an bleibt.

### Seatalk1

Ein Dienst auf dem Pi (`macarthur-seatalk`) liest die Daten und schickt sie als `$STALK`-Sätze an Signal K. `pruefen` legt dort die passende Verbindung an. Die Seatalk-Verbindung von Signal K selbst funktioniert im Container nicht, weil ihm die Python-Bibliothek `gpiod` fehlt.

## Passende Plugins

- MAIANA: [signalk-maiana](https://github.com/Noetskal/signalk-maiana)
- BME680 und MPU-9250/6500: [signalk-i2c](https://github.com/Noetskal/signalk-i2c)
- 1-Wire: [signalk-1wire-temperature](https://github.com/johansolve/signalk-1wire-temperature)

Lizenz: MIT
