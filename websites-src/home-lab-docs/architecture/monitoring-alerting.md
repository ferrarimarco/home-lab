# Design Spec: Monitoring Alerting

## Implementation Status

| Component / Feature                        | Status                | Details                                                                                                                                                                                                                                                                                                                                             |
| :----------------------------------------- | :-------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Alertmanager Service**                   | **Fully Implemented** | `prom/alertmanager` service in the monitoring backend compose template; deployed and healthy on raspberrypi2 (§3).                                                                                                                                                                                                                                  |
| **Alertmanager Configuration**             | **Fully Implemented** | Severity-aware routing, the Telegram receiver, and the `WanDown` inhibition of the WAN-scoped probe alerts; end-to-end delivery verified with a synthetic alert (§4, §5).                                                                                                                                                                           |
| **Notification Message Template**          | **Fully Implemented** | The Telegram message template with its render test, and the fallback receiver of the delivery failure alert (§4.2, §5).                                                                                                                                                                                                                             |
| **Prometheus Alerting Wiring**             | **Fully Implemented** | Rule file loading, the Alertmanager target, and the Alertmanager scrape job; scrape target healthy (§3.2, §7).                                                                                                                                                                                                                                      |
| **Alert Rules: Availability**              | **Fully Implemented** | `InstanceDown` deployed; surfaced real down targets on first evaluation (§6.1).                                                                                                                                                                                                                                                                     |
| **Alert Rules: Node Health**               | **Fully Implemented** | Unexpected reboots, textfile staleness, filesystem space and inodes, missing unit metrics, failed, repeatedly failing, restart-looping and frequently restarting systemd units, clock skew, and memory errors (§6.2); the five node exporters export the restart counts that the restart rules read.                                                |
| **Alert Rules: Temperature**               | **Fully Implemented** | Generic CPU temperature, Coral TPU temperature, and Coral sensor failure (§6.3).                                                                                                                                                                                                                                                                    |
| **Alert Rules: Backups**                   | **Fully Implemented** | Restic backup staleness on the step timestamp every job writes, repository identity, structural and data-read checks, the monthly restore drill, the age of a file that a job watches, and a media manifest that lost more than half of its files (§6.4).                                                                                           |
| **Alert Rules: Blackbox Probes**           | **Fully Implemented** | ICMP, DNS, HTTP, and TCP probe failures, and the aggregate `WanDown` on the WAN-scoped ping targets (§6.5).                                                                                                                                                                                                                                         |
| **Alert Rules: Frigate**                   | **Fully Implemented** | Frigate metrics scrape job plus camera stream, capture rate, and detector latency rules (§6.6).                                                                                                                                                                                                                                                     |
| **Alert Rules: Containers**                | **Fully Implemented** | Restart-loop and OOM-kill detection on the cadvisor metrics (§6.7).                                                                                                                                                                                                                                                                                 |
| **Alert Rules: Syncthing**                 | **Fully Implemented** | Scrape job and rules on both replicas (§6.8).                                                                                                                                                                                                                                                                                                       |
| **Alert Rules: SMART Disk Health**         | **Fully Implemented** | SMART health verdict, sector-growth, and link CRC error rules on the smartmon textfile metrics, and a rule for a disk the collector does not report (§6.9).                                                                                                                                                                                         |
| **Alert Rules: UPS**                       | **Fully Implemented** | On-battery and low-battery rules on the NUT flag-encoded status (§6.10).                                                                                                                                                                                                                                                                            |
| **Alert Rules: NixOS Deployments**         | **Fully Implemented** | comin fetch and deployment failure rules on the nix-comin job (§6.11).                                                                                                                                                                                                                                                                              |
| **Alert Rules: Monitoring Pipeline**       | **Fully Implemented** | Notification delivery, configuration reload, rule evaluation, and Alertmanager cluster health (§6.12).                                                                                                                                                                                                                                              |
| **Alert Rules: ONT**                       | **Fully Implemented** | Missing ONT metrics and the GPON operation state on the ONT exporter textfile (§6.13).                                                                                                                                                                                                                                                              |
| **Alert Rules: Network Boot**              | **Fully Implemented** | A rescue toggle left started for a day, on the boot server's unit states, which its node exporter exports through the systemd collector of the NixOS hosts (§6.14).                                                                                                                                                                                 |
| **Alert Rules: ZFS Pools**                 | **Fully Implemented** | A pool that left the online state, on the node exporter's pool state series, and device and data errors, a stale scrub, and a pool with no finished scrub on record, on the series of the pool status collector that the monitoring role installs on the Proxmox nodes (§6.15); the collector has not read a pool that is resilvering or suspended. |
| **Alert Rules: Router Firmware**           | **Fully Implemented** | The Asus firmware update collector and its two rules (§6.16).                                                                                                                                                                                                                                                                                       |
| **Alert Rules: ZFS Replication**           | **Fully Implemented** | Four rules on the replication series of the pool status collector: a source that stopped taking snapshots, a replica behind, content older than 30 days, and pruning that stopped (§6.17).                                                                                                                                                          |
| **Alert Rules: Secrets Store**             | **Fully Implemented** | The audit device of the secrets store failing, on the server's own metrics, and a stale snapshot and a newest snapshot without the canary, on the series of a collector on pve1; the HTTP probe rule extends to the store's probe job (§6.18); not applied yet.                                                                                     |
| **Restart Policy Migration**               | **Fully Implemented** | All four monitoring backend services run with `restart: unless-stopped`, verified via `docker inspect` after deployment (§8).                                                                                                                                                                                                                       |
| **HA Pair: Prometheus Replicas**           | **Fully Implemented** | Deployed on hl01 and raspberrypi2; cross-scrapes verified up from both replicas, hl01 seeded from the raspberrypi2 TSDB with history queryable (§3.3).                                                                                                                                                                                              |
| **HA Pair: Alertmanager Cluster**          | **Fully Implemented** | Gossip cluster healthy over host networking; silence replication both ways and exactly-once Telegram delivery verified (§3.3).                                                                                                                                                                                                                      |
| **HA Pair: Per-Host Grafana and Blackbox** | **Fully Implemented** | Grafana and the Blackbox exporter run on both replica hosts from identical templates; all backend targets up (§3.3).                                                                                                                                                                                                                                |
| **Alert Rules: Unit Tests**                | **Fully Implemented** | `promtool test rules` cases for all 77 rules under `test/prometheus-rules/`, run in CI from the pinned Prometheus image by the `Test Prometheus rules` workflow (§9).                                                                                                                                                                               |

## 1. Goal

Add alerting to the existing Prometheus-based monitoring stack so that known
failure modes are pushed to the operator instead of waiting to be noticed on a
Grafana dashboard. The design deploys Prometheus Alertmanager next to the
existing Prometheus instance, defines a first catalogue of alert rules covering
the gaps identified during past incidents (thermal events, silent
hardware-watchdog recoveries, stale exporters, backup failures, unreachable
targets), and routes notifications to Telegram.

## 2. Rationale

### 2.1 Why Alertmanager

Prometheus already scrapes every signal the known gaps need; what is missing is
evaluation and delivery. Alertmanager is the Prometheus-native component for
that role: rules are evaluated by Prometheus itself from version-controlled rule
files that live and deploy alongside the scrape configuration, while
Alertmanager owns deduplication, grouping, silencing, and delivery.

Rejected alternatives:

- **Grafana-managed alerts**: rejected because alert definitions would live in
  Grafana's database (or a second provisioning pipeline) instead of the same
  templated configuration that defines scraping, and because delivery would
  depend on the dashboard layer being healthy.
- **Home Assistant automations on Prometheus data**: rejected because Home
  Assistant is itself one of the monitored (and historically flaky) workloads;
  the alerting path must not depend on a monitored service.
- **Uptime Kuma or similar standalone watchers**: rejected for this scope
  because they duplicate checks Prometheus already performs; Uptime Kuma remains
  separately tracked in the specs index as a possible complement for external,
  outside-in checks.

