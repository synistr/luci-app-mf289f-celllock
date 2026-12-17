# LTE-Zellsperre für das ZTE MF289F

[English](README.md) · LuCI und SSH für OpenWrt 25.12.6

Unter **Netzwerk → LTE-Zellsperre** kannst du eine Hauptzelle über EARFCN und PCI auswählen. Du testest sie, bevor du sie speicherst. Bei einem fehlgeschlagenen oder unbestätigten Test kehrt der Router zur vorherigen Auswahl zurück.

![LuCI mit simulierten LTE-Trägern und Ereignisprotokoll](assets/panel-de.png)

## Voraussetzungen

- MF289F Ver.A(T2), ursprünglich Vodafone DE B08, mit Modemversion `BD_VDFDEMF289F1V1.0.0B05`.
- Die [QMI-Schnittstelle](https://github.com/synistr/zte-openwrt-flasher/blob/main/guides/03-wifi-lte-and-post-install.md) heißt `lte` und verwendet `/dev/cdc-wdm0`. Die App prüft, ob `wwan0` und `/dev/ttyUSB1` zum selben Modem gehören.
- Abweichende Modems, fehlende Geräte oder mehrere gesperrte Zellen blockieren Änderungen. Auch während der ältere Dienst `mf289f-celllock` läuft oder für den Systemstart aktiviert ist, bleibt die App im Lesemodus.
- Für den Internettest sendet die App über `wwan0` einen Ping an 1.1.1.1 und bei Bedarf an 9.9.9.9. Mindestens eine Adresse muss antworten. Gesperrte Pings können wie ein Ausfall wirken. DNS und Anwendungen prüft die App dabei nicht.

Die Statusabfrage und die grundlegende Zellsperre wurden am B05-Modem geprüft. Der vollständige Ablauf dieser Version mit Bandfreigabe und Wiederherstellung lief bisher nur mit simuliertem Modem. Behalte lokalen Zugriff.

## Installation und Updates

Dies ist ein lokaler Entwicklungsstand. Der öffentliche Feed ist noch nicht verfügbar. Die [Bauanleitung](BUILD.md) beschreibt den lokalen Test und die spätere Veröffentlichung.

Nach Veröffentlichung verwendest du den SSH-Befehl aus der neuesten Release-Beschreibung. Er prüft die Prüfsummen von Installer und öffentlichem Schlüssel, richtet den signierten Feed ein und installiert die App über ihren Paketnamen. APK vertraut diesem Schlüssel systemweit. Führe den Befehl nur aus, wenn du dem Herausgeber vertraust. Öffne LuCI danach neu.

Beende vor einem Update jeden laufenden Zelltest. Für Updates über den eingerichteten Feed nutze **System → Software** in LuCI oder diesen Befehl.

```sh
apk update && apk upgrade luci-app-mf289f-celllock
```

Der Installer kann auch eine lokal installierte APK auf den Feed umstellen. Ein Update startet den aktivierten Dienst neu. Es gibt keine zeitgesteuerten Updates.

## Eine Zelle testen

**Ein Zellwechsel unterbricht LTE. Die Sperre kann einen Modemneustart überdauern.** Sichere deine Einstellungen und bleibe über LAN oder lokales WLAN verbunden. Lass den Router während der Wiederherstellung eingeschaltet.

1. Wähle einen Träger oder gib EARFCN (0–65535) und PCI (0–503) deiner lokalen Zelle ein. Die Auswahl füllt zunächst nur das Formular aus.
2. Lass **Temporäres Zusatzband** auf **Keines** oder wähle ein Band, das in deiner gespeicherten Auswahl fehlt. Sind alle Bänder freigegeben, entfällt das Feld. Aktive und gespeicherte Maske müssen übereinstimmen, sofern die App die Differenz nicht selbst verwaltet. Die gespeicherten Bänder bleiben erhalten. Welche Zusatzträger tatsächlich aktiv sind, bestimmt das Netz. 4CA ist deshalb nicht garantiert.
3. Klicke auf **Sperre testen** und bestätige den Start. Nach dem Wiederaktivieren von LTE kontrolliert der Router Zielzelle, Sperre und Internetzugang. Die Rückkehr beginnt, wenn das antwortende Modem die Zielzelle nach 20 Sekunden noch nicht erreicht hat oder die Verbindung nach 60 Sekunden nicht bereit ist. Modembefehle und die erneute Einbuchung kosten zusätzliche Zeit.
4. Sobald die Prüfung gelingt, hast du **30 Sekunden** für **Zelle beibehalten**. Ohne Bestätigung oder bei zwei aufeinanderfolgenden fehlgeschlagenen Prüfungen während dieser Frist stellt der Router die vorherige Auswahl wieder her. Über **Vorherige Auswahl wiederherstellen** kannst du früher abbrechen. Die Frist läuft auch bei geschlossenem Browser.
5. **Sperre aufheben** aktiviert die automatische Zellwahl. Die App nimmt nur ihre eigene vorübergehende Bandfreigabe zurück.

Zur Übernahme einer bestehenden Sperre beendest und deaktivierst du den alten Dienst bei lokalem Zugriff. Prüfe danach die Bandmaske und die Sperre. Wähle dieselbe Zelle und das gewünschte Zusatzband, teste und bestätige. Dafür trennt die App LTE nicht. Einstellungen und Benachrichtigungen des alten Dienstes werden nicht importiert.

Die Bandliste des B05 umfasst B1, B3, B7, B8, B20, B28, B32 und B38. Der Dienst verwendet die [standardisierten EARFCN-Bereiche](https://www.etsi.org/deliver/etsi_TS/136100_136199/136101/18.12.00_60/ts_136101v181200p.pdf#page=195). B32 dient nur dem Download. Als Hauptband kommen nur gespeicherte Bänder mit Uplink infrage. Welche der angebotenen Bänder am Standort verfügbar sind, hängt vom Netz ab.

## Überwachung und Wiederherstellung

Der Dienst prüft bestätigte Sperren alle 15 Sekunden, bei geöffneter Ansicht häufiger. Er gibt das Zusatzband erneut frei, wenn Sperre, aktive Hauptzelle, gespeicherte Maske und Internetzugang stimmen. Bei Verlust dieser Bedingungen, beim Entsperren und beim geordneten Stoppen nimmt er seine Freigabe zurück. Bandänderungen anderer Werkzeuge bleiben erhalten.

Ab 90 Sekunden Routerlaufzeit gilt bei Internetausfall und ansprechbarem Modem die automatische Freigabe nach 90 Sekunden ohne Zielzelle oder 180 Sekunden ohne Internet. Fehlende Modemantworten können die Rückkehr verzögern. Der Dienst kontrolliert die Sperre vor dem Schreiben. Er setzt eine extern geänderte Sperre nicht erneut. Bei einer widersprüchlichen Auswahl pausiert die Wiederherstellung.

Das Ereignisprotokoll zeigt bis zu 100 Einträge aus den letzten 24 Stunden im RAM. Beim Neustart ist es leer. Nur bei Änderungen der Sperre oder Bandregel speichert der Dienst einen kleinen Wiederherstellungsdatensatz dauerhaft. Nach einem unterbrochenen Test stellt er beim Start die vorherige Auswahl wieder her.

## Terminal

Beide Oberflächen nutzen denselben Dienst. Ersetze die Beispielwerte durch eine lokale Zelle. Optional kannst du an den Testbefehl `--band N` anhängen. Wähle dafür eine Bandnummer, die im Formular angeboten wird.

```sh
mf289f-cell-ui status
mf289f-cell-ui events
mf289f-cell-ui test 2850 201
```

Prüfe mit `status`, ob die Phase `trial` erreicht ist. Bestätige mit `mf289f-cell-ui confirm` oder brich mit `mf289f-cell-ui restore` ab. Eine eingereihte Anfrage muss das Modem erst noch bestätigen. Mit `mf289f-cell-ui unlock` kehrst du zur automatischen Zellwahl zurück.

## Entfernen

Beende vor dem Entfernen oder einem Firmware-Upgrade alle Tests. Hebe die Sperre auf und prüfe die automatische Zellwahl sowie den LTE-Zugang. Das Modem kann die Sperre auch ohne App behalten. Anschließend kannst du Paket und Feed entfernen.

```sh
apk del luci-app-mf289f-celllock && rm -f /etc/apk/repositories.d/mf289f-celllock.list /etc/apk/keys/mf289f-celllock.pem
```
