# Design Spec: Backups

## Implementation Status

| Component / Feature                 | Status                | Details                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| :---------------------------------- | :-------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Workloads backup job**            | **Fully Implemented** | Nightly `restic-backup-workloads` job of the backup role over the two state trees and the SSH identity of each Debian workload host (identity added 2026-11-09, applied on hl01 and raspberrypi2), seven daily snapshots. The single-flavour role (2026-10-31) runs on hl01 since 2026-11-04 and on raspberrypi2 since its re-image on 2026-11-08 (first native backup clean on both, first drill clean on hl01 on 2026-11-04 and on raspberrypi2 on 2026-11-13); raspberrypi2's Compose-era snapshot group was forgotten on 2026-11-09 ([rollout item](./README.md#backup)). |
| **Per-host repositories**           | **Fully Implemented** | One repository per host on the nas-pve1 `backups` share; initialized only by a dedicated role task, implicit initialization refused by the job. hl01's key was rewritten in place with the unquoted password on 2026-11-04, raspberrypi2's on 2026-11-08 before its re-image.                                                                                                                                                                                                                                                                                                 |
| **Coverage declaration**            | **Fully Implemented** | `expected_backup_jobs` rendered as a static series; `ExpectedBackupMissing` fires for a declared job that never reported a run.                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| **Exporter per job**                | **Fully Implemented** | One exporter service per declared job, on every host, scraped through targets derived from the same declarations; applied on hl01 and pve1 on 2026-11-04, on raspberrypi2 on 2026-11-08, and on pve2 on 2026-11-16 (targets up).                                                                                                                                                                                                                                                                                                                                              |
| **Structural and pack-data checks** | **Fully Implemented** | Exporter `restic check` every 12 hours; the job reads one group of pack files per night, every pack once per cycle.                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| **Restore drill**                   | **Fully Implemented** | Monthly drill of one bounded subtree with `--verify` into a scratch directory next to the repository.                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| **NixOS state backup**              | **Fully Implemented** | `restic-backup-nas-state` job of the backup role on pve1 (the three NAS state directories) and pve2 (the Samba state); applied on pve1 on 2026-10-27 with the former packaged-binary flavour and on 2026-11-04 with the single-flavour role (first backup and drill clean on both days, the former layout removed, exporter target up); applied on pve2 on 2026-11-16 (first backup and drill clean, exporter target up).                                                                                                                                                     |
| **Photo library backup job**        | **Missing**           | `restic-backup-photos` job of the backup role on pve2, for the [Photo Library](./photo-library.md); the role has neither the exclusion nor the watched file that the job needs, and the repository's dataset does not exist.                                                                                                                                                                                                                                                                                                                                                  |
| **Google accounts backup job**      | **Missing**           | `restic-backup-accounts` job of the backup role on pve2, for the [Google Account Backup](./google-account-backup.md); neither the dataset that it covers nor its repository exists.                                                                                                                                                                                                                                                                                                                                                                                           |
| **Media manifest**                  | **Fully Implemented** | Nightly list of the files on the media share (path, size, modification time), written by the `media-manifest` stack of the node role into the runtime tree at the start of every run of the workloads job, whose unit wants the listing and waits for it; an empty listing keeps the last one that listed files, and `MediaManifestShrunk` warns when the count falls below half. Applied on hl01 on 2026-11-18: the first run listed 705 files, and the snapshot taken after it holds the manifest.                                                                          |
| **Second copy of the repositories** | **Missing**           | The repositories exist only on the nas-pve1 share, a single-disk pool; the second copy is a [Backup](./README.md#backup) todo item.                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| **Secret files backup**             | **Fully Implemented** | `scripts/backup-secrets.sh` writes the gitignored secret files of the checkout to one restic repository per destination outside the lab, and restores each snapshot to compare it with the working copy; `test/scripts/backup-secrets-test.sh` covers it. First backup written and verified on 2026-11-20. The restore on a blank workstation has not been rehearsed end-to-end ([Backup](./README.md#backup) todo item).                                                                                                                                                     |
| **Automatic secret files backup**   | **Missing**           | The backup runs when the operator starts it; `run-ansible.sh` and `run-terraform.sh` warn on exit about a set without one. The automatic run is a [Backup](./README.md#backup) todo item.                                                                                                                                                                                                                                                                                                                                                                                     |

## Scope

What the backups protect, where the data goes, the decisions behind the layout,
and what each verification mechanism proves and does not prove. The last section
covers the secret files of the checkout, which the lab's own backups cannot
protect. The [backup operations guide](../guides/operations/backup.md) holds the
procedures; the [Monitoring Alerting specification](./monitoring-alerting.md)
holds the alert rules.

## What is backed up

The Debian hosts (hl01, raspberrypi2) run their workloads as Docker Compose
stacks whose state lives in two bind-mounted trees per host, the configuration
tree (`/etc/ferrarimarco-home-lab`) and the runtime tree
(`/var/lib/ferrarimarco-home-lab`), one subdirectory per stack. Those two trees,
plus the host's SSH identity (`/etc/ssh` and the login user's `.ssh` directory,
since 2026-11-09), are the backup set, nightly, through the
`restic-backup-workloads` job of the `ferrarimarco_home_lab_backup` role; the
identity returns to a re-imaged host through the restore playbook's paths mode
before its peers see the new system. The identity is private key material, as
the NAS job's identities below are, protected at rest by the repository's
password from the vault. Not backed up, by decision:

- Containers and images: disposable, recreated by Compose and re-pulled from the
  registries, which is why the weekly Docker prune removes them freely.
- Docker volumes: no stack keeps state in them, so there is nothing to back up,
  and anything that landed there would be pruned weekly.
- Media: replaceable. What the backup holds is the list of its files: a manifest
  of the media share, written on hl01 into the runtime tree at the start of
  every run of the workloads job (the
  [backup operations guide](../guides/operations/backup.md#the-media-manifest)
  describes it). Exports of the titles through the arr and Jellyfin APIs were
  considered beside it and left out: those applications' databases are in the
  backup set already, and the library was rebuilt from them in October 2026. A
  second copy of the library is tracked in the
  [specs todo list](./README.md#backup).

The NAS containers' service state (the Samba databases, the Syncthing device key
pair and index, the Tailscale node key) is bind-mounted from directories on the
Proxmox node that runs the container, so the node backs those directories up,
nightly, through the `restic-backup-nas-state` job of the same role. Every job
runs the same way, whatever the host: the Debian restic package, the role's job
script, one root-only environment file per job carrying the repository and its
password, systemd units, and an exporter; the
[Ansible development guide](../guides/development/ansible.md) describes the
role. The index database is rebuildable by a rescan and the synced data is
re-syncable from the remote peer, so the value of that backup is the identities
and the topology, which hold secret material (the
[NAS LXC container specification](./nas-lxc-container.md) lists it). hl02 holds
no state of its own: its configuration is the flake, and the broker's
persistence store is a cache that every consumer republishes on reconnect
([MQTT Broker](./mqtt-broker.md)).

The photo library is backed up from pve2, the node that holds its dataset,
through a `restic-backup-photos` job of the same role. Its set is Immich's media
location except the two directories of generated content, plus the records
dataset of the library; the
[Photo Library specification](./photo-library.md#copies-and-backup) says why
each is in the set. The job needs two features of the role, which any other job
can use:

- **An exclusion.** A job backs up a tree except subdirectories given by their
  absolute paths, instead of listing the subdirectories to include. A job that
  lists them misses a directory that a later version of the application adds,
  without any error; with an exclusion, that case costs a larger snapshot. The
  photo job excludes the `thumbs` and `encoded-video` directories of the media
  location. An exclusion by name alone would also drop a directory of that name
  anywhere in the set, such as an album folder kept in the records dataset.
- **A watched file.** A job names a directory and a filename pattern, and at
  each run it exports the modification time of the newest matching file, beside
  its step timestamps. It neither waits for the file nor fails without it. The
  photo job watches the completed database dumps in the `backups` directory of
  the media location, matched by the name Immich gives a finished dump and never
  by the one of a dump in progress. A rule, `ResticWatchedFileStale`, warns when
  the newest is older than three days.

The copies of the household's Google accounts (the mail, the Drive mirror, and
the Takeout archives of the other products) are backed up from pve2 as well,
through a `restic-backup-accounts` job of the same role. Its set is the accounts
dataset of the
[Google Account Backup specification](./google-account-backup.md#storage).

## Where the data goes

Each host owns one restic repository on the nas-pve1 `backups` share (the
`rpool-sata/backups` ZFS dataset on pve1), mounted over CIFS at
`/media/backup-0` as `<share>/<host>/restic-backup-workloads`. pve1 reaches the
same dataset locally, where its `restic-backup-nas-state` repository sits next
to the Debian hosts' ones under its own host directory; pve2's sits on its own
`tank-hdd/backups` dataset. The password is a vaulted variable rendered into the
job's environment file, readable by root on the host only. Retention keeps seven
daily snapshots. The repositories have no second copy: losing the share loses
them (the [second copy of the restic repositories](./README.md#backup) is a todo
item).

The photo job differs from the other jobs in four ways:

- Its repository is on pve2, on a `backups` dataset of the `tank-hdd-scratch`
  pool: another disk than the library's `tank-hdd`, in the same host. The pool's
  disk holds 1 TB, against a library of about 300 GB (stated on 2026-11-23). It
  is the second repository of pve2, beside the one of the node's state job: a
  repository per job keeps the size and the retention of the photo set apart.
- It runs at 03:00, an hour after Immich's default time for the database dump,
  and its monthly drill at 06:00 instead of the default 03:00, so that the two
  do not start together and wait on the repository lock.
- It keeps monthly snapshots for a year beside the daily ones of the last week,
  by adding `--keep-within-monthly 1y` to the default forget policy.
- Its monthly drill restores the marker file that Immich keeps in the `library`
  directory (`.immich`, which its
  [system integrity](https://docs.immich.app/administration/system-integrity)
  page describes): every other file of the set is personal, and the drill writes
  its file unencrypted beside the repository.

Its password is a vault variable of its own, as for every repository.

The accounts job follows the photo job, with a repository and a password of its
own on the same `backups` dataset. It takes the photo job's retention, because
its snapshots are the history of the Drive mirror. It runs at 04:00 and waits
for no fetch: a file that a fetch is still writing is in the next snapshot. Its
monthly drill restores a marker file that the role keeps at the root of the
accounts dataset for that purpose, since every other file of the set is
personal.

Which jobs a host must run is declared, not inferred from what runs: a host's
`expected_backup_jobs` inventory list, or, by default, the restic jobs it
configures, of either flavour. The monitoring backends render that list as a
static series and alert when a declared job has never reported a run from its
host, so a host that holds state but whose job has not run yet (a Proxmox node
before its `restic-backup-nas-state` job is applied) is a standing warning until
the job reports. Every NixOS host declares its list explicitly, empty where the
host holds no state of its own (hl02, and the NAS containers, whose state the
nodes cover), so an undeclared host is a review finding rather than silent
coverage.

Decisions:

- **One repository per host, not one for the lab** (confirmed 2026-10-14). A
  repository is restic's deduplication, locking, and key domain. A shared one
  would deduplicate little (state trees differ per host), would let any host
  forget or prune every other host's snapshots with no append-only protection on
  a CIFS backend, and would serialize the nightly jobs on the repository lock.
  Revisit when a backend with per-client isolation and append-only mode exists
  (restic's REST server on the NAS would qualify).
- **The photo repository is on pve2, not on pve1** (2026-11-27). The
  `rpool-usb-1` pool of pve1 would put that copy on another host, behind a
  network mount on pve2 and on a USB disk, with about 700 GB left on its 900 GB.
  A second disk of pve2 needs neither. Its cost is that the loss of pve2 as a
  whole takes the library and its backup together, until the offsite copy of the
  photo specification exists.
- **Repositories are created deliberately, never implicitly.** The job refuses
  to initialize a missing repository; the role initializes one only through a
  dedicated task, after checking that the path is not on the host's root
  filesystem (the mount gone means a bare directory on the root disk, which is
  how raspberrypi2 backed itself up to itself in October 2026). The backup unit
  fails, rather than skips, on the same condition.
- **One job flavour on every host, restic from the Debian package**
  (2026-10-31). The former Compose job of the Debian hosts, which ran restic
  from a container image, retired: every host runs the role's units with its
  release's restic package, so a restore on a Debian host needs the share mount,
  not Docker, and a node's restore needs neither. The job script's preflight,
  run by the role after the repository exists, tells with restic's own error
  whether the installed package can run it, so a host whose Debian release ships
  an older package is upgraded (hl01, a
  [Host configuration](./README.md#host-configuration) todo item; the non-Nix
  hosts are meant to share one Debian release) rather than given restic from
  elsewhere: a pinned GitHub release and a package pinned from a newer release
  were both implemented and rejected, the first as a second package manager with
  hashes to verify by hand on every bump, the second as state that drifts from
  the host's release. The job's snapshots carry the machine hostname; the
  Compose job's carried a container hostname, so the repositories of hl01 and
  raspberrypi2 keep a second snapshot group until the
  [rollout item](./README.md#backup) forgets it.
- **State is backed up, machines are not** (2026-10-10). Configuration is code
  on every host (Ansible for Debian, Nix for NixOS), so a host is rebuilt from
  Terraform, the playbooks or the flake, and a restic restore of its state;
  shipping VM disks between the Proxmox nodes was considered and rejected as a
  second mechanism that only shortens recovery. Two rules keep this true. Debian
  workloads keep every stateful path under the two trees the workloads job
  covers: audit the hosts (named volumes, container mounts outside the trees,
  systemd state directories) whenever a workload is added; the audit of
  2026-10-10 found only FlareSolverr's anonymous browser cache volume outside
  them, tracked in the
  [CI/CD](./README.md#cicd-infrastructure-as-code-and-gitops) todo items, plus
  rebuildable exporter virtual environments. NixOS hosts back up state
  directories only, from the node that holds them, through the
  `restic-backup-nas-state` job, and declare the job whenever a stateful
  workload lands on one. The photo library's guest follows the same rule with a
  job of its own, whose set is data and not only state. The restore procedure
  that proves the rebuild path is in the
  [backup operations guide](../guides/operations/backup.md).

## What is verified, and what is not

| Mechanism                                                                                                               | Cadence                                                                                                   | Proves                                                                                                 | Does not prove                                                           | Reported by                                                     |
| ----------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------ | --------------------------------------------------------------- |
| Coverage (declared jobs versus jobs that reported a run)                                                                | every evaluation                                                                                          | every host that holds state has its restic job configured and run at least once                        | that the job keeps running (the staleness rules do)                      | `ExpectedBackupMissing`                                         |
| Backup job                                                                                                              | nightly                                                                                                   | a new snapshot exists for both trees                                                                   | that the data is readable later                                          | `ResticBackupStale`, `ResticBackupMissing`, `SystemdUnitFailed` |
| Repository identity                                                                                                     | every run                                                                                                 | the job opened the repository it is meant to use                                                       | anything about the content                                               | `ResticRepositoryChanged`                                       |
| Structural check (`restic check`, by the job and by the exporter)                                                       | nightly, every 12 h                                                                                       | indices, trees, and snapshot references are consistent                                                 | that the pack files hold intact data                                     | `ResticCheckFailed` (exporter), `SystemdUnitFailed` (job)       |
| Pack data reads (`restic check --read-data-subset=n/t`)                                                                 | one group per night, every pack once per `t` nights (7 by default, per job)                               | every stored block hashes to what the index says, within `t` nights of being written                   | that a restore works end-to-end                                          | `ResticReadDataCheckStale`, `SystemdUnitFailed`                 |
| Restore drill (one small secret-free file, `--verify`, file count against the listing, target emptied before and after) | monthly, first Sunday                                                                                     | the restore path works: binary, password, mount, space guard, files restored with content and metadata | that every subtree restores; that the data is intact (the pack reads do) | `ResticRestoreDrillStale`, `ResticRestoreDrillMissing`          |
| Dump age of the photo job                                                                                               | every run                                                                                                 | the backup set held a completed database dump no older than three days                                 | that the dump restores (the rehearsal does)                              | `ResticWatchedFileStale`                                        |
| Restore rehearsal of the photo library ([Photo Library](./photo-library.md#copies-and-backup))                          | manual, before the first deletion in Google Photos and before an upgrade of Immich to a new major version | Immich starts from a snapshot's dump with the asset and album counts of each account                   | that every original restores (the pack reads cover their data)           | the operator                                                    |
| Full restore                                                                                                            | manual, before an event that depends on it                                                                | everything the drill proves, for the whole state set                                                   |                                                                          | the operator, through the services                              |

The freshness rules read the backup step timestamp every job writes after
`restic backup` succeeded, so a declared job is expected, alerted on when it
never reports, and alerted on when it stops. Every declared job also gets an
exporter and a scrape target from the same declaration, so the exporter rows
(`ResticExporterDown`, `ResticMetricsMissing`, `ResticCheckFailed`) cover it
too, except on a host that declares the exporter off (raspberrypi2 until its
re-image): there the integrity checks are the job's own nightly check and pack
reads, reported by `SystemdUnitFailed` within minutes of a failed run and by
`ResticReadDataCheckStale` when the step stops advancing.

Restic assigns each pack file to a fixed group by its identifier, so new
snapshots and repacks never shift the groups, every pack is read once per cycle,
and a pack is read for the first time at most `t` nights after it is written:
that is the detection latency for silent corruption on the share. The drill is
deliberately small because a full monthly restore would re-read data the pack
reads already verify, at the cost of the full restore size (17 GB on hl01 in
October 2026) on a target that has to hold it; its target is a scratch directory
next to the repository on the share, never the root disk.

## The secret files of the checkout

The checkout holds files that Git ignores by policy and that nothing else holds:
the Ansible vault files and their password file, the Terraform secret variable
files and local state, and the device secrets. The operator's SSH key pairs sit
outside the checkout and belong to the same set. The backups above cannot
protect it: they do not reach the workstation, and the vault holds their
repository passwords, so restoring the lab starts from this set. No copy of it
may therefore depend on the lab alone.

`scripts/backup-secrets.sh` backs the set up from the main checkout, encrypted
on the workstation by restic, so a destination only ever holds ciphertext. The
[operational scripts guide](../guides/development/operational-scripts.md)
describes its modes and its configuration, and the
[backup operations guide](../guides/operations/backup.md#the-secret-files-of-the-checkout)
has the setup and the restore.

Decisions:

- **One repository per destination, each written and verified on its own.** A
  destination that is out of reach or damaged fails the run without holding the
  others back, and the next run brings only that one up to date.
- **The repository password is the one secret the backup cannot hold.** It lives
  in the gitignored configuration and in a copy that needs neither the
  workstation nor a repository to read (a password manager, paper), together
  with the repository of each destination: the list of destinations is inside
  the backup.
- **Every backup is proven by a restore.** After each snapshot the script reads
  every pack file, restores the latest snapshot into a temporary directory, and
  compares it with the working copy file by file, which the size of the set
  (under 200 KiB in November 2026) makes affordable. Only then does it record
  the destination as up to date, so an unchanged set costs no repository access.
- **No snapshot is forgotten.** The set is small, and an older snapshot is the
  way back from a bad vault edit.
- **Run by hand, with a warning** (2026-11-20). `run-ansible.sh` and
  `run-terraform.sh` (outside its output mode, which changes nothing), the two
  scripts that change the set, check on exit whether every destination has a
  record of the current set and print a warning when one does not. The check
  hashes the files and opens no repository. They do not run the backup: the
  [Backup](./README.md#backup) todo item says what that waits on.
- **From the main checkout only.** A Git worktree holds at most the links to the
  vault files that a playbook run needs, so the script refuses to run there. The
  warning is silent there too, for a reason of its own: Git ignores the
  configuration of the backup, so a worktree has no list of destinations to
  check.

What this does not cover: nothing reports a set that stays without a backup
until one of the two scripts runs from the main checkout, so a vault edit made
from a worktree goes unreported there; and nothing reads a repository between
two backups, so damage at a destination shows at the next backup or at the next
`verify`, not when it happens.