### 2.2 Scope

This spec covers the alerting pipeline and the first rules catalogue. It does
not cover new exporters or new metrics: every rule in §6 evaluates data the
stack already collects.

## 3. Architecture

### 3.1 Deployment Model

Alertmanager runs as an additional service in the monitoring backend Docker
Compose stack, on the same host as Prometheus and Grafana. It is enabled by the
same mechanism as the rest of the stack (the monitoring backend enablement
flag): a host that runs the monitoring backend runs Alertmanager, with no
separate enablement flag. The hosts that enable the flag form the backend
replica set: the stack deploys identically to each of them, and every generated
reference to the backend iterates the replica set instead of assuming a single
instance (§3.3).

Key properties:

- **Pinned image**: the Alertmanager container image is pinned in the
  dependency-updates helper Dockerfile like every other image in the stack, so
  Renovate manages its updates.
- **Persistent state**: Alertmanager stores silences and notification state in a
  dedicated data directory under the monitoring backend runtime data directory,
  so container recreation neither drops active silences nor re-sends
  already-delivered notifications.
- **Host port exposure**: the Alertmanager API and UI are published on host port
  9093, like the Prometheus API on 9090. These ports, together with the
  Alertmanager cluster port 9094, are LAN-reachable between the backend replica
  hosts, which the pair requires for cross-scraping, alert delivery to every
  replica, and cluster gossip (§3.3). Operator access stays over SSH during
  incident investigation, for `amtool` operations, and for managing silences.
- **Restart policy**: `restart: unless-stopped`, together with the rest of the
  stack (§8).

### 3.2 Data Flow

1. Each Prometheus replica loads the identical alerting rules from a dedicated,
   version-controlled rule file rendered by the same configuration mechanism
   that renders `prometheus.yaml`, and evaluates them on its global evaluation
   interval (1 minute).
2. Each replica sends its firing alerts to every Alertmanager replica by host
   FQDN, with the replica-identifying label stripped so the copies deduplicate
   (§3.3).
3. The Alertmanager cluster groups, deduplicates, and routes them to the
   Telegram receiver (§4): one notification per alert, regardless of how many
   replicas fired it.
4. Each Prometheus replica also scrapes every Prometheus and Alertmanager
   instance in the replica set, so a dead or unhealthy backend component
   surfaces as a down target on the surviving replica (§7).

### 3.3 High Availability Pair

The monitoring backend runs as a two-replica pair on hl01 and raspberrypi2. The
replica hosts sit in different failure domains: hl01 is a VM on pve1,
raspberrypi2 is standalone hardware, so a backend that ran only on hl01 would
die together with the pve1 workloads it watches. The pair also lets either host
be taken down for maintenance (notably the planned raspberrypi2 re-image)
without a monitoring blind spot.

- **Prometheus replicas**: both instances scrape the same generated target
  lists, which include every Prometheus and Alertmanager replica by host FQDN;
  the configuration contains no `localhost` or Compose-network self-references.
  Each instance carries a replica-identifying external label
  (`replica: <hostname>`), which is stripped from outgoing alerts through alert
  relabeling so the Alertmanager cluster deduplicates the copies. There is no
  state replication between the replicas: each accumulates its own TSDB, and
  divergence between them is accepted.
- **TSDB seeding**: a replica joining the pair is seeded from a consistent copy
  of an existing replica's TSDB (the snapshot API, or a copy taken while the
  source instance is stopped), so the metrics history collected before the pair
  existed stays queryable from every replica. After seeding, the copies evolve
  independently. The same pattern seeds Grafana's local database (user accounts,
  preferences) from an existing replica, because the Grafana credentials are not
  yet declaratively managed; making them declarative is tracked in the specs
  index.
- **Alertmanager cluster**: the two instances form a gossip cluster over port
  9094 between the replica hosts. The cluster deduplicates notifications and
  replicates silences, so a silence survives the loss of either replica. During
  a network partition between the replicas the deduplication degrades and
  Telegram may briefly receive duplicate notifications: accepted as the cost of
  keeping notification delivery free of a single point of failure.
- **Grafana**: one instance per replica host, provisioned identically from the
  same templates, each using its local Prometheus replica as its datasource.
  Grafana is not in the alerting path, so no cross-host coupling is introduced.
- **Blackbox exporter**: one instance per replica host, giving the probes two
  vantage points; duplicate probe alerts deduplicate in the Alertmanager cluster
  like every other alert.

Rejected alternatives:

- **Primary/standby notification delivery** (only one Alertmanager notifies
  unless the primary is down): rejected because it reintroduces the asymmetry
  and failover logic the pair exists to remove; occasional duplicates during
  partitions are the cheaper failure mode.
- **A global-view layer (Thanos, Mimir, VictoriaMetrics)** merging the replicas
  behind one query endpoint with long-term object storage: rejected as
  operational weight a two-node lab does not need; revisit if long-term
  retention or a merged query view becomes a goal.
- **Remote read between the replicas** to paper over history divergence:
  rejected because it couples the replicas at query time, making each depend on
  the other's availability for historical queries.

## 4. Notification Channel

Notifications are delivered to Telegram through Alertmanager's native Telegram
integration, using a dedicated bot and chat.

Rejected alternatives:

- **Webhook into Home Assistant** (reusing its existing Telegram bot): rejected
  because it makes alert delivery depend on Home Assistant, a monitored service
  with known restart and DNS issues; the alerting path must stay independent of
  the systems it watches.
- **SMTP email**: rejected because the lab has no existing mail infrastructure;
  it would add an external dependency and another credential for a slower
  notification channel.
- **Self-hosted push services (ntfy, Gotify)**: rejected because they add a new
  always-on service to operate, and the managed alternative (Telegram) is
  reliable and already in use in the lab.

### 4.1 Secrets

The bot token and chat identifier are secrets and follow the repository secrets
policy: they are stored as vaulted variables in the untracked group-scoped
Ansible vault (`group_vars/all`) and referenced from the Alertmanager
configuration template:

- `vault_monitoring_backend_alertmanager_telegram_bot_token`
- `vault_monitoring_backend_alertmanager_telegram_chat_id`

The rendered configuration file on the host contains the token, matching the
existing posture of the rendered Prometheus configuration, which embeds the Home
Assistant bearer token.

### 4.2 Message Format

The receiver renders its messages with a template of the node role, which the
stack mounts into the Alertmanager container, instead of the template compiled
into Alertmanager: that one lists every label and annotation of every alert, the
summary last, and ends with a link that names the Prometheus container, since
Prometheus runs without an external URL. A message is HTML, the default parse
mode of the integration:

- The first line holds a marker of the severity, or of a resolved group, and the
  alert name.
- A group of one firing alert shows the summary in bold, the description, the
  labels other than the name and the severity, and the start time in the time
  zone of the `timezone` variable, which the compose template passes to the
  container.
- A group of several alerts lists their summaries, each with its start time, and
  stops at ten: Alertmanager replaces an HTML message longer than the 4096
  characters Telegram accepts with an error text, so a long group would lose its
  content.
- Resolved alerts show their summary only, and the link to the expression is
  left out.

## 5. Routing and Severities

Every rule carries a `severity` label with one of two values:

- **`critical`**: conditions that risk data loss, hardware damage, or an ongoing
  outage (host down, overheating, failed backup integrity check).
- **`warning`**: degradations that need attention but not immediately (stale
  textfiles, aging backups, failing HTTP probes).

Both severities route to the same Telegram chat; the severity changes the
re-notification cadence, so chronic warnings do not drown urgent alerts:

- Grouping: by alert name and instance, with a short group wait (~30 s) and a
  group interval of ~5 minutes.
