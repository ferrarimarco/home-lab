# Design Spec: ZFS Dataset Replication

## Implementation Status

| Component / Feature    | Status                | Details                                                                                                                                                                                                            |
| :--------------------- | :-------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Dataset properties** | **Fully Implemented** | The `properties` of a `zfs_datasets` entry in the disks role, and the replica container that needs them ([replica](#the-replica)).                                                                                 |
| **Source snapshots**   | **Fully Implemented** | sanoid on the source node snapshots each replicated dataset ([snapshots](#snapshots-and-retention)).                                                                                                               |
| **Pull access**        | **Fully Implemented** | An unprivileged account on both nodes, with the ZFS permissions delegated to it on each ([access](#access)).                                                                                                       |
| **Pull job**           | **Fully Implemented** | syncoid on the pulling node, one unit and timer per replica ([the pull](#the-pull)).                                                                                                                               |
| **Replica retention**  | **Fully Implemented** | sanoid on the pulling node prunes the replicated snapshots ([snapshots](#snapshots-and-retention)).                                                                                                                |
| **Monitoring**         | **Fully Implemented** | The replication series of the pool status collector on each node ([monitoring](#monitoring)); the rules are a row of the Monitoring Alerting specification.                                                        |
| **Operations guide**   | **Fully Implemented** | The [ZFS replication guide](../guides/operations/zfs-replication.md): read a replica, recover a file, repair a broken chain, re-seed, retire a replica, remove old bookmarks, serve a replica as the live dataset. |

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
specification describes. The library is replaceable, but getting it back takes
days of work, which the copy saves. An entry replicates one dataset, not its
children.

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
both nodes, from a playbook of its own that targets the Proxmox nodes and that
the main playbook imports after the disk setup. A source dataset has one entry
in the whole inventory, and the role fails on a second: the source retention and
the content age of [monitoring](#monitoring) assume one pulling node per
dataset. A source node has one pulling node, and the role fails on a second: the
account authorizes one key. No node is both a source and a pulling node, and the
role fails on one that is: both sides use the same account, so a login from its
pulling node could read the node's own private key and go on to its sources. The
key outlives its entry, so the operator removes it before a node that pulled
becomes a source. The role also fails on a source dataset that does not exist:
sanoid 2.2.0 exits 0 then, which would leave the report to the snapshot rule of
[monitoring](#monitoring).

Each node's own run converges what the inventory alone determines, read from the
`zfs_replicas` of every host: on both sides, the account and its delegation; as
a pulling node, the container, the key pair, the sanoid sections of its
replicas, and the pull units; as a source, the sanoid sections of the datasets
it sources and the allowed login. The source side therefore converges while the
pulling node is off. Two things need both nodes, and the pulling node's run does
them by delegation: it authorizes its public key on the source, in place of any
key it held before, and reads the source's host key. With the source
unreachable, the pulling node's run fails there, and Ansible leaves that node
out of the later plays of a full run. The first application runs the source
node, then the pulling node.

An `absent` entry stops the replication: its units, its sanoid sections, and its
series go, and so does the allowed login once no entry names the source. The
replica, the snapshots on both nodes, the bookmarks, the delegations, the
accounts, and the key stay, because deleting a copy is the operator's act. The
snapshots left on the source keep holding the files deleted after them until the
operator destroys them.

## Snapshots and retention

sanoid (2.2.0, the Debian package) manages the snapshots on both nodes, with one
section per declared dataset and nothing pool-wide. The package's timer takes
and prunes every 15 minutes, in UTC. In every section the hourly, weekly,
monthly, and yearly counts are zero, since its defaults keep 48 hourly and 6
monthly snapshots.

- **On the source** sanoid takes one snapshot a day, at its first run after
  23:59 UTC (its default hour; the node role keeps the nodes' clocks on UTC), or
  at once for a dataset that has none. It keeps `source_snapshots_to_keep`: two
  leave a margin of one missed night. A deleted file keeps its space on the
  source until the last of them that holds it is pruned.
- **Each pull brings one snapshot,** the newest on the source, in a single
  transfer. syncoid 2.2.0 takes the newest whatever its name, so a snapshot
  taken by hand on the source is replicated too; sanoid prunes only its own, and
  the operator removes that one on both nodes once a pull has brought a later
  one ([states](#the-pull)).
- **On the pulling node** sanoid takes no snapshot of a replica and keeps
  `replica_snapshots_to_keep`. It removes a snapshot only when it is older than
  that many days and more than that many exist, so the count is of pulls, not of
  days: a node that returns after a long absence keeps its newest ones, the base
  of the next pull included.
- **Bookmarks.** After each pull the replica's newest snapshot has a bookmark of
  the same name on the source. A bookmark holds no data, so the source prunes
  its snapshots however long the pulling node is off, without pinning deleted
  files and without losing the base. syncoid 2.2.0 takes a bookmark as the base
  only when the two nodes have no snapshot in common. It never removes a
  bookmark and the account cannot: they accumulate, one per pull.

## The replica

- **The container.** Replicas are direct children of one dataset per pulling
  node, `tank-hdd/replicas` on pve2, with `canmount=off` and `readonly=on`. No
  guest binds it and no share exports it, so the
  [three declarations of a share](./nas-lxc-container.md#51-adding-per-host-shares)
  do not apply to it. Each replica inherits `readonly`, which an incremental
  receive depends on: it needs a target unchanged since its last snapshot.
- **What a source cannot plant.** The container on pve2 also has `setuid=off`
  and `devices=off`, which each replica inherits: a setuid program or a device
  node in what a source sends is inert on the pulling node, where the account
  that handles the stream is a local login.
- **Who creates what.** The disks role creates the container, through a
  `properties` map on its `zfs_datasets` entry: the role sets the properties at
  creation and fails afterwards on a value that differs, as it does for a mount
  point. The values are quoted strings, since YAML reads a bare `off` as a
  boolean, and the role fails on any other type. An entry with `canmount: "off"`
  declares no mount point, and the role neither asserts nor owns one for it. The
  first pull creates the replica and mounts it, and the role fails on a
  `replica_dataset` that is not a direct child of a dataset declared with those
  two properties.
- **Names.** A replica is named after the source node, pool, and dataset, joined
  with hyphens. syncoid creates only the last dataset of a path, and `canmount`
  is not inherited, so a nested path would need every level declared and set.
- **Reading it.** A replica is mounted read-only under the container's path, and
  each retained snapshot is readable under `.zfs/snapshot` inside it.

## Access

- **The account.** `zfs-pull` on both nodes: a system account with a shell, no
  password, and no sudo. Its UID is fixed in the role, so that the account of a
  reinstalled node keeps the delegations its pools hold. sanoid, as root, takes
  and prunes the snapshots on both nodes, so the account can remove nothing.
- **Its files.** Root owns the account's home directory, its authorized keys,
  its public key, and the directory of its key pair, and the account reads them.
  Every run works there as root: in a directory of its own, the account could
  leave a symbolic link, and the run would give it the file that the link points
  to.
- **Its ZFS rights.** On the source, `send` and `bookmark`, delegated on each
  replicated dataset and its descendents: ZFS checks a snapshot against what the
  descendents grant, and an account with `send` on the dataset alone sends
  nothing (OpenZFS 2.4.4). On the pulling node, `receive:append`, `create`, and
  `mount`, delegated on the replica container: `receive:append` is the receive
  that cannot be forced over what a replica holds, and both it and `create`
  require `mount` (OpenZFS 2.4.4 manual). With these the account receives into
  the container's children, and it can neither destroy nor snapshot a dataset,
  nor set a property.
- **What it is.** syncoid runs a dozen different commands on the source (`zfs`
  and `zpool` queries, the send pipeline, the bookmark), so the account is a
  general unprivileged login, not one pinned to a command. The account on the
  pulling node, and root there, can log in to the source as that account and
  read whatever an unprivileged user reads there.
- **sshd.** The nodes allow root alone, in the main configuration file, which
  the node role owns. On the source, the role adds a file of its own to sshd's
  configuration directory, which allows the account from the pulling node's
  address, derived from the one entry of that node's `network_interfaces` with
  both an interface name and an address: sshd 10.0p2 adds up the allowed users
  of the files it reads. The file also names the user the run logs in as, so
  that it can never narrow the policy to the account.
- **The key.** The pulling node generates an Ed25519 key pair for the account,
  apart from root's key, which Proxmox manages. The private key never leaves the
  node. On the source that key alone is authorized for the account, with the
  `restrict` option and the pulling node's address.
- **The host key.** A known hosts file beside the key holds the source's host
  key under its inventory name, read from the source over Ansible's own
  connection, never scanned from the pulling node. Host key checking stays on.
- **Root on the pulling node** runs two commands in a pull, each on one replica
  and neither on what the source sends: the mount of a replica after its first
  receive, since Linux leaves mounting to root whatever is delegated (OpenZFS
  2.4.4 manual), and the discard of an interrupted receive whose source snapshot
  is gone, which takes `destroy`. The SSH client, syncoid, and its pipeline run
  as the account.

## The pull

Each entry has a service and a timer on the pulling node, named after the last
component of the replica's name, so that one failing entry neither stops nor
hides the others. The role fails on a dataset name with a character other than a
letter, a digit, or one of `_.:-`: ZFS also accepts a space, which the command
line of the unit would split. The service starts as root and runs syncoid and
the bookmark check as the account. The role enables the timer and never starts
the service: the first pull waits for the timer or for the operator.

- **Schedule.** Daily at 01:00 UTC, with a missed run caught up at the next
  start. The unit is ordered after the network and after the ZFS mounts, and a
  run is bounded to 12 hours. syncoid refuses a replica that is already
  receiving.
- **syncoid's options.** `--no-sync-snap` (replicate sanoid's snapshots, create
  none), `--no-stream` (the newest snapshot only), `--create-bookmark`,
  `--no-rollback` (never roll the replica back), `--no-privilege-elevation` (no
  sudo on either node), `--recvoptions=u` (no mount by the receive, which the
  account cannot do), `--compress=none` (a local network), `--sshkey` with the
  key, and `--sshoption` for the known hosts file and for `IdentitiesOnly`, so
  that no other key is offered. Never `--force-delete` nor
  `--delete-target-snapshots`: only sanoid's pruning removes anything from a
  replica.
- **The discard.** When syncoid reports that the source snapshot of an
  interrupted transfer is gone, the run discards the partial receive as root and
  runs syncoid once more: syncoid 2.2.0 attempts the discard itself, which the
  account cannot do.
- **The mount.** After syncoid, the run mounts, as root, a replica that has a
  snapshot and is not mounted: until a receive completes, a replica is the
  remains of an interrupted one. The unit has no mount namespace of its own,
  which would keep the mount from the host.
- **The bookmark check.** After syncoid, whatever its exit status, the run
  compares, as the account, the replica's newest snapshot with the source by
  GUID. When the source has that snapshot and no bookmark of it, the run creates
  the bookmark, named after the snapshot: syncoid 2.2.0 skips it on a run that
  resumed a transfer or found nothing to send. When the source has neither, the
  check fails; a replica with no snapshot yet has nothing to check. The run
  fails when syncoid or the check does.
- **The journal.** Every transfer carries a warning from mbuffer that `HOME` is
  not set: the unit sets none, so the pipeline has no home directory to read or
  write.

What each state does (syncoid 2.2.0):

| State                                                                                                                                                                       | Outcome                                                                                                                                                                                                                                    |
| :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| First run                                                                                                                                                                   | A full send of the newest snapshot creates the replica, which the run mounts. Before the source's first snapshot, the run fails.                                                                                                           |
| Daily run                                                                                                                                                                   | An incremental send from the replica's newest snapshot.                                                                                                                                                                                    |
| Pulling node off for longer than the source keeps snapshots                                                                                                                 | An incremental send from the bookmark.                                                                                                                                                                                                     |
| The source lost the replica's newest snapshot and keeps an older one that the replica also has (a snapshot destroyed by hand on the source: sanoid prunes the oldest first) | syncoid sends from the older snapshot, and the receive refuses a base that is not the replica's newest. The run fails, and the operator sends from the bookmark by hand, as the account, or rolls the replica back to the common snapshot. |
| Transfer interrupted                                                                                                                                                        | The next run resumes it. If its source snapshot is gone, the run discards the partial receive and sends again. A run that the operator stops leaves the unit failed, as a stopped oneshot is, until the next one succeeds.                 |
| Source unreachable, or its pool not imported                                                                                                                                | The run fails; the replica is untouched.                                                                                                                                                                                                   |
| A snapshot taken by hand on the replica                                                                                                                                     | The pulls go on: the replica's data is unchanged since the base. A run that finds that snapshot as the replica's newest fails at the bookmark check, until a pull brings a newer one. sanoid does not prune it: the operator removes it.   |
| The replica's newest pulled snapshot has no base on the source (its snapshot pruned and its bookmark removed)                                                               | The run fails every day until the operator rolls the replica back to a snapshot that has one.                                                                                                                                              |
| No common snapshot or bookmark, or the source dataset was recreated                                                                                                         | The run fails and keeps the replica, which may be the only copy. Re-seeding is the operator's decision.                                                                                                                                    |
| Pulling node reinstalled                                                                                                                                                    | Its run recreates the account, generates a key, and authorizes it; the imported pool brings the replicas and the account's delegation, and the pull goes on.                                                                               |
| Source node reinstalled                                                                                                                                                     | Its host key changes: the pull fails on the key until the pulling node's run reads the new one.                                                                                                                                            |

## Monitoring

The pool status collector of the monitoring role, which runs every quarter of an
hour on each node and catches up after a start, writes the series, each with a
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
timestamp is 0 for a dataset with no snapshot or bookmark, and for one that does
not exist in an imported pool, as a replica before its first pull. A dataset
whose pool is not imported has no series. Neither has one whose section or
listing the collector fails to read: its run then writes the other series and
fails, and a configuration that it cannot parse leaves the series of the pools
alone. The collector takes the datasets and their counts from sanoid's
configuration on its node, where a section that takes snapshots is a source and
one that does not is a replica, so the series of an entry come and go with its
sections.

The
[Monitoring Alerting specification](./monitoring-alerting.md#617-zfs-replication)
holds the four rules on these series, with their thresholds. sanoid 2.2.0 exits
0 when a snapshot or a destroy fails, so no unit rule sees a source that stopped
taking snapshots or a node that stopped pruning: two of the rules do.

From the declaration of an entry until its first snapshot and its first pull,
the three age rules fire, as a standing warning that the copy does not exist.
`SystemdUnitFailed` and `SystemdUnitFailingRepeatedly` cover the pull units and
a run of the collector that fails, and `NodeTextfileStale` a collector that
stopped. Not covered: the growth of the bookmarks, and a pull that fails on a
pulling node that is never up for two hours, which the content rule reports
after 30 days.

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
- **Not a pull as root.** The SSH client, syncoid, and its pipeline would handle
  what the source sends with every right on the pulling node; the account leaves
  root two local commands.
- **No `destroy` for the account.** The account that handles what the source
  sends could then remove the copy; root discards an interrupted receive
  instead.
- **Not the node role's allowed users for the login.** The pulling node's
  address would be computed in the inventory, for the node role and again for
  its tests, and the replication playbook alone would not converge the login.
- **No key in the vault.** It would add a private key to the set every recovery
  depends on, for one that a run regenerates.
- **No wrapper around the account's commands.** It would have to follow every
  command of each syncoid release.
- **Not the existing `tank-hdd/media` dataset.** nas-pve2 exports it writable,
  and a client of the share could change the copy.
- **`tank-hdd` holds the copy, not the library.** The applications that use the
  library run on pve1, and pve2 is not always on.
- **No dataset of its own for the kept media.** It would give the media that
  stays in the library a long history at no cost, for a new dataset, a bind
  mount, and new library paths in the applications. That media is 393 GB of a
  library of about 720 GB (December 2026), and shares its history: the replica's
  count of pulls, whose span follows how often the pulling node is powered on.
- **No quota on the container.** The library used between 292 and 724 GB over 60
  days (December 2026), against 3.86 TB free on the pool.
- **`tank-hdd` keeps its pool features.** It lacks three that `rpool-usb-2` has
  (`block_cloning_endian`, `dynamic_gang_header`, `physical_rewrite`), and
  receives what pve1 sends without them, a resumed transfer included: both nodes
  run OpenZFS 2.4.4.
