# LTE cell lock for the ZTE MF289F

[Deutsch](README.de.md) · LuCI and SSH for OpenWrt 25.12.6

Choose a primary LTE cell by EARFCN and PCI in **Network → LTE cell lock**. Test it before saving. The router restores the previous selection if the connection fails or you leave the test unconfirmed.

![LuCI with simulated LTE carriers and the recent event log](assets/panel-en.png)

## Compatibility

- MF289F Ver.A(T2), originally Vodafone Germany B08, with modem firmware `BD_VDFDEMF289F1V1.0.0B05`.
- Follow the [QMI setup](https://github.com/synistr/zte-openwrt-flasher/blob/main/guides/03-wifi-lte-and-post-install.md) first. Use the logical interface `lte` on `/dev/cdc-wdm0` with `wwan0` and `/dev/ttyUSB1` on the same modem.
- A different modem, missing devices or multiple locked cells disable changes. The existing `mf289f-celllock` service also makes the app read-only while running or enabled.
- The app checks internet access by pinging 1.1.1.1 and, if needed, 9.9.9.9 over `wwan0`. One must respond. ICMP filtering can look like an outage. This check does not verify DNS or application traffic.

The status reader and the underlying cell-lock method have been checked on a B05 modem. This version’s integrated write, temporary band and recovery paths have only been exercised with simulated hardware. Keep local access.

## Install and update

This is a local development build. The public feed is not live. [Build and release instructions](BUILD.md) cover local tests and the release process.

Once published, use the SSH command in the latest release. It verifies the installer and public key, adds the signed package source and installs the app by name. This grants the feed key system-wide APK trust. Only proceed if you trust its publisher. Reopen LuCI after installation.

Finish any active test before an update. Use **System → Software** in LuCI or the following command after installing the feed.

```sh
apk update && apk upgrade luci-app-mf289f-celllock
```

The installer also migrates a locally installed APK to the feed. Updates restart an enabled worker. No scheduled upgrade is installed.

## Test a cell

**A cell change interrupts LTE and can survive a modem reboot.** Use Ethernet or local Wi-Fi. Back up your settings first. Keep the router powered on during recovery.

1. Select a carrier or enter your local EARFCN (0–65535) and PCI (0–503). Choosing a carrier only fills the form.
2. Leave **Temporary band** set to **None** or choose one extra band. The menu lists supported bands excluded by your saved mask. It stays hidden if none are missing. The active and saved masks must match unless the app owns the temporary difference. Your stored band selection stays intact. The network chooses secondary carriers, so this cannot guarantee 4CA.
3. Choose **Test lock**. After bringing LTE back up, the router checks the requested cell, modem lock and internet access. It starts rollback if a responding modem still lacks the target cell at 20 seconds, or the connection is not ready at 60 seconds. Modem operations and reconnecting to the previous cell take additional time.
4. Once the checks pass, choose **Keep this cell** within **30 seconds**. Two consecutive failed checks during confirmation also trigger rollback. Use **Restore previous selection** to cancel sooner. Closing the browser does not stop recovery.
5. **Unlock** restores automatic cell selection. The app only withdraws its own temporary band change.

To take over a lock from the old service, stop and disable that service locally first. Verify the saved bands and current lock. Select the same cell, choose the desired band option, test and confirm. This path avoids cycling LTE. The app does not import the old service’s configuration or notifications.

The B05 band list includes B1, B3, B7, B8, B20, B28, B32 and B38. The worker uses [standard LTE EARFCN ranges](https://www.etsi.org/deliver/etsi_TS/136100_136199/136101/18.12.00_60/ts_136101v181200p.pdf#page=195). B32 is downlink only. A band excluded by the saved mask cannot serve as the primary. A listed band may be unavailable at your site.

## Supervision and recovery

The worker checks a managed lock every 15 seconds, more often while the page is open. It reapplies the extra band only after matching the modem lock, the serving cell, the saved mask and internet access. It withdraws the temporary change on loss of these conditions, unlock or a clean service stop. A changed third-party band mask is left alone.

After the first 90 seconds of router uptime, a responsive modem without internet triggers emergency release after 90 seconds without the selected cell or 180 seconds without internet. A missing modem response can delay recovery. The worker rechecks the lock before writing and does not reassert externally changed locks. During recovery a conflicting selection pauses changes.

The event log keeps up to 100 events for 24 hours in RAM and clears on reboot. The small persistent recovery record stores the cell selection and band policy at transitions. A restart during a test triggers rollback.

Use the same worker from SSH. Replace the example numbers with a local cell. Optionally append `--band N` to the test command. Use a band number offered by the form.

```sh
mf289f-cell-ui status
mf289f-cell-ui events
mf289f-cell-ui test 2850 201
```

Check `status` for `phase: trial`, then use `mf289f-cell-ui confirm` or `mf289f-cell-ui restore`. A queued request still needs modem verification. Run `mf289f-cell-ui unlock` to return to automatic selection.

## Removal

Before uninstalling or upgrading the firmware, finish the test, unlock and verify automatic selection and working LTE. A modem lock can outlive the app. Remove only this app and its dedicated feed files.

```sh
apk del luci-app-mf289f-celllock && rm -f /etc/apk/repositories.d/mf289f-celllock.list /etc/apk/keys/mf289f-celllock.pem
```
