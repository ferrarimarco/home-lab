# Host power evaluation

This guide records how we measure the power consumption of the home lab hosts
and the numbers we measured, so that a new evaluation starts from them instead
of re-measuring. The generic method (instrument choice, attribution, levers,
experiment discipline) is not repeated here; what stays open per host is in the
[Ideas](../../architecture/README.md#ideas) of the specs todo list.

## Instrument

The studio smart plugs report power to Home Assistant, which Prometheus on
raspberrypi2 scrapes every 30 seconds (job `home_assistant`, metric
`homeassistant_sensor_power_w`). pve2 has a plug of its own since 2026-11-29,
`sensor.presa_pve2_power` (a SONOFF S60ZBTPF), which reports hundredths of a
watt: pve2 figures from that date are direct readings. It sits behind the studio
plug that fed pve2 until then, `sensor.presa_studio_home_lab_2_power`, which
resolves 1 W and still counts pve2 together with other devices: every earlier
pve2 figure is a difference against that plug's "pve2 off" baseline, and the two
plugs read together give the draw of the other devices. The Zigbee plugs reach
Home Assistant through Zigbee2MQTT on raspberrypi2, so the instrument is
unavailable while that host is down (the 2026-10-06 stall took every plug series
offline for 25 minutes).

The pve2 plug also switches its outlet (`switch.presa_pve2`): switching it off
cuts the power of a running host, so power control stays with the BMC. Its
power-on behavior is set to `on`, so the outlet is live again after a power
outage.

Query it over SSH on raspberrypi2 (the Prometheus port is host-local). The
median over a window is the figure to compare; the quartiles show the noise:

```shell
P='homeassistant_sensor_power_w{entity="sensor.presa_pve2_power"}'
ssh pi@raspberrypi2.edge.lab.ferrari.how \
  curl -sf --get http://localhost:9090/api/v1/query \
  --data-urlencode "query=quantile_over_time(0.5, ${P}[15m])"
```

For a window in the past, append the `@ <unix timestamp>` modifier to the range
selector. To see the per-sample series around a transition (a boot, a shutdown,
a tunable change), use `query_range` with `step=30`. Prometheus retains 60 days,
so past power-on and power-off windows of a host give independent on/off pairs
without a new experiment.

Before comparing two windows, confirm that the host is idle in both (no
diagnostics running on it, same guests running) and use at least 10 minutes per
window, 20 samples. A change smaller than 1 W is within the noise of either
plug: the quartiles of the pve2 plug span 0.6 W with the host idle.

## Software readings

- CPU package and DRAM: `/sys/class/powercap/intel-rapl:0/energy_uj` and
  `intel-rapl:0:0/energy_uj`, differenced over 10 seconds.
- C-state residency and tunables: `powertop --time=20 --csv=<file>` (never
  `powertop --auto-tune`).
- BMC sensors on hosts with a BMC, in-band after the bootstrap role installed
  the IPMI tooling (`has_bmc` host flag): `ipmitool sdr type Fan`,
  `ipmitool sdr type Temperature`, `ipmitool raw 0x30 0x45 0x00` for the
  Supermicro fan mode (0 standard, 1 full, 2 optimal, 4 heavy IO), and
  `ipmitool dcmi power reading`, which reads 0 W when the PSU has no PMBus. The
  [hardware operations guide](./hardware.md) covers the BMC's LAN access and fan
  thresholds.

## pve2

Supermicro X10SRL-F (BIOS 3.4, BMC firmware 3.93), Xeon E5-2683 v4 (16 cores), 8
x 16 GB DDR4-2133 RDIMM running at 1866 MT/s, Crucial P310 NVMe boot disk,
Seagate ST4000VN006 data disk, Samsung HD103SJ and OCZ Vertex 3 scratch drives,
two on-board i210 NICs, OCZ ModXStream Pro 600 W PSU (2008-era 80 Plus, no
PMBus).

The firmware and operating system tuning is complete (decided on 2026-11-13):
the host idles at about 46 W at the wall (read on its own plug on 2026-11-29; 44
W by difference on 2026-10-22), the two scratch drives stay until they fail, and
the PSU replacement is an option for later. The host was powered on again on
2026-11-16, when its configuration was brought up to date, was off from
2026-11-27 to 2026-11-29, and was powered on again that day. Whether its
workloads warrant running it around the clock (about 37 EUR per year more than
leaving it off and plugged in) or waking it on demand is undecided, a question
parked in the [Ideas](../../architecture/README.md#ideas) of the specs todo
list.

The disks never spin down, by policy: the platters keep spinning to avoid the
wear of start and stop cycles, so HDD standby timers (`hdparm -y`/`-S`,
ZFS-triggered standby) are out of scope on this host. Power tuning is limited to
the levers that do not stop the disks: SATA link power management, PCIe ASPM,
runtime power management, the CPU governor, and sysctls.

### Baseline and attribution

Measured between 2026-08-25 and 2026-10-05 with only the nas-pve2 guest running:

| State                                                       | Plug reading | pve2 share   |
| ----------------------------------------------------------- | ------------ | ------------ |
| pve2 unplugged (20-hour window)                             | 20-21 W      | 0 W          |
| pve2 off, plugged in                                        | 25 W         | 4-5 W        |
| pve2 off, plugged in, USB disk on the plug since 2026-10-10 | 30-31 W      | 4-5 W        |
| pve2 on, idle                                               | 67-71 W      | ~45 W        |
| pve2 off, plugged in, read on its own plug on 2026-11-29    | 33-34 W      | 3.4 W        |
| pve2 on, idle, read on its own plug on 2026-11-29           | 77 W         | 46 W         |
| pve2 booting (peak)                                         | 110-119 W    |              |
| pve2 shutting down (peak)                                   | ~77 W        |              |
| RAPL package, idle                                          |              | 7.6 W        |
| RAPL DRAM, idle                                             |              | 3.5 W        |
| Package C6 residency, cores in C6                           |              | 88%, 99.8%   |
| BMC fans (mode Optimal)                                     |              | 300-1100 RPM |

A self-powered USB disk connected on 2026-10-10 shares the plug and draws the 6
W difference (daily medians: 24 W through 2026-10-09, 35 W on the day of the
change, 31 W until 2026-10-18, 30 W from 2026-10-19 to 2026-10-22, with pve2 off
the whole time since 2026-10-06), so every pve2 figure measured after that date
is a difference against 30-31 W, not 25 W.

The standby figure is the PSU standby rail plus the BMC. At 0.099 EUR/kWh and
the figures read on the host's own plug, the idle host costs about 40 EUR per
year around the clock and about 3 EUR per year while off but plugged in.

The CPU side is at its platform floor: a Broadwell-EP server platform stops at
package C6 (the BIOS limit is already C6 retention), so the remaining ~34 W of
non-CPU draw is the board, the BMC, the eight registered DIMMs, the drives, and
the PSU losses. Datasheet expectations for the drives: ~6 W for the HD103SJ, ~4
W for the ST4000VN006, ~1 W for the Vertex 3, under 1 W for the NVMe in APST.
The PSU runs at ~7% load, where a unit of that generation is expected to lose a
quarter or more of the input power; the 80 Plus figures only cover 20% load and
above.

Attribution of the 44 W measured at the wall on 2026-10-22, estimated on
2026-11-13 from the readings above and datasheet expectations. The PSU has no
PMBus, so no DC reading exists: only the rows marked as measured are readings.

| Component                                       | DC draw   | Source                                                                |
| ----------------------------------------------- | --------- | --------------------------------------------------------------------- |
| CPU, 88% of the time in package C6              | 7.6 W     | Measured (RAPL package)                                               |
| Memory, 8 x 16 GB RDIMM at 1866 MT/s            | 3.5-4.5 W | 3.5 W measured (RAPL DRAM), the register chips expected               |
| CPU and memory voltage regulator losses         | 1.5-2 W   | Expected                                                              |
| Four drives, spinning                           | ~11.5 W   | Datasheet idle figures                                                |
| Board: chipset, BMC, one active NIC, fans       | 9.5-11 W  | BMC and standby rail measured at 4-5 W at the wall; the rest expected |
| Total DC load                                   | 33-35 W   | Sum of the rows above                                                 |
| PSU losses at about 6% load (75-78% efficiency) | 9-11 W    | Difference to the wall reading                                        |

### Levers

In order of expected gain, with status as of 2026-11-13:

| Lever                                         | Expected gain           | Status                                                                  |
| --------------------------------------------- | ----------------------- | ----------------------------------------------------------------------- |
| PSU replacement (450-550 W Platinum/Titanium) | 5-8 W                   | Deferred: an option for later (decision 2026-11-13)                     |
| Scratch drives removal                        | ~7 W DC                 | Rejected: the drives stay until they fail (decision 2026-11-13)         |
| BIOS changes (see below)                      | under 1 W (applied set) | Applied 2026-10-06 via SUM; memory frequency deferred                   |
| SATA link power management                    | 1-3 W                   | Active since the BIOS change (kernel default `min_power_with_partial`)  |
| PCIe ASPM `powersave`                         | under 1 W               | Measured within noise; not persisted                                    |
| PCI runtime PM `auto`                         | under 1 W               | Measured within noise; not persisted                                    |
| BMC fan mode                                  | none                    | Already Optimal, fans at 300-1100 RPM                                   |
| CPU governor (`schedutil`)                    | under 1 W idle          | Deferred until the workload is defined; benefit is under sustained load |
| HDD spin-down                                 | excluded                | Policy: the platters keep spinning                                      |

The baseline measured after the BIOS changes is about 44 W (2026-10-22), where
the projection made before them was 38-42 W. With the scratch drives kept and a
DC load of 33-35 W, a PSU replacement is expected to land at 36-40 W, not at the
30-33 W projected earlier. The runtime tunables alone do not justify a
configuration management role: their combined gain is 1-2 W, under 2 EUR per
year.

### Runtime experiments

| Date       | Change                                                                                                                       | Before (median)                                                                                           | After (median)                                                                                                      | Result                                                                                                                                                                                                                                                       |
| ---------- | ---------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 2026-10-04 | PCIe ASPM policy `default` to `powersave`                                                                                    | 68 W, 1.6 h                                                                                               | 68 W, 3.3 h                                                                                                         | Within noise, no errors                                                                                                                                                                                                                                      |
| 2026-10-05 | PCIe ASPM `powersave` again after a boot                                                                                     | 69 W                                                                                                      | 68-73 W (shared plug)                                                                                               | Within noise, no errors                                                                                                                                                                                                                                      |
| 2026-10-05 | PCI runtime PM `auto` on 99 devices                                                                                          | 69 W                                                                                                      | 68 W                                                                                                                | 80 devices suspended, no errors                                                                                                                                                                                                                              |
| 2026-10-05 | SATA `med_power_with_dipm` on host0                                                                                          | 69 W                                                                                                      | not applied                                                                                                         | Kernel refused: `Operation not supported`                                                                                                                                                                                                                    |
| 2026-10-06 | BIOS: sSATA ALPM on, hot-plug off, six-port SATA controller, audio, serial port 1 off; links now `min_power_with_partial`    | 68-70 W (1 h before)                                                                                      | 69 W, 1 h (p25 67, p75 71)                                                                                          | Within noise, at most 1-2 W; no errors                                                                                                                                                                                                                       |
| 2026-10-06 | Sequential read pass, 4 GiB per drive, under link PM                                                                         | n/a                                                                                                       | n/a                                                                                                                 | 140/210/539 MB/s, no link events, no new CRC errors                                                                                                                                                                                                          |
| 2026-10-10 | A self-powered USB disk connected to the shared plug (pve2 off since 2026-10-06)                                             | 24 W (daily median)                                                                                       | 30-31 W (p25-p75 over 12 days)                                                                                      | The plug baseline for an off pve2 is 30-31 W from this date                                                                                                                                                                                                  |
| 2026-10-22 | pve2 powered on after 16 days off (reference read at 12:54 UTC, before the power-on)                                         | 30 W (median 24 h, p25 30, p75 31, min 27, max 45)                                                        | 74 W (median 30 min, one hour after boot; p25 73, p75 77; 5-minute medians 72-77 W from 13:10)                      | pve2 share about 44 W against the 30 W baseline, matching the idle figure; boot peak 135 W on the plug (13:04), 73 W two minutes after SSH answered                                                                                                          |
| 2026-11-16 | pve2 powered on after 25 days off, then upgraded to kernel 7.0.14 and Proxmox VE 9.2, with the IOMMU options and two reboots | 31 W (median 30 min, p25 30, p75 33)                                                                      | 80 W (median 10 min, 23 minutes after the last boot; p25 75, p75 80, min 75, max 81)                                | pve2 share about 49 W against the 31 W baseline, 5 W above the 2026-10-22 figure and not attributed: RAPL reads 8.1 W package and 3.9 W DRAM, close to the baseline, and other devices share the plug; read a day-long window before concluding              |
| 2026-11-29 | pve2 on its own plug from this date, and powered on after two days off (kernel 7.0.14, Proxmox VE 9.3)                       | 3.4 W (9 samples over 4.5 minutes, 3.34 to 3.64 W; the host started before the 20 samples a window needs) | 46.1 W (median 12 min, 24 samples, from 8 minutes after boot; p25 46.0, p75 46.6, min 45.5, max 57.7 in one sample) | Direct reading, between the 44 W of 2026-10-22 and the 49 W of 2026-11-16, both differences; the studio plug read 77 W in the same window, 31 W above; RAPL reads 7.9 W package and 3.6 W DRAM; boot peak 100 W on its own plug and 136 W on the studio plug |

The ASPM change enabled L0s and L1 on both i210 links and L1 on their root ports
(the NVMe already ran L1). Runtime PM suspended the uncore stubs, idle bridges,
the EHCI controllers, the management engine interfaces, and the link-down NIC;
devices wake on use. Runtime writes do not survive a reboot and nothing persists
them. When a runtime change can cut remote access, arm a self-reverting timer
first (`systemd-run --on-active=20min` writing the previous value) and cancel it
only after the window is clean; the BMC is the fallback.

The studio plug occasionally reports 0 W for a minute or two while the host runs
(2026-10-05, three samples), with the other plugs and the Home Assistant scrape
unaffected: a sensor artifact. Compare medians, not means or minimums.

### SATA link power management is blocked by the firmware

The kernel (6.17.2-pve) refuses any policy other than `max_performance` on all
ten ports, for two reasons verified against the kernel source at that version:

- Every port carries the firmware's hot-plug-capable bit (`ahci_port_cmd` bit 18
  set in sysfs; the boot log tags the ports `ext`). The AHCI driver treats such
  ports as external and disables link power management on them
  (`ahci_update_initial_lpm_policy` in `drivers/ata/ahci.c`), because the AHCI
  specification documents an incompatibility between link power management and
  hot-plug removal detection.
- Both controllers report the aggressive link power management capability as
  absent (`ahci_host_caps` bit 26 clear: `0xc330ff43` for the sSATA controller
  at `00:11.4`, `0xc330ff45` for the six-port controller at `00:1f.2`), which
  disables host-initiated power management. Partial and slumber are supported,
  so device-initiated management (DIPM) works once a port is no longer treated
  as external, and all three drives advertise DIPM.

The fix is in the BIOS (hot-plug off on the used ports, aggressive link power
management on). The kernel parameter `ahci.mask_port_ext=<mask>` ignores the
hot-plug bit without a BIOS change, but leaves the capability bit alone.

The BIOS change of 2026-10-06 cleared both: after the reboot the sSATA
controller reports `ahci_host_caps` `0xc730ff43` (SALP set), the three used
ports no longer carry the hot-plug bit, and the kernel applied its default
policy `min_power_with_partial` to all three links at boot, with the links up at
full speed, no errors, and the drives active (not in standby: link power
management acts on the SATA link, not on the spindle). A 4 GiB sequential read
per drive after idle gaps (direct I/O) ran at 140, 210, and 539 MB/s with no
link events and no new `UDMA_CRC_Error_Count`; a scrub only reads allocated
blocks, so it becomes a meaningful test once the pools hold data. No multi-day
soak is planned (decision 2026-11-13): the monthly scrub of
`/etc/cron.d/zfsutils-linux` exercises the links whenever the host is on, and an
alert on the CRC counters is a
[Monitoring and alerting](../../architecture/README.md#monitoring-and-alerting)
todo item. The counters read 153 (HD103SJ) and 51 (ST4000VN006) on 2026-11-16,
the lifetime totals to compare a later reading against.

### BIOS settings

The export below was taken with Supermicro Update Manager, following the
[BIOS configuration procedure](./hardware.md#bios-configuration-with-sum) in the
hardware operations guide. The changes applied on 2026-10-06 are the declared
BIOS state, committed as
[`config/bios/pve2/bios-changes.cfg`](https://github.com/ferrarimarco/home-lab/blob/master/config/bios/pve2/bios-changes.cfg);
the full export is not committed.

Power-relevant settings exported on 2026-10-05 (`*` marks the BIOS default) and
what was done with them:

| Setting                                  | Current                  | Plan                                     |
| ---------------------------------------- | ------------------------ | ---------------------------------------- |
| Power Technology                         | Energy Efficient `*`     | Keep                                     |
| Package C State Limit                    | C6 (Retention) `*`       | Keep, deepest available                  |
| Energy Performance BIAS                  | Balanced Performance `*` | Deferred with the governor               |
| ASPM Support                             | Auto (default Disabled)  | Keep                                     |
| sSATA Support Aggressive Link Power Mgmt | Disabled `*`             | Enabled (2026-10-06)                     |
| sSATA Port 0-2 Hot Plug                  | Enabled `*`              | Disabled (2026-10-06)                    |
| SATA Controller (six-port, unused)       | Enabled `*`              | Disabled (2026-10-06)                    |
| Memory Frequency                         | Auto `*` (1866 MT/s)     | Deferred until the workload is known     |
| EHCI1, EHCI2                             | Enabled `*`              | Kept: USB 2.0 ports need them            |
| Azalia                                   | Auto `*`                 | Disabled (2026-10-06)                    |
| Serial Port 1                            | Enabled `*`              | Disabled (2026-10-06); port 2 kept (SOL) |
| Restore on AC Power Loss                 | Last State `*`           | Keep for 24/7 duty                       |
