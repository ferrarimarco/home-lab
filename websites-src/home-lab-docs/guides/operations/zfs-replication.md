# ZFS replication

This guide describes how to read, repair, and retire the replicas of the
[ZFS Dataset Replication specification](../../architecture/zfs-replication.md),
which lists the replicated datasets and describes the units, the account, and
what each state of a pull does. The commands run as root on the node they name,
reached as the [Linux administration notes](./linux-administration.md) describe.
In them `<source>` is a replicated dataset, `<replica>` its replica, and
`<unit>` its pull unit: `zfs-replication-pull-` followed by the last component
of the replica's name. What a command does and prints is that of OpenZFS 2.4.4.

## Read the state

- **Snapshots and bookmarks.** A snapshot has the same GUID on both nodes and in
  its bookmark, so the GUID tells what the two nodes have in common:

    ```shell
    zfs list -o name,guid,creation -t snapshot,bookmark -s creation -d 1 <dataset>
    ```

    The base of the next pull is the replica's newest snapshot: the source has
    to hold a snapshot or a bookmark with its GUID.

- **Pulls.** On the pulling node, `journalctl -u <unit>.service` has the runs
  and `systemctl list-timers 'zfs-replication-pull-*'` the next ones.
  `systemctl start <unit>.service` pulls now: it waits for the run and fails
  when the run does.
- **Snapshots of the source.** On the source, `journalctl -u sanoid.service`.
- **Series and alerts.** The
  [monitoring section](../../architecture/zfs-replication.md#monitoring) of the
  specification defines the series, and the
  [Monitoring Alerting specification](../../architecture/monitoring-alerting.md#617-zfs-replication)
  the rules on them.

## Read a replica and recover a file

A replica is mounted read-only on the pulling node, at `/<replica>`. Each of its
snapshots is a directory under `.zfs/snapshot` inside it, which `ls -a` does not
list. The source has the same directory for the snapshots it still keeps: look
there first, since the file is then a `cp -a` away on the same node.

The replication account only reads the source, so nothing copies a file back
between the nodes. Copy it through the control machine, from the replica or from
one of its snapshots:

```shell
ssh root@<pulling node> \
  'tar -C "/<replica>/.zfs/snapshot/<snapshot>" --numeric-owner -cf - "<path>"' |
  ssh root@<source node> 'tar -C "<directory>" --numeric-owner -xpf -'
```

The path is relative to the snapshot, and the copy keeps the numeric owner, the
mode, and the modification time of each file.

## Repair a broken chain

A pull that sends from a snapshot other than the replica's newest fails with
`cannot receive incremental stream: destination <replica> has been modified since most recent snapshot`.
One that leaves the replica's newest snapshot without a snapshot or a bookmark
on the source ends with
`has neither a snapshot nor a bookmark on <source host>: the next pull has no base`.
Compare the GUIDs of the two nodes, then:

- **Send from the bookmark,** when the source has a bookmark of the replica's
  newest snapshot and no longer the snapshot. On the pulling node, as the
  account and with its key, as the pull does, with the `source_host` of the
  entry as `<source host>`, the name that the known hosts file holds:

    ```shell
    as_account() {
      setpriv --reuid=zfs-pull --regid=zfs-pull --init-groups -- "${@}"
    }
    as_account ssh -i /etc/zfs-replication/id_ed25519 \
      -o UserKnownHostsFile=/etc/zfs-replication/known_hosts \
      -o IdentitiesOnly=yes zfs-pull@<source host> \
      "zfs send -i '<source>#<bookmark>' '<source>@<newest snapshot>'" |
      as_account zfs receive -u <replica>
    ```

    Then start the unit: it finds nothing to send and creates the bookmark of
    the snapshot that the send brought.

- **Roll the replica back,** when the source has neither: to the newest of the
  replica's snapshots whose GUID the source still has, as a snapshot or as a
  bookmark.

    ```shell
    zfs rollback -r <replica>@<snapshot>
    ```

    The command destroys the replica's later snapshots: without `-r` it lists
    them and refuses. The replica stays mounted and read-only. Then start the
    unit.

## Re-seed a replica

When the two nodes have nothing in common, the pull fails and keeps the replica.
To start over, on the pulling node:

1. Move the replica aside: `zfs rename <replica> <replica>-old`. It stays
   mounted and read-only under its new name, and it has no sanoid section, so
   nothing prunes it and no series reports it. The series of the replica report
   no snapshot until the pull ends, so `ZfsReplicaStale` fires:
   [silence it](./monitoring.md#planned-downtime) for the transfer.
2. Start the unit, whose run is then a first pull: a full send into a new
   replica, within the unit's time limit.
3. Compare the new replica with the old one, then destroy the old one:
   `zfs destroy -nv -r <replica>-old`, then the same without `-nv`.

The pool holds both copies in the meantime. Without the space for two, destroy
the replica first, and have no copy on the pulling node until the pull ends.

## Remove snapshots, bookmarks, and replicas

- **A snapshot.** `zfs destroy -nv <dataset>@<snapshot>` prints what the command
  would destroy and reclaim; run it again without `-nv`. Remove a snapshot taken
  by hand, which
  [a pull replicates](../../architecture/zfs-replication.md#snapshots-and-retention),
  on both nodes, and on neither before a pull has brought a later one: until
  then it is the base of the next pull.
- **A bookmark.** `zfs destroy <source>#<bookmark>`. The command has no dry run
  for a bookmark (`dryrun is not supported with bookmark`). Nothing removes the
  [bookmarks that the pulls create](../../architecture/zfs-replication.md#snapshots-and-retention):
  keep the one with the GUID of the replica's newest snapshot.
- **A replica.** `zfs destroy -nv -r <replica>` lists the replica and its
  snapshots; run it again without `-nv`. Without `-r` the command refuses a
  dataset that has snapshots.

## Retire a replica

Set `state: absent` on the entry and apply the replication playbook
(`zfs-replication.yaml`, through
[`scripts/run-ansible.sh`](../development/operational-scripts.md)) to both
nodes. The role stops the replication, and the
[declaration section](../../architecture/zfs-replication.md#declaration) of the
specification lists what it leaves. Of that, the copies are removed by hand, as
the section above describes: the replica on the pulling node, and on the source
the snapshots, which hold the files deleted after them, and the bookmarks. The
delegations, the accounts, and the key stay, and that section says when the key
has to go.

## Serve a replica as the live dataset

After the loss of a source, its replica becomes the dataset, on the pulling
node:

1. Set `state: absent` on the entry and apply the replication playbook to the
   pulling node, so that no unit pulls into the dataset.
2. Move the replica out of the container: `zfs rename <replica> <pool>/<name>`.
   It is mounted again at its new path, with its snapshots and with the
   properties of its new parent in place of the container's: writable, and with
   `setuid` and `devices` at their defaults.
3. Declare it as a dataset of the node and as a share, with the
   [three declarations of a share](../../architecture/nas-lxc-container.md#51-adding-per-host-shares).

A replication in the other direction is a new entry, under the constraints of
the declaration section of the specification.