- Repeat interval: ~4 hours for `critical`, ~24 hours for `warning`.
- Inhibition: `WanDown` (§6.5) silences the `BlackboxProbeFailed` alerts of the
  targets labelled `scope=wan` (the public ping hosts and the DNS records
  outside the root zone), so a WAN outage is one notification instead of one per
  target. `AlertmanagerNotificationsFailing` is left alone: it is the record
  that the outage could not be reported while it lasted.
- Fallback: `AlertmanagerNotificationsFailing` goes to a second receiver of the
  same chat that keeps the template compiled into Alertmanager. A message
  template that fails to render, or whose markup Telegram rejects, fails every
  notification it renders, and the alert that reports the failure must not be
  one of them.

### 5.1 Planned Downtime

Hosts that are deliberately powered off (for example a Proxmox node shut down on
purpose) will fire availability alerts. Planned downtime is handled with
Alertmanager silences (via `amtool` over SSH or the UI), not with configuration
changes.

Rejected alternative: a per-host "intermittent" classification in the inventory
that would route availability alerts for such hosts at lower severity. Rejected
for now as premature complexity in a single-operator lab where creating a
silence is a single command; revisit if planned power cycles become frequent
enough that missing silences produce recurring noise.

## 6. Alert Rules Catalogue

Rules are grouped by theme. Conditions are stated as the contract each rule
implements; thresholds and durations are the initial values and may be tuned
with operational experience.

### 6.1 Availability

| Alert          | Severity | Condition | Duration | Rationale                                                                                     |
| :------------- | :------- | :-------- | :------- | :-------------------------------------------------------------------------------------------- |
| `InstanceDown` | critical | `up == 0` | 10 min   | An exporter or host stopped answering scrapes; covers unreachable targets and dead exporters. |

### 6.2 Node Health

| Alert                             | Severity | Condition                                                                                                                                                        | Duration | Rationale                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| :-------------------------------- | :------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `UnexpectedReboot`                | warning  | `max_over_time(node_boot_time_seconds[1h]) - min_over_time(node_boot_time_seconds[1h]) > 10`                                                                     | —        | Reboots (including hardware-watchdog recoveries) are noticed instead of silently absorbed. The boot time derives from the wall clock, so an NTP correction moves it by a second (raspberrypi2 paged for an hour on 2026-10-12 without rebooting); a reboot moves it by the previous uptime, so only a spread over ten seconds counts, and a crash loop shorter than that is `InstanceDown` territory.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| `AptUpdateStale`                  | warning  | `time() - apt_package_cache_timestamp_seconds > 2 * 86400 and on (instance) time() - node_boot_time_seconds > 13 * 3600`                                         | —        | The apt collector reports the time of the last successful `apt-get update` (the roles deploy an apt hook that touches the success stamp, and the current `apt_info.py` reads it; older versions reported the last attempt). Two missed daily runs mean a dead source or a stopped job. The rule waits for thirteen hours of uptime, since a host that was off for days reports old lists at its first scrape and its daily job, whose timer has a random delay of up to twelve hours, has not run yet (pve2 fired at every power-on until 2026-11-26). A host that is on for less is not covered: only the OS package upgrade run, which a person starts, refreshes its lists and fails on a dead source. A reboot resolves a firing alert, which fires again thirteen hours later while the source stays dead; the Coral repository outage of 2026-09-29 went unnoticed for two weeks without this.                                                                                                                                                                                                                                                                                                                                                                                             |
| `AptMetricsMissing`               | warning  | `node_os_info{id="debian"} unless on (instance) apt_package_cache_timestamp_seconds`                                                                             | 1 h      | A Debian host without apt metrics: the collector is not deployed (hl01 was never converged with the stack until 2026-10-12) or its timer stopped.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `AptUpgradesPending`              | warning  | `apt_upgrades_pending > 0`                                                                                                                                       | 14 d     | Upgrades pending for two weeks from one origin that unattended-upgrades does not clear: the Proxmox origin on the Proxmox nodes (pve-manager, the kernel, ZFS), which upgrade it by hand with `apt full-upgrade`, a repository the node role's origin patterns do not cover, or an upgrade the tool holds back. The patterns add the release's updates and backports suites, and the Docker, Tailscale, and Raspberry Pi repositories of the hosts that enable them, to the tool's Debian defaults (2026-11-20; before, those origins waited for this alert). A nudge to read the release notes and upgrade on purpose, not an automatic upgrade.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `RebootRequired`                  | warning  | `node_reboot_required == 1`                                                                                                                                      | 7 d      | A host has carried packages that need a reboot (a kernel, libc, systemd) for a week; unattended-upgrades installs them and never reboots. The flag is written by the kernel hook the unattended-upgrades package installs (Proxmox kernels run it too) and by dbus, so a Proxmox node sets it from its first full node run on (pve1 on 2026-11-10). A nudge to schedule the reboot; the flag clears within the apt collector's ten-minute interval afterwards.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `NodeTextfileStale`               | warning  | `time() - node_textfile_mtime_seconds{file!~".*\\.static\\.prom"} > 26 * 3600`                                                                                   | —        | A textfile collector stopped updating. 26 h covers the slowest producer (the daily apt job); per-collector tuning is future work. Files named `*.static.prom` are rendered by Ansible with no producer timer and are exempt.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `NodeFilesystemSpaceLow`          | warning  | `node_filesystem_avail_bytes / node_filesystem_size_bytes < 0.15` (tmpfs and ramfs excluded)                                                                     | 30 min   | Early signal that a filesystem is filling up, with time to react; motivated by the September 2026 incident where the hl01 root filesystem silently reached 99%.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| `NodeFilesystemSpaceCritical`     | critical | `node_filesystem_avail_bytes / node_filesystem_size_bytes < 0.05` (tmpfs and ramfs excluded)                                                                     | 10 min   | Services writing to the filesystem are about to fail; pages before workloads (databases, recordings) start erroring.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| `NodeFilesystemInodesLow`         | warning  | `node_filesystem_files_free / node_filesystem_files < 0.10` (tmpfs and ramfs excluded)                                                                           | 30 min   | Inode exhaustion fails writes even with free space left; symmetric with the space rules.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| `ExpectedMountMissing`            | critical | `node_mount_expected == 1 unless on (instance, mountpoint) node_filesystem_size_bytes`                                                                           | 10 min   | A mount the host's inventory declares (`disks_to_mount`, rendered into `expected-mounts.static.prom`) is not mounted. Mounts carry `nofail`, so a dead disk or a dropped share leaves a bare directory that every consumer keeps writing into on the root disk: the media share on hl01, a backup share.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| `MountRetryTimerMissing`          | warning  | `count by (instance) (node_mount_expected) unless on (instance) node_systemd_timer_last_trigger_seconds{name="mount-retry.timer"}`                               | 1 h      | A host that declares mounts exports no last trigger time for `mount-retry.timer`, the `setup_disks` role's timer that mounts a share again after a boot with its server down ([NAS LXC Container](./nas-lxc-container.md), §10.3): the timer is not deployed or the systemd collector dropped it.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `MountRetryTimerStale`            | warning  | `time() - node_systemd_timer_last_trigger_seconds{name="mount-retry.timer"} > 15 * 60`                                                                           | 5 min    | The timer runs every five minutes and has not run for 15; the last trigger reads zero between a boot and the first run, which the hold absorbs.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| `NodeSystemdMetricsMissing`       | warning  | `up{job="node_exporter"} == 1 unless on (instance) (count by (instance) (node_systemd_unit_state) and count by (instance) (node_systemd_service_restart_total))` | 1 h      | The four unit rules below read series only the systemd collector exports, the restart counts only with its restart metrics enabled (`--collector.systemd.enable-restarts-metrics`, which the Nix `monitoring` role, the monitoring compose template, and the Ansible monitoring role for the packaged exporter of the Proxmox nodes each set), so an instance without either is invisible to some of them: hl02's exporter ran without the collector when this rule was written, and its units raised nothing. It also fires when the collector is enabled but cannot reach the system bus. On the `AptMetricsMissing` pattern.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| `SystemdUnitFailed`               | warning  | `node_systemd_unit_state{state="failed"} == 1`                                                                                                                   | 15 min   | A failed unit sits between a dead host (`InstanceDown`) and service-specific rules; the fleet starts from zero failed units (openipmi cleared 2026-10-04).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| `SystemdUnitFailingRepeatedly`    | warning  | `changes(node_systemd_unit_state{state="failed"}[2h]) >= 4`                                                                                                      | 15 min   | A unit its timer restarts after each failure alternates between failed and active, so a plain hold on the failed state rarely elapses (the WAN check failed every three minutes for a day on 2026-11-08 with `SystemdUnitFailed` silent); two failed and recovered cycles within two hours are the signal. A unit failing on every run can trip this rule and `SystemdUnitFailed` both.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `SystemdUnitRestartLooping`       | warning  | `avg_over_time(node_systemd_unit_state{state="activating", type!="oneshot", name!~"user@.*"}[30m]) > 0.5`                                                        | 15 min   | A unit with `Restart=` never settles in `failed`: it sits in `activating` between attempts and runs briefly in between (the ONT exporter was `activating` for 93 percent of the week before 2026-11-04 and `failed` for none of it, so its seven-month restart loop raised nothing). A state sampled at one instant resets a plain hold, so the rule averages over a window. The user managers sit in `activating` for the length of a login on the Debian 11 and Proxmox hosts, and a oneshot unit for its whole run (the backup jobs run for hours): both are excluded.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| `SystemdUnitRestartingFrequently` | warning  | `changes(node_systemd_service_restart_total[1h]) > 3 and changes(node_systemd_service_restart_total[10m]) > 0`                                                   | 15 min   | A unit whose process runs for a while before each exit reads `active` at nearly every scrape, so the rules above see nothing: the serial getty of both VMs, on a console the VMs had no serial port for, restarted every ten seconds through 2026-11-26 and 2026-11-27, `activating` in 1.2 percent of the samples on hl01 and in none on hl02. The count of the restarts a unit's `Restart=` policy made shows such a loop. The rule counts the scrapes that saw the count move: the threshold is exact that way (`increase` extrapolates three restarts to slightly more than three), and restarts between two scrapes count once, as does the reset of a reboot. The second clause asks for a move in the past ten minutes through the whole hold: a unit that restarts every minute while a dependency is away (the exporters with `RestartSec=60`) raises nothing through an outage shorter than about nine minutes, and the alert clears ten minutes after the restarts stop, where the count of the hour alone kept it on for up to an hour more. A loop that restarts at least every nine minutes raises it and one paced at eleven minutes or slower does not; around ten minutes it depends on where the restarts fall between the scrapes, and the alert can fire and clear in turns. |
| `NodeClockSkewed`                 | warning  | `abs(node_timex_offset_seconds) > 0.05`                                                                                                                          | 15 min   | A skewed clock breaks TLS validation and metric ordering; 50 ms is far above the NTP steady state (all hosts within 10 ms when introduced).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `EdacUncorrectableErrors`         | critical | `increase(node_edac_uncorrectable_errors_total[1h]) > 0`                                                                                                         | —        | Uncorrectable memory errors mean a failing module and possible data corruption; only hosts exposing EDAC (pve1) produce the metric.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |

