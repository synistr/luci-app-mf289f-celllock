# LTE cell lock for the ZTE MF289F

[Deutsch](README.de.md) · [Latest release](https://github.com/synistr/luci-app-mf289f-celllock/releases/latest) · [Build and test](BUILD.md)

Choose which LTE cell your MF289F uses as its primary cell. Compare speed and latency before you keep a lock. Other cells can still contribute bandwidth through carrier aggregation.

The app works in LuCI and over SSH. If you close the browser or lose access during a test, the router runs the rollback timer itself.

![LuCI showing four simulated LTE carriers, cell selection and recent events](assets/panel-en.png)

## Compatibility

- **Router** — ZTE MF289F Ver.A(T2), originally Vodafone Germany B08, running OpenWrt 25.12.6 with LuCI and APK.
- **Modem firmware** — `BD_VDFDEMF289F1V1.0.0B05`. Other revisions are read-only.
- **Connection** — [QMI setup](https://github.com/synistr/zte-openwrt-flasher/blob/main/guides/03-wifi-lte-and-post-install.md) with interface `lte` on `/dev/cdc-wdm0`, data interface `wwan0` and AT port `/dev/ttyUSB1` on the same modem.

The status reader and the underlying cell lock were tested on a B05 modem. The complete app workflow, including temporary bands and automatic recovery, has been tested with a simulated modem on OpenWrt.

## Install

1. Connect locally over Ethernet or Wi-Fi. Back up your settings and keep internet access available for dependencies.
2. Copy the **one-line install command** from the [latest release](https://github.com/synistr/luci-app-mf289f-celllock/releases/latest) and run it as root over SSH on the router.
3. Reopen LuCI and go to **Network → LTE cell lock**.

The command verifies the installer and the public key before adding the signed APK feed. APK trusts this key system-wide. Install only if you trust the publisher. Installation alone does not select a new cell.

## Try a cell

**Changing cells interrupts LTE. A lock can survive a modem reboot.** Keep local access until you have checked the connection.

1. Select an active carrier or enter the cell’s EARFCN and PCI. Selecting a carrier only fills in the form.
2. Leave **Temporary band** set to **None** for a first test.
3. Click **Test lock** and confirm the start. The router checks the modem lock, the actual serving cell and internet access.
4. Once the checks pass, choose **Keep this cell** within **30 seconds**. Otherwise the router restores the previous selection. **Restore previous selection** cancels the test sooner.

Use **Unlock** to return to automatic cell selection.

### What does “Temporary band” do?

Suppose you normally exclude B3 because connections are unstable when it becomes the primary cell. You can lock a suitable cell on B1 and temporarily allow B3 to add bandwidth. The saved band selection stays intact. The network decides which secondary carriers to activate.

The menu offers one extra band from those disabled in your saved settings. It disappears when all supported bands are enabled. The B05 profile covers B1, B3, B7, B8, B20, B28, B32 and B38. B32 is downlink only. A primary cell must be on an enabled band with uplink.

The app checks both band masks before making a change. It can reapply its temporary band after a reconnect or reboot once the lock, serving cell and internet access are verified. It withdraws the change on unlock or a clean service stop.

## Automatic recovery

| Situation | What the router does |
| --- | --- |
| The modem responds but has not reached the target cell after 20 seconds | Starts restoring the previous selection |
| The connection is still not ready after 60 seconds | Starts restoring the previous selection |
| Two consecutive checks fail during confirmation, or the 30 seconds expire | Restores the previous selection |
| Internet access fails with a confirmed lock | Releases the lock after 90 seconds without the target cell or 180 seconds without internet |

Test timers start after LTE is brought back up. Reconnecting to the previous cell takes additional time. Monitoring of confirmed locks allows 90 seconds for router startup. A silent modem or a conflicting change by another tool can delay recovery.

The internet check pings `1.1.1.1` and, if needed, `9.9.9.9` over LTE. At least one must respond. ICMP filtering can look like an outage. The check does not test DNS.

**Event log** shows up to 100 events from the last 24 hours in RAM. Rebooting clears the log. A separate recovery record lets the router roll back an interrupted test after restart.

## SSH

LuCI and the terminal use the same service. Start with these read-only commands.

```sh
mf289f-cell-ui status
mf289f-cell-ui events
```

To test a cell, replace the example values with your local EARFCN and PCI. Optionally append `--band N` using a band number offered by LuCI.

```sh
mf289f-cell-ui test 2850 201
```

Check `mf289f-cell-ui status` for the `trial` phase. Run `mf289f-cell-ui confirm` to keep the cell or `mf289f-cell-ui restore` to cancel. Use `mf289f-cell-ui unlock` for automatic selection.

If the older `mf289f-celllock` service is running or enabled, this app is read-only. To take over an existing lock, stop and disable the older service locally, check the saved bands, then test and confirm the same cell.

## Updates and removal

Finish any active test before updating. Use **System → Software** in LuCI or run the following command after installing the feed.

```sh
apk update && apk upgrade luci-app-mf289f-celllock
```

Before removing the app or upgrading the firmware, unlock and verify automatic selection and working LTE. To remove the app, its feed and its public key, run

```sh
apk del luci-app-mf289f-celllock && rm -f /etc/apk/repositories.d/mf289f-celllock.list /etc/apk/keys/mf289f-celllock.pem
```
