# LTE cell lock for the ZTE MF289F

Choose your primary LTE cell in LuCI or over SSH while keeping carrier aggregation available.

## Install

Run as root over SSH. This verifies the installer and adds a signed feed whose key APK trusts system-wide. If another feed fails to update, for example a third-party feed without its key, the installer continues with the feeds that loaded.

```sh
(f=$(mktemp) && trap 'rm -f "$f"' EXIT && wget -O "$f" https://synistr.github.io/luci-app-mf289f-celllock/install.sh && echo "4dd2f71ee1d2316e7c4cb75fc0204e3caac3da5ca76b559fd0c918738f8ba2df  $f" | sha256sum -c - && sh "$f")
```

## Use

**Stay on LAN or local Wi-Fi.** Switching cells interrupts LTE. Automatic recovery was tested with a simulated modem.

1. Open **Network → LTE cell lock** in LuCI. If another package adds a **Modem** menu, the page is listed there too.
2. Select a carrier, a nearby cell or a saved cell, or enter the EARFCN and PCI. Leave **Temporary band** set to **None** for your first test.
3. Click **Test lock**. Once internet access returns, you have **30 seconds** to keep the cell. Otherwise the router restores the previous selection.

Use **Unlock** before uninstalling. A lock can survive a modem reboot.

If OpenWrt is still connecting 75 seconds after a test changes the cell, the service asks OpenWrt to stop that setup before restoring the previous cell. It verifies the original interface and USB modem and waits until the interface is down. If another profile is active or OpenWrt cannot confirm the state, recovery waits and retries. Keep the router powered on and check the event log.

### Nearby and saved cells

While the page is open, the service reads `AT$QCRSRP?` and `AT$QCRSRQ?` every few seconds and lists the cells the modem measures, strongest first. Click a row to fill in its EARFCN and PCI. These queries are read-only and stop when nobody views the status. The list can be incomplete. If the modem rejects both queries, the list stays hidden.

**Save cell** stores up to 20 cells with an optional name in `/etc/config/mf289f_celllock`. Saving a cell changes nothing on the modem. Over SSH, use `mf289f-cell-ui cells`, `mf289f-cell-ui save-cell 100 290 "Tower north"` and `mf289f-cell-ui remove-cell 100 290`.

### Modem connection

The app matches the OpenWrt QMI interface, USB control device, AT port and data link automatically. Keep your existing interface name and network settings. The app needs the MF289F modem in QMI mode. MBIM and ModemManager connections are unsupported.

Open **Modem connection** to see what the app found. If more than one interface matches, select one and click **Save selection**. Leave the AT port on **Automatic** unless you need another port on that modem. Other profiles on the same modem must be idle. If a saved choice disappears, switch back to **Automatic** and save again.

Over SSH, `mf289f-cell-ui status` shows the detected devices, available choices and any reason for pausing. Use `mf289f-cell-ui select wan` to select an interface, `mf289f-cell-ui select wan /dev/ttyUSB7` to also pin a detected AT port, or `mf289f-cell-ui select -` to reset both. These settings only affect the cell lock app.

Automatic detection prefers a port that returns a valid serving cell. The service reads the cell and carriers together when possible and falls back to separate queries. Without reception it keeps a port that can identify the modem, so you can still unlock. A new test requires a valid serving cell and working LTE internet access.

If the AT port stays busy, close other modem dashboards or pause their polling. The service checks for open ports and uses the shared lock `/var/lock/modem-at.lock`. Other apps can still start a query without taking this lock.

### Troubleshooting

LuCI reports SIM faults and LTE registration problems when the modem provides that information. The service checks these only when the serving cell or LTE connectivity check fails, so a healthy connection can show `unknown` for both in the report. It never submits a PIN or PUK. A missing modem response or a confirmed SIM fault pauses automatic release of a saved lock. An explicit modem error alone cannot trigger the shorter 90-second release timer.

For a GitHub issue, open **Event log → Show diagnostics** and review the report before clicking **Download JSON**. Over SSH, use `mf289f-cell-ui diagnostics`. Both read the last snapshot without querying the modem or uploading anything. If `stale` is true, open the LuCI page or run `mf289f-cell-ui status`, wait for an update and try again. The report excludes interface names, device paths, identifiers, addresses, cell numbers, raw modem replies and the event log. Full status output and screenshots can contain these details.

## Tested on

MF289F Ver.A(T2) with Vodafone DE modem firmware `BD_VDFDEMF289F1V1.0.0B05`, OpenWrt 25.12.6 and a [QMI interface](https://github.com/synistr/zte-openwrt-flasher/blob/main/guides/03-wifi-lte-and-post-install.md) using raw IP or QMAP. The interface can have any name.

The app accepts primary cells on B1, B3, B7, B8, B20, B28 and B38 if the modem's saved band mask includes them. B40 (TDD 2300) is not supported. It is missing from the LTE band lists in the Vodafone IT and DNA FI modem firmware and on the tested Vodafone DE modem.

After every lock change the app reads the lock back from the modem and restores the previous selection if it does not match.

### LTE connectivity checks

The service checks the selected LTE data device with IPv4 and IPv6 ping. If all pings fail, it tries TCP port 443 on the same addresses using `curl`. A single successful connection is enough. Receiving at least 64 KiB between checks on the target cell defers automatic release when probes fail. Confirming a test still requires a successful probe.

The default targets are `1.1.1.1`, `2606:4700:4700::1111` and `9.9.9.9`. If your operator filters these addresses, set one to four numeric IP addresses that respond to ping or accept TCP on port 443. For example, to use just the first two targets, add these entries under `config modem 'modem'` in `/etc/config/mf289f_celllock`.

```uci
list probe '1.1.1.1'
list probe '2606:4700:4700::1111'
```

Run `/etc/init.d/mf289f-cell-ui restart` after editing. Remove the entries and restart to restore the defaults.

## Carrier aggregation note

A single-cell lock (`QMI NAS 0x00AF`) suppresses neighbor cell measurement reports (`A3`/`A4`/`A5`) in the B05 modem firmware. Secondary carriers attach reliably when the tower adds them blindly on connection setup, but a carrier dropped later (for example during overnight energy saving) may not return while the router stays continuously in `RRC_CONNECTED`.

- Use **Refresh carriers** (or `mf289f-cell-ui refresh`) to re-request carriers from the tower. Check `refreshMode` in the CLI status first. With a temporary band, `band` briefly toggles that band. If the service cannot verify the band, it cancels the refresh. Without a temporary band, `reconnect` restarts LTE and can take about a minute.
- One missing cell report or failed connectivity check leaves a confirmed temporary band in place. Persistent failures trigger removal after 30 seconds. A confirmed switch to another primary cell triggers immediate removal. Rolling back a trial restores the previous auto-refresh setting.
- When a temporary band is active, you can optionally enable **Automatically refresh dropped carriers** (or `mf289f-cell-ui auto-refresh on`). It only toggles the temporary band during active downloads, with backoff (15 min / 60 min / 2 h, max 4× per day).

## Update

```sh
apk update && apk upgrade luci-app-mf289f-celllock
```

If another feed is unavailable, apk stops. Fix or remove that feed, or run the install command again. It updates the app from the feeds that loaded and leaves other packages unchanged.

![LTE cell lock in LuCI with simulated carriers](assets/panel-en.png)
