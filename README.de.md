# LTE-Zellsperre für das ZTE MF289F

[English](README.md) · [Aktueller Release](https://github.com/synistr/luci-app-mf289f-celllock/releases/latest) · [Bauen und testen](BUILD.md)

Wähle die LTE-Hauptzelle deines MF289F aus. Vergleiche Geschwindigkeit und Ping, bevor du die Sperre beibehältst. Andere Zellen können über Carrier Aggregation weiterhin zusätzliche Bandbreite liefern.

Die App funktioniert in LuCI und per SSH. Wenn du während eines Tests den Browser schließt oder die Verbindung verlierst, läuft die Frist für die automatische Rückkehr auf dem Router weiter.

![LuCI mit vier simulierten LTE-Trägern, Zellauswahl und Ereignisprotokoll](assets/panel-de.png)

## Voraussetzungen

- **Router** — ZTE MF289F Ver.A(T2), ursprünglich Vodafone DE B08, mit OpenWrt 25.12.6, LuCI und APK.
- **Modem-Firmware** — `BD_VDFDEMF289F1V1.0.0B05`. Bei anderen Versionen sind Änderungen gesperrt.
- **Verbindung** — [QMI-Einrichtung](https://github.com/synistr/zte-openwrt-flasher/blob/main/guides/03-wifi-lte-and-post-install.md) mit der Schnittstelle `lte` auf `/dev/cdc-wdm0`, der Datenschnittstelle `wwan0` und dem AT-Port `/dev/ttyUSB1` am selben Modem.

Die Statusabfrage und die grundlegende Zellsperre wurden am B05-Modem geprüft. Der vollständige Ablauf der App mit temporärem Zusatzband und automatischer Wiederherstellung wurde unter OpenWrt mit simuliertem Modem getestet.

## Installation

1. Verbinde dich über LAN oder lokales WLAN mit dem Router. Sichere deine Einstellungen. Für die Installation der Abhängigkeiten braucht der Router Internetzugang.
2. Kopiere den **einzeiligen Installationsbefehl** aus dem [aktuellen Release](https://github.com/synistr/luci-app-mf289f-celllock/releases/latest) und führe ihn per SSH als root auf dem Router aus.
3. Öffne LuCI erneut und gehe zu **Netzwerk → LTE-Zellsperre**.

Der Befehl prüft die Prüfsummen von Installer und öffentlichem Schlüssel, bevor er den signierten APK-Feed einrichtet. APK vertraut diesem Schlüssel systemweit. Installiere die App nur, wenn du dem Herausgeber vertraust. Die Installation allein wählt keine neue Zelle aus.

## Eine Zelle testen

**Ein Zellwechsel unterbricht LTE. Die Sperre kann einen Modemneustart überdauern.** Bleibe lokal verbunden, bis du den Internetzugang geprüft hast.

1. Wähle einen aktiven Träger aus oder gib EARFCN und PCI deiner Zelle ein. Die Auswahl füllt zunächst nur das Formular aus.
2. Lass **Temporäres Zusatzband** beim ersten Test auf **Keines**.
3. Klicke auf **Sperre testen** und bestätige den Start. Der Router prüft die Sperre im Modem, die tatsächliche Hauptzelle und den Internetzugang.
4. Sobald die Prüfung gelingt, hast du **30 Sekunden** für **Zelle beibehalten**. Ohne Bestätigung stellt der Router die vorherige Auswahl wieder her. Über **Vorherige Auswahl wiederherstellen** kannst du früher abbrechen.

Mit **Sperre aufheben** kehrst du zur automatischen Zellwahl zurück.

### Wozu dient das temporäre Zusatzband?

Angenommen, du hast B3 gesperrt, weil die Verbindung mit B3 als Hauptzelle instabil ist. Dann kannst du eine geeignete Zelle auf B1 festlegen und B3 vorübergehend für zusätzliche Bandbreite freigeben. Deine gespeicherte Bandauswahl bleibt erhalten. Welche Zusatzträger tatsächlich aktiv werden, bestimmt das Netz.

Du kannst ein zusätzliches Band aus den gespeicherten, aber deaktivierten Bändern auswählen. Sind alle unterstützten Bänder aktiv, entfällt das Feld. Das B05-Profil umfasst B1, B3, B7, B8, B20, B28, B32 und B38. B32 dient nur dem Download. Als Hauptband kommen nur aktivierte Bänder mit Uplink infrage.

Die App prüft vor einer Änderung die aktive und die gespeicherte Bandmaske. Nach einem Verbindungsabbruch oder Neustart kann sie das Zusatzband erneut freigeben, sobald Sperre, Hauptzelle und Internetzugang bestätigt sind. Beim Entsperren oder geordneten Stoppen des Dienstes nimmt sie die Freigabe zurück.

## Automatische Wiederherstellung

| Situation | Reaktion des Routers |
| --- | --- |
| Das Modem antwortet, hat die Zielzelle nach 20 Sekunden aber noch nicht erreicht | Die Rückkehr zur vorherigen Auswahl beginnt |
| Nach 60 Sekunden ist die Verbindung noch nicht bereit | Die Rückkehr zur vorherigen Auswahl beginnt |
| Während der Bestätigungsfrist scheitern zwei Prüfungen hintereinander oder die 30 Sekunden laufen ab | Der Router stellt die vorherige Auswahl wieder her |
| Bei einer bestätigten Sperre fällt das Internet aus | Der Router entsperrt nach 90 Sekunden ohne Zielzelle oder 180 Sekunden ohne Internet |

Die Testfristen beginnen, sobald LTE wieder aktiviert ist. Die erneute Einbuchung in die vorherige Zelle dauert zusätzlich. Nach einem Routerneustart wartet die Überwachung bestätigter Sperren zunächst 90 Sekunden. Fehlende Modemantworten oder widersprüchliche Änderungen anderer Programme können die Wiederherstellung verzögern.

Der Internettest sendet über LTE einen Ping an `1.1.1.1` und bei Bedarf an `9.9.9.9`. Mindestens eine Adresse muss antworten. Gesperrte Pings können wie ein Ausfall wirken. DNS prüft die App dabei nicht.

Das **Ereignisprotokoll** zeigt bis zu 100 Einträge aus den letzten 24 Stunden im RAM. Beim Neustart ist es leer. Ein separat gespeicherter Datensatz ermöglicht die Rückkehr zur vorherigen Auswahl nach einem unterbrochenen Test.

## SSH

LuCI und das Terminal nutzen denselben Dienst. Diese beiden Befehle lesen nur den aktuellen Zustand und die Ereignisse aus.

```sh
mf289f-cell-ui status
mf289f-cell-ui events
```

Ersetze für einen Zelltest die Beispielwerte durch EARFCN und PCI deiner lokalen Zelle. Optional kannst du mit `--band N` eine in LuCI angebotene Bandnummer ergänzen.

```sh
mf289f-cell-ui test 2850 201
```

Prüfe mit `mf289f-cell-ui status`, ob die Phase `trial` erreicht ist. Bestätige mit `mf289f-cell-ui confirm` oder brich mit `mf289f-cell-ui restore` ab. Mit `mf289f-cell-ui unlock` kehrst du zur automatischen Zellwahl zurück.

Solange der ältere Dienst `mf289f-celllock` läuft oder für den Systemstart aktiviert ist, bleibt die App im Lesemodus. Zur Übernahme einer Sperre beendest und deaktivierst du den alten Dienst bei lokalem Zugriff, prüfst die gespeicherten Bänder und testest und bestätigst dieselbe Zelle.

## Updates und Deinstallation

Beende vor einem Update jeden laufenden Zelltest. Nutze **System → Software** in LuCI oder nach Einrichtung des Feeds diesen Befehl.

```sh
apk update && apk upgrade luci-app-mf289f-celllock
```

Hebe vor der Deinstallation oder einem Firmware-Upgrade die Sperre auf. Prüfe die automatische Zellwahl und den LTE-Zugang. Anschließend kannst du Paket, Feed und öffentlichen Schlüssel entfernen.

```sh
apk del luci-app-mf289f-celllock && rm -f /etc/apk/repositories.d/mf289f-celllock.list /etc/apk/keys/mf289f-celllock.pem
```
