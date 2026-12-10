# Design Spec: ZFS Dataset Replication

## Implementation Status

| Component / Feature    | Status      | Details                                                                                                                                                     |
| :--------------------- | :---------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Dataset properties** | **Missing** | The `properties` of a `zfs_datasets` entry in the disks role, and the replica container that needs them ([replica](#the-replica)).                          |
| **Source snapshots**   | **Missing** | sanoid on the source node snapshots each replicated dataset ([snapshots](#snapshots-and-retention)).                                                        |
| **Pull access**        | **Missing** | An unprivileged account on the source node with two delegated ZFS permissions ([access](#access)).                                                          |
| **Pull job**           | **Missing** | syncoid on the pulling node, one unit and timer per replica ([the pull](#the-pull)).                                                                        |
| **Replica retention**  | **Missing** | sanoid on the pulling node prunes the replicated snapshots ([snapshots](#snapshots-and-retention)).                                                         |
| **Monitoring**         | **Missing** | The replication series of the pool status collector on each node ([monitoring](#monitoring)); the rules are a row of the Monitoring Alerting specification. |
| **Operations guide**   | **Missing** | Read a replica, recover a file, repair a broken chain, re-seed, retire a replica, remove old bookmarks, serve a replica as the live dataset.                |

## Goal

Keep a second copy of chosen ZFS datasets on another node. The copy follows the
source, deletions included, keeps a short history, and is readable as a plain
filesystem without the tool that made it.

## Replicated datasets

| Source                      | Replica                                            | Snapshots kept, source and replica |
| :-------------------------- | :------------------------------------------------- | :--------------------------------- |
| `rpool-usb-2/media` on pve1 | `tank-hdd/replicas/pve1-rpool-usb-2-media` on pve2 | 2 and 7                            |

The first entry is the media library, which the
[NAS LXC Container](./nas-lxc-container.md#111-zfs-dataset-mount-points-on-the-host)
specification describes. An entry replicates one dataset, not its children.

## What a replica covers

- **Covers:** the loss of the source disk, pool, or node, up to the last pull; a
  deletion noticed while a retained snapshot of the replica still holds the
  file.
- **Does not cover:** a deletion noticed later; the loss of both nodes; a file
  added and deleted between two pulls. Irreplaceable data keeps its restic job,
  as the [Backups specification](./backups.md) decides.

## Declaration

The node that holds the replica pulls. pve2 is powered on when needed
([host power guide](../guides/operations/host-power.md#pve2)), and a pull job
only exists while its node runs, so nothing fails on pve1 while pve2 is off.

The pulling node's inventory declares a `zfs_replicas` list:

| Field                       | Meaning                                                              |
| :-------------------------- | :------------------------------------------------------------------- |
| `source_host`               | Inventory name of the node that holds the dataset; the pull dials it |
| `source_dataset`            | The dataset to replicate                                             |
| `replica_dataset`           | The replica, a direct child of the pulling node's replica container  |
| `source_snapshots_to_keep`  | Daily snapshots sanoid keeps on the source                           |
| `replica_snapshots_to_keep` | Pulled snapshots sanoid keeps on the replica                         |
| `state`                     | `present` by default; `absent` retires the entry                     |

An Ansible role of its own, beside the disks role, implements the replication on
both nodes. A source dataset has one entry in the whole inventory, and the role
fails on a second: the source retention and the content age of
[monitoring](#monitoring) assume one pulling node per dataset.

Each node's own run converges what the inventory alone determines, read from the
`zfs_replicas` of every host: as a pulling node, the container, the key pair,
the sanoid sections of its replicas, and the pull units; as a source, the
account, the delegation, the sanoid sections of the datasets it sources, and the
allowed login. The source side therefore converges while the pulling node is
off. Two things need both nodes, and the pulling node's run does them by
delegation: it authorizes its public key on the source, in place of any key it
held before, and reads the source's host key. The first application runs the
source node, then the pulling node.

An `absent` entry stops the replication: its units, its sanoid sections, and its
series go, and so does the allowed login once no entry names the source. The
replica, the snapshots on both nodes, the bookmarks, the delegation, the
account, and its key stay, because deleting a copy is the operator's act. The
snapshots left on the source keep holding the files deleted after them until the
operator destroys them.

## Snapshots and retention

sanoid (2.2.0, the Debian package) manages the snapshots on both nodes, with one
section per declared dataset and nothing pool-wide. In every section the hourly,
weekly, monthly, and yearly counts are zero, since its defaults keep 48 hourly
and 6 monthly snapshots.

- **On the source** sanoid takes one snapshot a day, at its first run after
  23:59 UTC (its default hour; the node role keeps the nodes' clocks on UTC), or
  at once for a dataset that has none. It keeps `source_snapshots_to_keep`: two
  leave a margin of one missed night. A deleted file keeps its space on the
  source until the last of them that holds it is pruned.
- **Each pull brings one snapshot,** the newest on the source, in a single
  transfer. syncoid 2.2.0 takes the newest whatever its name, so a snapshot
  taken by hand on the source is replicated too; sanoid prunes only its own, and
  the operator removes that one on both nodes.
- **On the pulling node** sanoid takes no snapshot of a replica and keeps
  `replica_snapshots_to_keep`. It removes a snapshot only when it is older than
  that many days and more than that many exist, so the count is of pulls, not of
  days: a node that returns after a long absence keeps its newest ones, the base
  of the next pull included.
- **Bookmarks.** After each pull the replica's newest snapshot has a bookmark of
  the same name on the source. A bookmark holds no data, so the source prunes
  its snapshots however long the pulling node is off, without pinning deleted
  files and without losing the base. syncoid 2.2.0 never removes a bookmark and
  the account cannot: they accumulate, one per pull.

## The replica

- **The container.** Replicas are direct children of one dataset per pulling
  node, `tank-hdd/replicas` on pve2, with `canmount=off` and `readonly=on`. No
  guest binds it and no share exports it, so the
  [three declarations of a share](./nas-lxc-container.md#51-adding-per-host-shares)
  do not apply to it. Each replica inherits `readonly`, which an incremental
  receive depends on: it needs a target unchanged since its last snapshot.
- **Who creates what.** The disks role creates the container, through a
  `properties` map on its `zfs_datasets` entry: the role sets the properties at
  creation and fails afterwards on a value that differs, as it does for a mount
  point. An entry with `canmount: off` declares no mount point, and the role
  neither asserts nor owns one for it. The first pull creates the replica, and
  the role fails on a `replica_dataset` that is not a direct child of a dataset
  declared with those two properties.
- **Names.** A replica is named after the source node, pool, and dataset, joined
  with hyphens. syncoid creates only the last dataset of a path, and `canmount`
  is not inherited, so a nested path would need every level declared and set.
- **Reading it.** A replica is mounted read-only under the container's path, and
  each retained snapshot is readable under `.zfs/snapshot` inside it.

## Access

- **The account.** `zfs-pull` on the source node: a system account with a shell,
  no password, and no sudo. Its UID is fixed in the role, so that the account of
  a reinstalled node keeps the delegation its pool holds. Its only ZFS rights
  are `send` and `bookmark`, delegated on each replicated dataset. sanoid, as
  root, takes and prunes the source snapshots, so the account can remove
  nothing.
- **What it is.** syncoid runs a dozen different commands on the source (`zfs`
  and `zpool` queries, the send pipeline, the bookmark), so the account is a
  general unprivileged login, not one pinned to a command. Root on the pulling
  node can log in to the source as that account and read whatever an
  unprivileged user reads there.
- **sshd.** The nodes allow root alone. The source's
  `security_ssh_allowed_users` keeps root and gains the account, limited to the
  pulling node's address, which is derived from that node's
  `network_interfaces`.
- **The key.** The pulling node generates an Ed25519 key pair in a directory of
  its own, apart from root's key, which Proxmox manages. The private key never
  leaves the node. On the source that key alone is authorized for the account,
  with the `restrict` option and the pulling node's address.
- **The host key.** A known hosts file beside the key holds the source's host
  key under its inventory name, read from the source over Ansible's own
  connection, never scanned from the pulling node. Host key checking stays on.
- **The pulling side** runs as root: a receive mounts the replica, and `mount`
  cannot be delegated on Linux (OpenZFS 2.4.4 manual).

## The pull

Each entry has a service and a timer on the pulling node, named after the
replica, so that one failing entry neither stops nor hides the others.

- **Schedule.** Daily at 01:00 UTC, with a missed run caught up at the next
  start. The unit is ordered after the network and after the ZFS mounts, and a
  run is bounded to 12 hours. syncoid refuses a replica that is already
  receiving.
- **syncoid's options.** `--no-sync-snap` (replicate sanoid's snapshots, create
  none), `--no-stream` (the newest snapshot only), `--create-bookmark`,
  `--no-rollback` (never roll the replica back), `--no-privilege-elevation` (no
  sudo on the source), `--compress=none` (a local network), `--sshkey` with the
  key, and `--sshoption` for the known hosts file and for `IdentitiesOnly`, so
  that root's own key is not offered. Never `--force-delete` nor
  `--delete-target-snapshots`: only sanoid's pruning removes anything from a
  replica.
- **The bookmark check.** After syncoid, whatever its exit status, the run
  compares the replica's newest snapshot with the source by GUID. When the
  source has that snapshot and no bookmark of it, the run creates the bookmark,
  named after the snapshot: syncoid 2.2.0 skips it on a run that resumed a
  transfer or found nothing to send. When the source has neither, the check
  fails; a replica with no snapshot yet has nothing to check. The run fails when
  syncoid or the check does.

What each state does (syncoid 2.2.0):

| State                                                                                                                 | Outcome                                                                                                    |
| :-------------------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------- |
| First run                                                                                                             | A full send of the newest snapshot creates the replica. Before the source's first snapshot, the run fails. |
| Daily run                                                                                                             | An incremental send from the replica's newest snapshot.                                                    |
| Pulling node off for longer than the source keeps snapshots                                                           | An incremental send from the bookmark.                                                                     |
| Transfer interrupted                                                                                                  | The next run resumes it. If its source snapshot is gone, the partial receive is discarded and sent again.  |
| Source unreachable, or its pool not imported                                                                          | The run fails; the replica is untouched.                                                                   |
| The replica's newest snapshot has no base on the source (a snapshot taken by hand on the replica, a bookmark removed) | The run fails every day until the operator rolls the replica back to a snapshot that has one.              |
| No common snapshot or bookmark, or the source dataset was recreated                                                   | The run fails and keeps the replica, which may be the only copy. Re-seeding is the operator's decision.    |
| Pulling node reinstalled                                                                                              | Its run generates a key and authorizes it; the imported pool brings the replicas and the pull goes on.     |
| Source node reinstalled                                                                                               | Its host key changes: the pull fails on the key until the pulling node's run reads the new one.            |

## Monitoring

The pool status collector of the monitoring role, which runs every quarter of an
hour on each node and catches up after a start, gains the series, each with a
`dataset` label:

| Series                                                     | On           | Value                                                |
| :--------------------------------------------------------- | :----------- | :--------------------------------------------------- |
| `zfs_replication_source_newest_snapshot_timestamp_seconds` | Source       | Creation time of the newest sanoid snapshot          |
| `zfs_replication_source_newest_bookmark_timestamp_seconds` | Source       | Creation time of the newest bookmark                 |
| `zfs_replica_newest_snapshot_timestamp_seconds`            | Pulling node | Creation time of the replica's newest snapshot       |
| `zfs_replication_snapshots`                                | Both         | Count of all snapshots of the dataset or the replica |
| `zfs_replication_snapshots_to_keep`                        | Both         | The declared count                                   |

A bookmark carries the creation time of its snapshot, so the bookmark series is
the age of the replica's content, measured on the node that stays on. A
timestamp is 0 for a dataset with no snapshot or bookmark and for a replica that
does not exist yet. A dataset whose pool is not imported, or that the collector
fails to read, has no series.

The
[Monitoring Alerting specification](./monitoring-alerting.md#617-zfs-replication)
holds the four rules on these series, with their thresholds. sanoid 2.2.0 exits
0 when a snapshot or a destroy fails, so no unit rule sees a source that stopped
taking snapshots or a node that stopped pruning: two of the rules do.

From the declaration of an entry until its first snapshot and its first pull,
the three age rules fire, as a standing warning that the copy does not exist.
`SystemdUnitFailed` and `SystemdUnitFailingRepeatedly` cover the pull units, and
`NodeTextfileStale` the collector. Not covered: the growth of the bookmarks, and
a pull that fails on a pulling node that is never up for two hours, which the
content rule reports after 30 days.

## Decisions

- **Not rsync with snapshots on the target.** It suits the media library, whose
  files stand alone, but not a dataset whose files must agree, which a later
  entry may be; and from an unmounted source it empties the copy.
- **Not pve-zsync.** It would tie the mechanism to Proxmox nodes, where sanoid
  is also in Debian and in nixpkgs, which the lab's other hosts run; and 2.4.0
  has neither resume nor bookmarks.
- **Not a script of the lab's own.** The first send, the resume, a lost base,
  and the pruning would be maintained here for every dataset.
- **Not Proxmox storage replication.** It replicates guest volumes between the
  nodes of a cluster, and the nodes are not one.
- **Not syncoid's own sync snapshots.** The account would need `snapshot` and
  `destroy` on the source, and the newest one pins deleted files there while the
  pulling node is off.
- **Not every intermediate snapshot.** From a bookmark, syncoid then pulls in
  two transfers and bookmarks only after the second, so a pulling node powered
  off between them can be left without a base once the source prunes.
- **Not a push from the source.** Its timer would fail every day that pve2 is
  off.
- **No key in the vault.** It would add a private key to the set every recovery
  depends on, for one that a run regenerates.
- **No wrapper around the account's commands.** It would have to follow every
  command of each syncoid release.
- **Not the existing `tank-hdd/media` dataset.** nas-pve2 exports it writable,
  and a client of the share could change the copy.
- **`tank-hdd` holds the copy, not the library.** The applications that use the
  library run on pve1, and pve2 is not always on.
- **No dataset of its own for the kept media.** It would give the music, the
  books, and the comics a long history at no cost, for a new dataset, a bind
  mount, and new library paths in the applications; they are 26 GB of a library
  of about 330 GB (December 2026).
- **No quota on the container.** The library used between 289 and 613 GB over 60
  days (December 2026), against 3.86 TB free on the pool.

## Assumptions the rollout verifies

The design rests on these. The rollout takes the rows of the
[status table](#implementation-status) in order, the first pull with the Pull
job row, and verifies each assumption before the row that depends on it:

- A non-root account with `send` and `bookmark` delegated can send (a full
  stream, an increment from a bookmark, a resumed one) and bookmark on OpenZFS
  2.4.4, and syncoid needs nothing more on the source.
- A receive into a child of a container with `canmount=off` and `readonly=on`
  creates the replica and mounts it read-only.
- An incremental receive without a rollback is refused when the replica holds a
  snapshot newer than the base.
- A bookmark reports the creation time of its snapshot.
- A delegation follows the UID: an account recreated with the same UID holds it.
- After a first pull that was interrupted and whose source snapshot is gone, the
  next run seeds the replica again without the operator.
- sshd accepts an allowed user limited to an address, and the `restrict` key
  option does not stop syncoid's shared connection.
- The Debian sanoid package ships a timer and units that take and prune every 15
  minutes, in UTC, as upstream's packaging does.
- pve2 runs an OpenZFS release, and `tank-hdd` has the pool features, that
  receive what pve1 sends, resumable streams included.
