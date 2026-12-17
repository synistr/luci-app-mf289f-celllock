# LTE-Zellsperre für das ZTE MF289F

[English](README.md) · LuCI-App für OpenWrt 25.12.6

Unter **Netzwerk → LTE-Zellsperre** kannst du eine Hauptzelle über EARFCN und PCI auswählen. Die Seite zeigt die aktuelle Hauptzelle, die im Modem gespeicherte Sperre und die aktiven Träger getrennt an. Ein Klick auf einen Träger übernimmt die Werte ins Formular.

![LuCI mit simulierten Zellen und B7 als Testauswahl](assets/panel-de.png)

## Voraussetzungen

- MF289F Ver.A(T2), ursprünglich Vodafone DE B08, mit Modemversion `BD_VDFDEMF289F1V1.0.0B05`.
- Die [QMI-Schnittstelle](https://github.com/synistr/zte-openwrt-flasher/blob/main/guides/03-wifi-lte-and-post-install.md) heißt `lte` und verwendet `/dev/cdc-wdm0`. Die App prüft, ob `wwan0` und `/dev/ttyUSB1` zum selben Modem gehören.
- Bei einer anderen Modemversion, fehlenden Geräten oder einer Liste mit mehreren gesperrten Zellen sind Änderungen blockiert.
- Die App übernimmt die vorhandene Bandauswahl. Das Netz entscheidet über die Zusatzträger. Eine Zellsperre garantiert keine 4CA. Ein Zusatzträger kann als Hauptzelle ungeeignet sein.

Die Statusabfrage wurde auf einem echten B05-Modem geprüft. Der Zellwechsel per QMI wurde zuvor separat am Gerät getestet. Die Schreib- und Wiederherstellungsfunktionen dieser App liefen bisher mit simuliertem Modem unter OpenWrt.

## Installation und Bedienung

**Ein Test trennt LTE kurzzeitig. Die Sperre kann einen Neustart des Modems überdauern.** Sichere deine Einstellungen und bleibe über LAN oder lokales WLAN mit dem Router verbunden.

Vergleiche bei einem selbst gebauten, unsignierten APK die Prüfsumme mit einer vertrauenswürdigen Kopie. Kopiere das Paket nach `/tmp` auf dem Router. Für die Abhängigkeiten braucht der Router während der Installation Internetzugang.

```sh
apk update
apk add --allow-untrusted /tmp/luci-app-mf289f-celllock-0.1.0-r2.apk
```

Öffne LuCI erneut. Das Paket startet den Dienst `mf289f-cell-ui`. Ohne gespeicherten Test oder verwaltete Sperre liest der Dienst nur den Status aus.

1. Wähle einen Träger oder gib EARFCN (0–65535) und PCI (0–503) deiner lokalen Zelle ein.
2. Klicke auf **Sperre testen**, prüfe die Werte und wähle **Test starten**. Nach dem Wiederanmelden wartet der Dienst bis zu 90 Sekunden auf die gewählte Zelle, die passende Sperre und eine aktive LTE-Schnittstelle.
3. Prüfe Internetzugang und Geschwindigkeit. Bestätige mit **Zelle beibehalten** innerhalb von 120 Sekunden nach dem Verbindungsaufbau oder wähle **Vorherige Auswahl wiederherstellen**. Auch bei geschlossenem Browser läuft die Frist auf dem Router weiter.
4. **Sperre aufheben** gibt die Zellwahl wieder frei. Die aktivierten LTE-Bänder bleiben unverändert.

Der Dienst überwacht bestätigte Sperren. Fehlt die LTE-Verbindung oder die gewählte Zelle 180 Sekunden lang, versucht er, seine Sperre aufzuheben. Die Überwachung prüft den Funk- und Schnittstellenstatus. Einen Internetausfall bei weiterhin aktiver LTE-Schnittstelle erkennt sie unter Umständen nicht. Antwortet das Modem nicht, kann sich die Wiederherstellung verzögern.

## Bestehender Dienst und Wiederherstellung

Solange der ältere Dienst `mf289f-celllock` läuft oder zum Systemstart aktiviert ist, bleibt die App im Lesemodus. Wenn du wechseln möchtest, prüfe zuerst die gespeicherte Bandauswahl und den lokalen Zugriff. Beim Stoppen des alten Dienstes kann dessen vorübergehende Bandfreigabe entfallen. Die App übernimmt keine standortspezifischen Bandregeln. Vermeide parallele Änderungen am Modem.

Der Dienst speichert vor dem Test die bisherige Auswahl, setzt die neue Sperre über QMI NAS `0x00AF` und liest sie mit `0x00D7` zurück. Nach einem unterbrochenen Test versucht er beim Start, die alte Auswahl wiederherzustellen. Hat ein anderes Programm eine abweichende Sperre gesetzt, pausiert die Wiederherstellung. Prüfe in diesem Fall den Dienst unter **System → Systemstart**, das Modem und die Statusmeldung in LuCI.

Beende vor einer Deinstallation oder einem Firmware-Upgrade alle Tests. Hebe die Sperre auf und prüfe die automatische Zellwahl sowie den LTE-Zugang. Anschließend kannst du die App mit `apk del luci-app-mf289f-celllock` entfernen. Das Modem kann die Sperre auch ohne App behalten.

[Anleitung zum Bauen und Testen](README.md#build-and-test)
