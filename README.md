# LTE cell lock for the ZTE MF289F

Choose your primary LTE cell in LuCI or over SSH while keeping carrier aggregation available.

## Tested on

MF289F Ver.A(T2) with Vodafone DE modem firmware `BD_VDFDEMF289F1V1.0.0B05`, OpenWrt 25.12.6 and a [QMI interface](https://github.com/synistr/zte-openwrt-flasher/blob/main/guides/03-wifi-lte-and-post-install.md) using raw IP or QMAP. The interface can have any name.

For other modem versions, select **Use anyway** in LuCI or run `mf289f-cell-ui allow-firmware` over SSH. Automatic recovery may fail on untested firmware.

## Install

Run as root over SSH. This verifies the installer and adds a signed feed whose key APK trusts system-wide.

```sh
(f=$(mktemp) && trap 'rm -f "$f"' EXIT && wget -O "$f" https://synistr.github.io/luci-app-mf289f-celllock/install.sh && echo "c6ff7ec37d05127030dbc7780f09e995f975cdca617ebacccae964a0f4a561c4  $f" | sha256sum -c - && sh "$f")
```

## Use

**Stay on LAN or local Wi-Fi.** Switching cells interrupts LTE. Automatic recovery was tested with a simulated modem.

1. Open **Network → LTE cell lock** in LuCI.
2. Select a carrier or enter the EARFCN and PCI. Leave **Temporary band** set to **None** for your first test.
3. Click **Test lock**. Once internet access returns, you have **30 seconds** to keep the cell. Otherwise the router restores the previous selection.

Use **Unlock** before uninstalling. A lock can survive a modem reboot.

### Modem connection

The app matches the OpenWrt QMI interface, USB control device, AT port and data link automatically. Keep your existing interface name and network settings. The app needs the MF289F modem in QMI mode. MBIM and ModemManager connections are unsupported.

Open **Modem connection** to see what the app found. If more than one interface matches, select one and click **Save selection**. Leave the AT port on **Automatic** unless you need another port on that modem. Other profiles on the same modem must be idle. If a saved choice disappears, switch back to **Automatic** and save again.

Over SSH, `mf289f-cell-ui status` shows the detected devices, available choices and any reason for pausing. Use `mf289f-cell-ui select wan` to select an interface, `mf289f-cell-ui select wan /dev/ttyUSB7` to also pin a detected AT port, or `mf289f-cell-ui select -` to reset both. These settings only affect the cell lock app.

## Carrier aggregation note

A single-cell lock (`QMI NAS 0x00AF`) suppresses neighbor cell measurement reports (`A3`/`A4`/`A5`) in the B05 modem firmware. Secondary carriers attach reliably when the tower adds them blindly on connection setup, but a carrier dropped later (for example during overnight energy saving) may not return while the router stays continuously in `RRC_CONNECTED`.

- Use **Refresh carriers** (or `mf289f-cell-ui refresh`) to re-request carriers from the tower. When a temporary band is enabled, this toggles the temporary band mask (~1 second interruption, same IP); otherwise it performs a clean LTE reconnect (~1 minute).
- When a temporary band is active, you can optionally enable **Automatically refresh dropped carriers** (or `mf289f-cell-ui auto-refresh on`). It only uses the ~1 second temporary-band toggle during active downloads, with backoff (15 min / 60 min / 2 h, max 4× per day).

## Update

```sh
apk update && apk upgrade luci-app-mf289f-celllock
```

![LTE cell lock in LuCI with simulated carriers](assets/panel-en.png)