### 6.3 Temperature

| Alert                     | Severity | Condition                            | Duration | Rationale                                                                                                   |
| :------------------------ | :------- | :----------------------------------- | :------- | :---------------------------------------------------------------------------------------------------------- |
| `HostHighCpuTemperature`  | critical | `node_hwmon_temp_celsius > 85`       | 5 min    | Generic across all scraped hosts, so new hosts are covered automatically; threshold from the pve1 incident. |
| `CoralTpuHighTemperature` | critical | `coral_pci_temperature_celsius > 90` | 5 min    | Coral TPU threshold identified during the August 2026 thermal incident.                                     |
| `CoralTpuSensorFailure`   | warning  | `coral_pci_temperature_celsius < 0`  | 15 min   | The exporter reports `-1` on failed sysfs reads, and a hung device reports implausible negative values.     |

### 6.4 Backups

| Alert                       | Severity | Condition                                                                                                                                                    | Duration | Rationale                                                                                                                                                                                                                                                                                                                                                                                             |
| :-------------------------- | :------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------- | :------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ResticExporterDown`        | warning  | `up{job="restic"} == 0`                                                                                                                                      | 30 min   | The backup rules below are expressions over the exporter's series: while the exporter is down, a stale or misplaced backup raises nothing else (raspberrypi2 backed up to its own root disk unnoticed, 2026-10-10).                                                                                                                                                                                   |
| `ResticMetricsMissing`      | warning  | `up{job="restic"} == 1 unless on (instance) restic_backup_timestamp`                                                                                         | 30 min   | The exporter answers scrapes but exposes no snapshot series: the repository held no snapshot at its last collection, which the exporter repeats only every 12 hours. Expected on a new repository until its first backup and a restart of the exporter; elsewhere the repository lost its snapshots or is not the one the job writes.                                                                 |
| `ExpectedBackupMissing`     | warning  | `max by (host, backup_job) (backup_expected == 1) unless on (host, backup_job) label_replace(restic_repository_id, "host", "$1", "instance", "(.*):[0-9]+")` | 1 h      | A host the inventory expects to run a restic job (`expected_backup_jobs`, or the jobs it configures) has no job by that name reporting a run: not configured, or never completed. Fires for a Proxmox node's `restic-backup-nas-state` until the node job is applied there.                                                                                                                           |
| `ResticRepositoryChanged`   | critical | `count by (instance, backup_job) (count_over_time(restic_repository_id[3d])) > 1`                                                                            | —        | The job wrote more than one repository identity (from `restic cat config`, exported by the job to a textfile) in three days: it was pointed at another repository or a new one was initialized under its path. The entrypoint refuses implicit initialization, so this is the observed check behind that guard.                                                                                       |
| `ResticBackupStale`         | warning  | `time() - restic_job_step_last_success_timestamp_seconds{step="backup"} > 2 * 86400`                                                                         | —        | No completed backup step for two days, from the timestamp every job writes after `restic backup`, on every host that declares a job: early signal before it becomes a real gap.                                                                                                                                                                                                                       |
| `ResticBackupMissing`       | critical | `time() - restic_job_step_last_success_timestamp_seconds{step="backup"} > 4 * 86400`                                                                         | —        | No completed backup step for four days: standing data-loss exposure.                                                                                                                                                                                                                                                                                                                                  |
| `ResticRestoreDrillStale`   | warning  | `time() - restic_job_step_last_success_timestamp_seconds{step="restore-drill"} > 40 * 86400`                                                                 | —        | The monthly drill restores one bounded subtree of the latest snapshot into a scratch directory on the backup share with `--verify`, compares the file count with the snapshot listing, and removes it: it proves the restore path (binary, password, mount, space guard, file verification), while the nightly pack reads prove the data. 40 days covers one missed month.                            |
| `ResticRestoreDrillMissing` | warning  | `restic_repository_id unless on (instance, backup_job) restic_job_step_last_success_timestamp_seconds{step="restore-drill"}`                                 | 1 h      | A job that reports its repository but has never completed a drill: the correct state for a new job until its first drill, and the signal that a drill unit is missing.                                                                                                                                                                                                                                |
| `ResticCheckFailed`         | critical | `restic_check_success == 0`                                                                                                                                  | —        | The exporter's own structural `restic check` (every 12 hours) failed: indices, trees, or snapshot references are damaged, and the repository must be repaired before any restore. It does not read the pack files; the job's nightly read cycle does.                                                                                                                                                 |
| `ResticReadDataCheckStale`  | warning  | `time() - restic_job_step_last_success_timestamp_seconds{step="check-read-data"} > 3 * 86400`                                                                | —        | The backup job reads one group of pack files every night (`restic check --read-data-subset=n/t`, groups fixed by pack identifier, so each pack is read once per cycle of `t` nights, 7 by default per job); no completed read for three days means the job is failing or the read was disabled, and corrupt packs go unnoticed until a restore.                                                       |
| `ResticWatchedFileStale`    | warning  | `time() - restic_watched_file_mtime_seconds > 3 * 86400`                                                                                                     | —        | A job that watches a file writes, at every run, the modification time of the newest file that matches its pattern, and 0 when none does. The photo job watches Immich's finished database dumps ([Backups](./backups.md#what-is-backed-up)): the rule tells that the dumps stopped, or that pve2 is off at the dump's hour.                                                                           |
| `MediaManifestShrunk`       | warning  | `media_manifest_files < 0.5 * max_over_time(media_manifest_files[3d])`                                                                                       | —        | Beside its [replica](./zfs-replication.md#what-a-replica-covers), the media library has only the nightly list of its files, which is written whatever it lists: a share served empty or a lost disk shows as a list that shrank, while the daily snapshots still hold the earlier ones. Emptying the library on purpose raises it too; it resolves by itself once the larger counts leave the window. |

### 6.5 Blackbox Probes

| Alert                     | Severity | Condition                                                   | Duration | Rationale                                                                                                                                                                                                                                                                                                                                                                                                                          |
| :------------------------ | :------- | :---------------------------------------------------------- | :------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `BlackboxProbeFailed`     | critical | `probe_success == 0` on ICMP and DNS probe jobs             | 10 min   | A host does not answer pings, or a DNS record does not resolve as declared.                                                                                                                                                                                                                                                                                                                                                        |
| `BlackboxHttpProbeFailed` | warning  | `probe_success == 0` on HTTP probe jobs                     | 10 min   | An HTTP endpoint stopped answering with the expected status.                                                                                                                                                                                                                                                                                                                                                                       |
| `BlackboxTcpProbeFailed`  | critical | `probe_success == 0` on the TCP probe job                   | 10 min   | A service port stopped accepting connections (the MQTT broker, whose consumers lose their bus while it is down, and the boot server's NFS port).                                                                                                                                                                                                                                                                                   |
| `WanDown`                 | critical | `max(probe_success{job="blackbox-ping", scope="wan"}) == 0` | 3 min    | Every target reachable only through the WAN fails at once: the WAN is down, whatever the cause. The Prometheus template labels the hosts of `monitoring_backend_wan_icmp_ping_hosts_to_check` (the public ping hosts) and the probes of DNS records outside the root zone with `scope=wan`. One alert instead of one per target (the 2026-11-04 outage fired eleven), and the one to route out of band when such a channel exists. |

> **Syncthing probe:** the Syncthing check targets the instance's dedicated
> unauthenticated health endpoint (`/rest/noauth/health` on the nas-pve1 GUI
> port) over HTTPS, with certificate verification skipped in the `http_2xx`
> module because internal HTTPS endpoints serve self-signed certificates
> (Syncthing is currently the only HTTPS target; split the module into a
> verifying one when a certificate-validated target appears). Probing the GUI
> root was rejected because it requires authentication, and embedding the API
> key in the Blackbox exporter configuration was rejected because the health
> endpoint exists exactly for this purpose. Verified passing on both replicas
> (2026-10-05).

> **MQTT broker probe:** the `blackbox-tcp` job probes the broker with the
> `tcp_connect` module (a plain TCP connection, since the broker has no HTTP
> endpoint). The broker target derives from `mosquitto_server_fqdn`, the
> variable the consumers read, so the probe follows the broker wherever that
> variable points with no second place to update at a move (see the
> [MQTT Broker specification](./mqtt-broker.md)).

> **Boot server probes:** the HTTP job probes the boot server's image index
> (`/images/`, independent of the hosts it serves) and the `blackbox-tcp` job
> its NFS port, both under `netboot_server_fqdn`, so they prove from the
> monitoring hosts that nginx and the NFS server answer across the server's
> firewall. The NFS target shares the critical `BlackboxTcpProbeFailed` rule
> with the broker although the server is dormant between rescues (kept on
> 2026-11-06): it is the only check of the NFS port across the firewall, which
> would otherwise fail unnoticed until the next rescue. Its proxy DHCP and TFTP
> sides are UDP, which the Blackbox exporter cannot probe: the dnsmasq unit
> state stands in for them (see the
> [Network Boot Service specification](./network-boot.md)).

### 6.6 Frigate

These rules consume Frigate's native Prometheus metrics endpoint
(`/api/metrics`), scraped by a dedicated `frigate` job whose target list is
generated from the hosts that enable Frigate (the `configure_frigate` flag). The
container-level Docker healthcheck and the HTTP probe of the Frigate UI stay
green while the per-camera capture pipeline fails, so these rules watch the
pipeline itself. The capture rate rule encodes the September 2026 incident,
where a corrupted camera stream was ingested at roughly 20 times the configured
detect rate and crashed the hardware decoder about 200 times per day for weeks
without surfacing anywhere.

| Alert                              | Severity | Condition                                        | Duration | Rationale                                                                                                       |
| :--------------------------------- | :------- | :----------------------------------------------- | :------- | :-------------------------------------------------------------------------------------------------------------- |
| `FrigateCameraStreamDown`          | critical | `frigate_camera_fps == 0`                        | 10 min   | A camera produces no frames: the camera is offline or the capture process fails beyond the watchdog's recovery. |
| `FrigateCameraCaptureRateAbnormal` | warning  | `frigate_skipped_fps > 10`                       | 15 min   | A healthy stream has no skipped frames; sustained skipping is the corrupted-stream signature.                   |
| `FrigateDetectorSlow`              | warning  | `frigate_detector_inference_speed_seconds > 0.1` | 10 min   | The Coral infers in well under 25 ms; sustained slowness means degradation or a CPU fallback.                   |

### 6.7 Containers

This rule consumes the `container_start_time_seconds` metric that cadvisor
already exports for every container on the Docker hosts. A container stuck in a
restart loop keeps its Docker healthcheck irrelevant (it never lives long enough
to report) while the workload is effectively down, as in the September 2026
incident where Jellyseerr crash looped for a month without surfacing anywhere.

| Alert                     | Severity | Condition                                                  | Duration | Rationale                                                                                                    |
| :------------------------ | :------- | :--------------------------------------------------------- | :------- | :----------------------------------------------------------------------------------------------------------- |
| `ContainerRestartLooping` | warning  | `changes(container_start_time_seconds{name!=""}[30m]) > 3` | —        | More than 3 restarts in 30 minutes ignores deploys and upgrades but catches sustained crash loops.           |
| `ContainerOomKilled`      | warning  | `increase(container_oom_events_total{name!=""}[30m]) > 0`  | —        | An OOM kill is silent when the container restarts cleanly; the memory limit or the workload needs attention. |

### 6.8 Syncthing

These rules consume Syncthing's native metrics endpoint (`/metrics` on the GUI
port), scraped by a dedicated `syncthing` job over HTTPS (self-signed GUI
certificate, so certificate verification is skipped) authenticating with a
vault-backed API key as a bearer token (`vault_syncthing_prometheus_api_key`).
The endpoint refuses unauthenticated requests, and exposing it without
authentication (Syncthing's `metricsWithoutAuth`) was rejected: the metrics
carry device IDs and personal folder names as labels — private material the GUI
port would otherwise serve LAN-wide. Targets are gated by the
`monitoring_scrape_syncthing` host variable (nas-pve1; the retiring raspberrypi2
instance is deliberately not scraped). The identifying labels flow into the TSDB
and the Telegram notifications, both private, but the committed rule expressions
stay generic: the only identifier a rule names is the public `nas-pve1`
hostname, which excludes the instance's own device entry from the disconnection
rule (a device always reports zero connections to itself). The device join
matches on `(device, instance)` so the two Prometheus replicas' series pair
correctly.

| Alert                         | Severity | Condition                                                                                                                   | Duration | Rationale                                                                                                                        |
| :---------------------------- | :------- | :-------------------------------------------------------------------------------------------------------------------------- | :------- | :------------------------------------------------------------------------------------------------------------------------------- |
| `SyncthingFolderError`        | critical | `syncthing_model_folder_state == 8`                                                                                         | 30 min   | State 8 is `FolderError` (verified in the v2.0.12 source): the folder stopped operating, so the backup transport is broken.      |
| `SyncthingFolderOutOfSync`    | warning  | `sum by (folder, instance) (syncthing_model_folder_summary{scope="need"}) > 0`                                              | 24 h     | Steady-state incremental syncs clear within hours; a day of unmet need means the sync is stuck (the initial seed took ~14 h).    |
| `SyncthingDeviceDisconnected` | warning  | `syncthing_connections_active == 0 and on (device, instance) syncthing_config_device_info{name!="nas-pve1",paused="false"}` | 72 h     | The offsite peer is intermittently online by design; three days unseen means backups stopped flowing. Paused devices stay quiet. |

### 6.9 SMART Disk Health

These rules consume the `smartmon` textfile collector metrics that the node
exporter already exposes on the hosts with local disks. The textfile staleness
rule (§6.2) covers the collector itself; these rules cover the disks it reports
on, and the last one the disks it leaves out: the collector reports the disks
smartmontools finds by itself, which excludes a disk behind a USB bridge it does
not know (the
[monitoring operations guide](../guides/operations/monitoring.md#a-disk-without-smart-series)
describes how such a bridge is declared).

| Alert                   | Severity | Condition                                                                                                                                                                                                                                                                                               | Duration | Rationale                                                                                                                                                                                                                                                                                                                                                                          |
| :---------------------- | :------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `SmartDeviceUnhealthy`  | critical | `smartmon_device_smart_healthy == 0`                                                                                                                                                                                                                                                                    | —        | The drive's own overall health verdict; by the time it flips, replacement is overdue.                                                                                                                                                                                                                                                                                              |
| `SmartSectorsDegrading` | warning  | `delta(smartmon_current_pending_sector_raw_value[24h]) > 0 or delta(smartmon_reallocated_sector_ct_raw_value[24h]) > 0`                                                                                                                                                                                 | —        | Growth in pending or reallocated sectors is the classic pre-failure signal; the delta form ignores historic nonzero counts.                                                                                                                                                                                                                                                        |
| `SmartLinkCrcErrors`    | warning  | `delta(smartmon_udma_crc_error_count_raw_value[24h]) > 0`                                                                                                                                                                                                                                               | —        | A growing interface CRC count means the link between a drive and its controller corrupts transfers (a cable, a connector, link power management); a link reset that produces no CRC error stays visible in the kernel log only.                                                                                                                                                    |
| `SmartDiskUnmonitored`  | warning  | `(label_replace(node_disk_info{device=~"sd[a-z]+"}, "disk", "/dev/$1", "device", "(.+)") or label_replace(node_disk_info{device=~"nvme[0-9]+n[0-9]+"}, "disk", "/dev/$1", "device", "(nvme[0-9]+)n[0-9]+")) unless on (instance, disk) smartmon_device_active and on (instance) smartmon_device_active` | 1 h      | A disk the node exporter lists and the collector does not report has no series for the rules above to read, as the media disk of pve1 had none until 2026-11-18. Scoped to the hosts whose collector reports a disk, since a virtual machine's disks have no SMART data; the hold covers a disk attached between two collector runs. A host with no collector at all stays unseen. |

### 6.10 UPS

These rules consume the Network UPS Tools exporter metrics (the `ups` scrape
job). The NUT status is flag-encoded: one series per status flag, valued zero or
one. Delivery of these alerts during a real outage depends on the notification
path staying powered; brownouts and battery degradation are the primary cases.

| Alert           | Severity | Condition                                      | Duration | Rationale                                                                      |
| :-------------- | :------- | :--------------------------------------------- | :------- | :----------------------------------------------------------------------------- |
| `UpsOnBattery`  | warning  | `network_ups_tools_ups_status{flag="OB"} == 1` | 2 min    | Mains power lost or browning out; 2 minutes ignores micro-cuts and self-tests. |
| `UpsLowBattery` | critical | `network_ups_tools_ups_status{flag="LB"} == 1` | —        | The UPS itself signals imminent shutdown; no duration, every scrape counts.    |

### 6.11 NixOS Deployments

These rules consume the comin exporter metrics (the `nix-comin` job, every NixOS
host). GitOps is the only deployment path for these hosts, so a failed fetch or
activation is silent configuration drift until alerted.

| Alert                   | Severity | Condition                                                                                          | Duration | Rationale                                                                                    |
| :---------------------- | :------- | :------------------------------------------------------------------------------------------------- | :------- | :------------------------------------------------------------------------------------------- |
| `CominDeploymentFailed` | warning  | `comin_last_eval_failed == 1 or comin_last_build_failed == 1 or comin_last_deployment_failed == 1` | 30 min   | The host keeps running its previous generation; 30 minutes rides out transient build issues. |
| `CominFetchFailed`      | warning  | `comin_last_fetch_failed == 1`                                                                     | 2 h      | The host stopped following the repository; 2 hours tolerates forge and network blips.        |

### 6.12 Monitoring Pipeline

The cross-scrape design (§7) catches dead pipeline components via
`InstanceDown`; these rules catch the components that are up but silently
broken. Every rule evaluates on both replicas against both instances' metrics,
so a replica that cannot alert on itself is covered by the other.

| Alert                              | Severity | Condition                                                                                          | Duration | Rationale                                                                                          |
| :--------------------------------- | :------- | :------------------------------------------------------------------------------------------------- | :------- | :------------------------------------------------------------------------------------------------- |
| `AlertmanagerNotificationsFailing` | critical | `increase(alertmanager_notifications_failed_total[15m]) > 0`                                       | —        | The Telegram delivery leg failing is the one pipeline fault nothing else can report.               |
| `PrometheusNotificationsErroring`  | warning  | `increase(prometheus_notifications_errors_total[15m]) > 0`                                         | —        | The Prometheus-to-Alertmanager leg; warning because the HA pair tolerates one failing replica.     |
| `ConfigReloadFailed`               | warning  | `prometheus_config_last_reload_successful == 0 or alertmanager_config_last_reload_successful == 0` | 10 min   | A rejected configuration leaves the previous one running indefinitely while the files on disk lie. |
| `PrometheusRuleEvaluationFailures` | warning  | `increase(prometheus_rule_evaluation_failures_total[15m]) > 0`                                     | —        | A broken rule silently stops the alerts it defines.                                                |
| `AlertmanagerClusterDegraded`      | warning  | `alertmanager_cluster_members < 2`                                                                 | 15 min   | Both Alertmanagers up but not gossiping breaks deduplication: duplicate or missing notifications.  |

### 6.13 ONT

The ONT exporter on raspberrypi2 holds a session on the ZTE ONT's admin
interface, reads it every 30 seconds, and writes a textfile. The admin interface
hangs for months at a time (2026-03-28 to 2026-11-04) until the ONT is
power-cycled, or answers too slowly for some logins to succeed
([ONT notes](../archive/ont-connection-instability.md)), and the unit deletes
its textfile on exit, so neither `NodeTextfileStale` nor `SystemdUnitFailed` saw
the exporter failing.

| Alert                   | Severity | Condition                                                                                                                                                                                                                                                                                                       | Duration | Rationale                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| :---------------------- | :------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `OntMetricsMissing`     | warning  | `max by (instance) (node_systemd_unit_state{name="zte-f6005-ont-exporter.service"}) unless on (instance) (max by (instance) (count_over_time(ztef6005ont_gpon_status[30m])) / max by (instance) (count_over_time(node_systemd_unit_state{name="zte-f6005-ont-exporter.service", state="active"}[30m])) >= 0.5)` | 15 min   | The host has the exporter unit but the GPON state series covers less than half of the unit's samples of the last 30 minutes: the admin interface is unreachable or slower than the exporter's timeout, or the exporter is broken. A share over a window, not an absence at one sample: the series returns with every successful login, and the absence check fired and resolved 20 times in 21 hours while the interface answered only some logins (2026-11-13). The alert keeps firing for 15 minutes after the share recovers (`keep_firing_for`), so a share that sits near one half does not resolve and fire it again. On the `AptMetricsMissing` pattern.                                                             |
| `OntGponNotOperational` | critical | `last_over_time(ztef6005ont_gpon_status{flag="Operation state(O5)"}[35m]) == 0`                                                                                                                                                                                                                                 | 5 min    | The ONT left the GPON operation state: the optical link is down or re-registering, and the WAN with it. The PON LED stayed on through the 2026-11-04 outage; the rule records whether the PON stays registered during the next hang. The hold is on the latest reading of the last 35 minutes, not on the value at one sample: the series is absent after every failed login of the exporter, which would reset the hold while only some logins succeed. A reading of the operation state resolves the alert at once. When the readings stop, `OntMetricsMissing` takes 31 minutes to fire, and the window keeps this alert firing until then: a 15-minute window would resolve it, with 16 minutes in which neither fires. |

### 6.14 Network Boot

The boot server on hl02 is used rarely, so its failures stay latent until a
rescue needs it. Its units fall under the node health rules (a payload unit that
fails to fetch or unpack, a failed export removal, a dead dnsmasq, NFS server,
or nginx), its HTTP and NFS endpoints under the probes of §6.5, and one rule
covers the state only this service has:

| Alert                    | Severity | Condition                                                                                               | Duration | Rationale                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| :----------------------- | :------- | :------------------------------------------------------------------------------------------------------ | :------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `NetbootRescueLingering` | warning  | `max_over_time(node_systemd_unit_state{name=~"netboot-rescue@.+\\.service", state="active"}[15m]) == 1` | 24h      | A rescue ends with its toggle stopped; one left started makes the host boot the rescue payload at every reboot and lose its services. A hold over a short window rather than a day-long window: systemd unloads the stopped toggle, so its series ends instead of reading inactive, and a day-long window kept firing for a day after a stop. The short window bridges scrape gaps (a failed scrape marks the series stale, which would reset the hold of a bare instant selector) and goes empty fifteen minutes after the stop. A planned rescue longer than a day gets a silence (§5.1). |

### 6.15 ZFS Pools

The Proxmox nodes keep their guests and the NAS shares on ZFS pools, each on a
single disk. The node exporter's ZFS collector writes one series per pool and
state, valued 1 for the state the pool is in, which the first rule reads. The
other rules read the textfile of the pool status collector, a script of the
Ansible monitoring role that a timer runs every 15 minutes on the nodes: from
`zpool status --json` it writes the read, write, and checksum error counts of
each device (`zpool_vdev_errors`), the pool's count of data errors
(`zpool_data_errors`) and, when the pool's last scan is a finished scrub, the
errors it found and the time it ended (`zpool_scrub_errors`,
`zpool_last_scrub_end_timestamp_seconds`).

| Alert                   | Severity | Condition                                                                                                                          | Duration | Rationale                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| :---------------------- | :------- | :--------------------------------------------------------------------------------------------------------------------------------- | :------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `ZfsPoolNotOnline`      | critical | `node_zfs_zpool_state{state!="online"} == 1`                                                                                       | 5 m      | A pool that is degraded, faulted, or suspended lost a device or stopped serving I/O; on a single disk there is no redundancy to keep running on.                                                                                                                                                                                                                                                                                                                                                                    |
| `ZfsDeviceErrors`       | warning  | `zpool_vdev_errors > 0`                                                                                                            | —        | ZFS counted read, write, or checksum errors on a device of a pool that stays online: a failing disk, cable, or USB bridge. The counts stay until `zpool clear` or the pool's next import, so the rule holds while one is above zero; a rule on growth would resolve by itself with the errors still unread.                                                                                                                                                                                                         |
| `ZfsDataErrors`         | critical | `zpool_data_errors > 0 or zpool_scrub_errors > 0`                                                                                  | —        | The pool holds data it could not repair, or its last scrub found errors. On a single disk there is no second copy to repair from: the files `zpool status -v` lists come back from a backup.                                                                                                                                                                                                                                                                                                                        |
| `ZfsScrubStale`         | warning  | `time() - zpool_last_scrub_end_timestamp_seconds > 40 * 86400`                                                                     | —        | A scrub reads every block and is what finds silent corruption. The ZFS package runs it from a cron job on the second Sunday of the month, which a host that is off at that hour skips without catching up: `tank-hdd` on pve2 had gone 198 days without one on 2026-11-30. 40 days covers the longest gap between two runs (35 days) and the scrub itself.                                                                                                                                                          |
| `ZfsScrubRecordMissing` | warning  | `node_zfs_zpool_state{state="online"} == 1 unless on (instance, zpool) last_over_time(zpool_last_scrub_end_timestamp_seconds[3d])` | 1 h      | An online pool with no finished scrub on record: it was never scrubbed (the two scratch pools of pve2 on 2026-11-30), its last scrub was canceled or replaced by a resilver, or the collector never ran on the node, which the three rules above cannot see. The window bridges a scrub in progress, during which the pool reports no finished one; it counts the time a host is off too, so a scrub that a shutdown interrupted for longer raises the alert until it finishes. On the `AptMetricsMissing` pattern. |

A pool that was never imported has no series, and its import unit falls under
the node health rules (§6.2), as the collector does: a run that fails under the
unit rules, a timer that stopped under `NodeTextfileStale`. The timer catches up
on a missed run at boot, after the pools are imported, so a node that was off
does not export the file of before its shutdown. The SMART rules (§6.9) cover
the disks under the pools. The ZFS event daemon mails root about the same
events, and that mail does not leave the nodes (a
[todo item](./README.md#monitoring-and-alerting)).

### 6.16 Router Firmware

The stock firmware of the gateway gives two signals of a new release, and the
collector exports both. The router's daily firmware check receives the build
that Asus offers to that device under a staged rollout ("installable from the UI
now"), and the model's support page publishes earlier; the
[gateway notes](../archive/asus-rt-ax86u-tim-gateway.md#script-launchers-and-firmware-update-signals)
record the NVRAM variables, the log path, the page, and a measurement of the
gap.

The collector is a script of the Ansible monitoring role that a timer runs every
six hours on the host that holds the router SSH key (raspberrypi2, next to the
ChkWAN and ONT units; it moves with them). It reads the running version, the
offered build, and the time of the router's check (`webs_state_info`,
`webs_update_ts`) over SSH, takes the highest version on the support page with
its release date, betas excluded, and writes two gauges:
`asuswrt_firmware_update_available`, which compares the running version with the
newer of the offered and the published one and carries all of them as labels,
and `asuswrt_firmware_check_timestamp_seconds`, one per source.

A source that cannot be read keeps its last reading, so a failed run does not
resolve the update alert and fire it again at the next one; a source that was
never read fails the unit. A title the collector does not know counts as a
failed read of the page: skipping it would hide a release behind the older ones.
The router checks once a day, so a daily read could see a check almost two days
old with nothing wrong: hence the six hours.

| Alert                         | Severity | Condition                                                       | Duration | Rationale                                                                                                                                                                                                                                     |
| :---------------------------- | :------- | :-------------------------------------------------------------- | :------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `AsusFirmwareUpdateAvailable` | warning  | `asuswrt_firmware_update_available == 1`                        | —        | The newer of the published and the offered version is newer than the running one. The description gives the three of them. The versions are labels, so a newer release or a new offer is a new alert with its own message.                    |
| `AsusFirmwareCheckStale`      | warning  | `time() - asuswrt_firmware_check_timestamp_seconds > 2 * 86400` | —        | The support page has been unreachable, or held a title or markup the collector does not know, for two days, or the router's own check is older than that or cannot be read. The update alert cannot see either, since the last reading stays. |

A run that crashes falls under the unit rules (§6.2), and a timer that stopped
under `NodeTextfileStale`.

Out of scope: triggering the router's check from the lab, and scripts on the
router.

### 6.17 ZFS Replication

The rules read the replication series of the pool status collector (§6.15),
which the
[ZFS Dataset Replication specification](./zfs-replication.md#monitoring)
defines.

| Alert                               | Severity | Condition                                                                                                                                    | Duration | Rationale                                                                                                                                                                                                                                                                                                    |
| :---------------------------------- | :------- | :------------------------------------------------------------------------------------------------------------------------------------------- | :------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ZfsReplicationSourceSnapshotStale` | warning  | `time() - zfs_replication_source_newest_snapshot_timestamp_seconds > 50 * 3600 and on (instance) time() - node_boot_time_seconds > 2 * 3600` | —        | The source stopped taking snapshots, which no unit rule sees: sanoid 2.2.0 exits 0 when a snapshot fails. One missed daily snapshot passes, and the rule fires two hours after a second is missed. The gate covers the catch-up after a start.                                                               |
| `ZfsReplicaStale`                   | warning  | `time() - zfs_replica_newest_snapshot_timestamp_seconds > 54 * 3600 and on (instance) time() - node_boot_time_seconds > 2 * 3600`            | —        | The pulling node had two hours to catch up and its replica is still behind. One missed daily pull passes, and the next has five hours to finish. A catch-up longer than two hours fires the rule until it ends, and a node that is never up that long is left to the next rule.                              |
| `ZfsReplicaContentStale`            | warning  | `time() - zfs_replication_source_newest_bookmark_timestamp_seconds > 30 * 86400`                                                             | —        | The replica's content is older than 30 days. A bookmark carries the creation time of its snapshot and the source writes the series, so the rule fires while the pulling node is off: it is the reminder to power that node on.                                                                               |
| `ZfsReplicationSnapshotsUnpruned`   | warning  | `zfs_replication_snapshots > zfs_replication_snapshots_to_keep + 3`                                                                          | —        | Pruning stopped on either node, which holds deleted files on its pool: sanoid 2.2.0 exits 0 when a destroy fails. It takes before it prunes and defers pruning during a transfer, so a working node passes the declared count by one or two. The series counts every snapshot, those taken by hand included. |

