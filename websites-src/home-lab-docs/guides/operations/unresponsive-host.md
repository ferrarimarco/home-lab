# Troubleshoot an unresponsive host

This page holds what the investigation of a host that froze, crashed, stopped
accepting connections, or will not finish booting needs to know about this lab.
The method itself (the timeline, the precursors, the monitoring history, the
health of the recovery boot, the report) is the `troubleshoot-host` agent skill.

## A clock for the death window

A recurring systemd timer bounds the freeze to one of its periods: the first run
missing from the journal of the previous boot. `systemctl list-timers` on the
recovered host prints the timers and their schedules; on raspberrypi2 the
shortest is `asuswrt-chkwan`, every 3 minutes.

## Monitoring history

Prometheus runs on the monitoring replicas, with its API on a port that only the
replica itself reaches, as the [monitoring guide](./monitoring.md#alerting)
describes. Each replica scrapes the other, so the one that stayed up holds the
last scrape of the one that died. Query a range over SSH, with the bounds in
UTC:

```shell
ssh pi@raspberrypi2.edge.lab.ferrari.how \
  'curl -sf --get http://localhost:9090/api/v1/query_range \
    --data-urlencode "query=node_thermal_zone_temp{instance=~\".*raspberrypi2.*\"}" \
    --data-urlencode "start=<start>" --data-urlencode "end=<end>" \
    --data-urlencode step=120'
```

The series for the timeline before a crash are `node_thermal_zone_temp` and
`node_hwmon_temp_celsius` (thermal state), `node_load1`, and
`node_memory_MemAvailable_bytes`. Some metrics arrive through the node exporter
textfile collector: the
[monitoring guide](./monitoring.md#metrics-from-the-textfile-collector) lists
the files and how to tell that the unit producing one is broken.

## Boot stalls in emergency mode

A host that stops answering pings after a reboot, with no SSH, may be stuck at
systemd's emergency prompt rather than dead: an fstab line without `nofail`
whose device never appears (a failed data disk) fails `local-fs.target` after
the device timeout (90 seconds by default), and on Raspberry Pi OS the locked
root account turns the prompt into "cannot open access to console, the root
account is locked". Confirm on an attached display: the console shows the
emergency message, and the systemd messages above it
(`Timed out waiting for device ...`, `Dependency failed for ...`) name the
device. Pressing Enter re-runs the start job and lands back at the prompt while
the device is still missing (observed 2026-10-09), so the console is no way out.

The setup disks role adds `nofail` to every `disks_to_mount` entry except the
root filesystem unless the entry sets `block_boot: true`, as the
[NAS LXC container specification](../../architecture/nas-lxc-container.md#111-zfs-dataset-mount-points-on-the-host)
describes, so the line that stalls belongs to an entry with that flag or to no
entry.

Recovery needs another boot medium: the network-boot rescue for a host the boot
server serves (the Raspberry Pis, as the
[network boot guide](./network-boot.md#start-and-stop-a-rescue) describes),
otherwise a hand-written rescue SD card. Boot it, mount the host's root
filesystem, and edit its `etc/fstab` so the line carries
`nofail,x-systemd.device-timeout=10` or is removed, then boot from the host's
own disk again. Remove `block_boot` from the inventory entry as well, or the
next playbook run renders the line without `nofail` again. Unplug the failed
disk before any of these reboots: a USB disk that keeps resetting stalls the
other disks of its controller, the root disk included.

## Hardware watchdog

The node role renders `RuntimeWatchdogSec` from
`systemd_runtime_watchdog_seconds` where a host sets it in its host variables,
as raspberrypi2 does, so the resilience fix to propose for a host that hung is
that variable. `systemctl show --property RuntimeWatchdogUSec` prints the
timeout in effect.
