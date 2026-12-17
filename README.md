# LTE cell lock for the ZTE MF289F

[Deutsch](README.de.md) · LuCI app for OpenWrt 25.12.6

Choose a primary LTE cell by EARFCN and PCI in **Network → LTE cell lock**. The page shows the current serving cell, the modem’s lock and the active carriers separately. Selecting a carrier fills the form. It takes an explicit test and confirmation to keep a new lock.

![LuCI with simulated carriers and B7 selected for a test](assets/panel-en.png)

## Compatibility

- MF289F Ver.A(T2), originally Vodafone Germany B08, with modem firmware `BD_VDFDEMF289F1V1.0.0B05`.
- Follow the [QMI setup](https://github.com/synistr/zte-openwrt-flasher/blob/main/guides/03-wifi-lte-and-post-install.md) first. The app expects the logical interface `lte` on `/dev/cdc-wdm0` with `wwan0` and `/dev/ttyUSB1` on the same modem.
- The worker checks the board, USB devices, modem revision and QMI list. Other firmware, missing devices and lists containing multiple cells disable changes.
- The app leaves band preferences alone. The network chooses secondary carriers, so locking a cell cannot guarantee 4CA. A secondary carrier may be unavailable as a primary.

The status reader was checked on the actual B05 modem. The new app’s write and recovery paths were tested with a simulated modem on OpenWrt. The underlying QMI cell lock was previously tested separately on hardware.

## Install and test locally

Use a wired LAN or local Wi-Fi connection. **A test interrupts LTE and writes a lock that may survive a modem reboot.** Keep local access until recovery is complete. Back up your settings first.

For a locally built, unsigned APK, verify the package against a trusted checksum before installing. Copy the package to the router and run the following over SSH while LTE can still download dependencies.

```sh
apk update
apk add --allow-untrusted /tmp/luci-app-mf289f-celllock-0.1.0-r2.apk
```

Reopen LuCI. The package starts the `mf289f-cell-ui` service. With no saved trial or managed lock it only reads status.

1. Select an active carrier or enter your own local EARFCN (0–65535) and PCI (0–503). Use the values from your site.
2. Select **Test lock** and review the pair before starting. After bringing LTE back up, the service allows 90 seconds to see the requested serving cell, matching lock readback and an active LTE interface.
3. Check internet access and performance yourself. **Keep this cell** confirms within 120 seconds of reconnection. **Restore previous selection** rolls back immediately. The timer runs on the router even if the browser closes.
4. **Unlock** clears the cell list and restores automatic selection. It does not change the enabled LTE bands.

The service monitors confirmed locks. After 180 seconds without the LTE link or the requested serving cell, it attempts to clear its own lock. It checks interface and radio state. It cannot detect every internet outage. Missing modem responses can delay recovery.

## Recovery and coexistence

An enabled or running `mf289f-celllock` service makes the app read-only. Decide which controller to use while connected locally. Stopping that older service can change the temporary band mask. The app does not import custom band policies. Avoid simultaneous changes from another modem tool.

The worker uses QMI NAS `0x00AF` and reads the list back with `0x00D7`. It journals the previous selection before testing. An interrupted trial triggers recovery on startup. A conflicting lock pauses recovery. Check **System → Startup**, the modem connection and the page status before retrying. Reinstalling the app does not itself clear the modem.

Before removing the app or upgrading the firmware, finish any pending trial, unlock and verify automatic selection and LTE service. Then run `apk del luci-app-mf289f-celllock`. The modem can retain a lock without the app.

## Build and test

In a matching [OpenWrt SDK](https://downloads.openwrt.org/releases/25.12.6/targets/ipq40xx/generic/), prepare the LuCI and packages feeds and copy this directory to `package/luci-app-mf289f-celllock`. Select the app as a module in `make menuconfig`, then run `make package/luci-app-mf289f-celllock/compile V=s`. The package includes English and German.

Run `bash tests/backend.sh` and `node --check htdocs/luci-static/resources/view/network/mf289f-celllock.js` from the app directory. The tests use synthetic cells and temporary storage. They do not require a router.