No rule has a hold: the gates and the margins do that work, and a hold would
never elapse on a pulling node that is up for a few hours. A timestamp of 0, for
a dataset with nothing to report yet, fires its rule, so a declared replica is a
standing warning until its first pull; a dataset that the collector fails to
read has no series and fires none, and the failed run of the collector falls
under the unit rules (§6.2). The promtool cases cover both sides of each
threshold and of each gate, and the value 0.

### 6.18 Secrets Store

The [Secrets Management specification](./secrets-management.md#monitoring)
defines the two jobs that read the server, `secrets-store` for its own metrics
and `blackbox-http-secrets-store` for its health endpoint, and the collector of
its snapshots. `InstanceDown` (§6.1) covers the first job as it stands, and
`BlackboxHttpProbeFailed` (§6.5) extends to the second.

| Alert                          | Severity | Condition                                                                                                                    | Duration | Rationale                                                                                                                                                                                                          |
| :----------------------------- | :------- | :--------------------------------------------------------------------------------------------------------------------------- | :------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `OpenBaoAuditDeviceFailing`    | warning  | `increase(vault_audit_log_request_failure{job="secrets-store"}[15m]) > 0`, or the same of `vault_audit_log_response_failure` | —        | The server fails a request that its audit device cannot record, and its health endpoint still answers 200.                                                                                                         |
| `OpenBaoSnapshotStale`         | warning  | `time() - max without (canary) (openbao_snapshot_newest_timestamp_seconds) > 36 * 3600`                                      | —        | The store's daily snapshot is half a day late, whatever its kind. The unit rules cover a snapshot timer that fails; this rule covers a snapshot that the directory does not hold, whatever the unit reported.      |
| `OpenBaoSnapshotWithoutCanary` | warning  | The series of `canary="false"` above the one of `canary="true"`, itself above 0                                              | —        | The newest snapshot is of a store without the canary, and an older one is of a store that held it: the store lost its storage and initialized again. It saves a snapshot every day, so the stale rule stays quiet. |

The collector writes one series for each kind of snapshot, and 0 for a kind
without one. A directory without any snapshot fires the stale rule: a store
without a snapshot is a standing warning. A store that never held the canary
keeps the last rule quiet. `NodeTextfileStale` covers a collector that stopped
writing. The promtool cases cover both sides of each threshold and the value 0.

## 7. Alerting Pipeline Health

The pipeline must not fail silently:

- Every Prometheus replica scrapes every Prometheus and Alertmanager instance in
  the replica set (§3.3), so the death of any single backend component —
  including a whole replica host — raises `InstanceDown` from a surviving
  replica.
- The monitoring pipeline rule group (§6.12) covers the components that are up
  but silently broken: failed notification delivery, rejected configuration
  reloads, failing rule evaluations, and a degraded Alertmanager cluster.
- A full dead-man's-switch (an always-firing heartbeat alert delivered through
  an independent channel, catching the case where Prometheus or the whole host
  is down) is deliberately out of scope for this iteration and tracked in the
  specs index.

The WAN outage of 2026-11-04 is the motivating case for the dead-man's-switch:
Telegram needs the WAN, both Alertmanager replicas gave up delivery after five
minutes, and the alerts reached the phone after the manual recovery. Candidates:

- A hosted check that expects the heartbeat and notifies on absence
  (Healthchecks.io, UptimeRobot), which is also the cheapest mobile notification
  for a WAN outage, saying that the lab is unreachable but not why.
- A scheduled GitHub Actions workflow that probes the heartbeat endpoint and
  notifies on failure, with no infrastructure beyond the repository.
- Channels that deliver the alert content itself: the
  [4G/5G WAN fallback](./README.md#networking), or an SMS modem with a prepaid
  SIM behind an Alertmanager webhook.

Not viable: Home Assistant companion push (relayed through the cloud), Tailscale
(the phone cannot reach the lab without the WAN), and local sirens or lights
(not mobile).

## 8. Restart Policy Migration

All services in the monitoring backend Compose stack (Prometheus, Grafana, the
Blackbox exporter, and the new Alertmanager) use `restart: unless-stopped`
instead of `restart: always`, so a service stopped deliberately (for example
during a migration or an incident) stays stopped across daemon restarts. This
completes the monitoring backend part of the repository-wide restart policy
migration tracked in the specs index.

## 9. Verification

A deployment of this spec is verified with read-only checks:

- Every rule has a `promtool test rules` unit test under
  `test/prometheus-rules/` (a firing case asserting its labels and annotations,
  and a non-firing case), run in CI from the pinned Prometheus image by the
  `Test Prometheus rules` workflow on every change to the rules, the tests, or
  the pin, as the
  [operational scripts guide](../guides/development/operational-scripts.md)
  describes.
- The message template (§4.2) renders every case under
  `test/alertmanager-templates/` to its expected text, with `amtool` from the
  pinned Alertmanager image, in the same workflow.
- The rendered rule file and Alertmanager configuration validate with the
  `promtool` and `amtool` checkers from the same pinned container images the
  stack runs.
- The Alertmanager and Prometheus health endpoints report healthy on every
  replica, and the Prometheus rules API lists every group in the catalogue (§6)
  on every replica.
- The Alertmanager cluster status reports both peers, and a silence created on
  one replica is visible on the other.
- A synthetic alert posted through the Alertmanager API is delivered to the
  Telegram chat, proving the full routing and credential path — exactly once,
  also when both Prometheus replicas fire it, proving the deduplication.
