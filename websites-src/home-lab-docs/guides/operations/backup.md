# Backup operations

Procedures for the restic backups of the Debian workload hosts and of the
Proxmox nodes: inspecting a repository, restoring, running the drill, repairing.
The [Backups specification](../../architecture/backups.md) describes what is
backed up, where, and what each check proves. The
[last section](#the-secret-files-of-the-checkout) covers the backup of the
checkout's secret files, which runs on the workstation.

## Where things are

Every host runs its restic jobs the same way, through the backup role: the
Debian restic package, the job script and one root-only environment file per job
(repository, password, backup set, drill settings) under
`/etc/ferrarimarco-home-lab/restic/`, the job's backup and drill units and
timers, and an exporter service per job. On the Debian workload hosts the
`restic-backup-workloads` job has its repository at
`/media/backup-0/<host>/restic-backup-workloads` on the nas-pve1 `backups`
share, with the drill's scratch directory next to it; the share mount must be up
for every operation below, and the units require it. On the Proxmox nodes the
`restic-backup-nas-state` job backs up the NAS containers' state directories to
a repository on the node's own backups dataset (pve1:
`/rpool-sata/backups/pve1/restic-backup-nas-state`). The job's textfile metrics
(`restic-<job>.prom` in the node exporter textfile directory:
`/var/lib/node_exporter/textfile_collector` on the Debian hosts,
`/var/lib/prometheus/node-exporter` on the nodes) carry the repository identity,
the last completed run, the read cycle length, the last success of each step
(`backup`, `check`, `check-read-data` with its group, `prune`, `restore-drill`),
and the drill's file count.

Shorthand used below, run as root on the host (`sudo -i` on the Debian hosts),
with the job name in `RESTIC_JOB`:

```shell
RESTIC_JOB=restic-backup-workloads
restic_run() {
  sh -c 'set -a; . /etc/ferrarimarco-home-lab/restic/'"${RESTIC_JOB}"'.env; exec restic "$@"' restic "$@"
}
```

## Inspect a repository

```shell
restic_run snapshots
restic_run ls latest /etc/ferrarimarco-home-lab/<stack>
restic_run find <file name>
restic_run stats latest --mode restore-size
```

## Restore

An in-place restore is a recovery action: it overwrites live state with the
snapshot's content (qBittorrent's state on hl01 was rolled back by four hours on
2026-10-14 by a restore run as a rehearsal). Rehearsals, inspections, and checks
of the restore path always target the scratch directory next to the repository,
as the drill does; the playbook's dry run proves the command, not the outcome,
and is no substitute for a scratch restore.

### In place, through the playbook

`restore-workloads.yaml` restores a stack's two state trees on a Debian host
from a snapshot through the job script's restore mode, run by `systemd-run` with
the job's environment file. It is a dry run unless told otherwise: the dry run
lists what the restore would write and changes nothing.

```shell
# Dry run: what restoring qBittorrent's state on hl01 from the latest snapshot would do
ADDITIONAL_ANSIBLE_FLAGS="-e restore_hosts=hl01.edge.lab.ferrari.how -e restore_stack=qbittorrent -e restore_compose_stack=media-stack -e restore_compose_service=qbittorrent-nox" \
  ANSIBLE_PLAYBOOK_FILE_NAME="restore-workloads.yaml" scripts/run-ansible.sh

# The real restore: stops the service, restores both trees, starts the service
ADDITIONAL_ANSIBLE_FLAGS="-e restore_hosts=hl01.edge.lab.ferrari.how -e restore_stack=qbittorrent -e restore_compose_stack=media-stack -e restore_compose_service=qbittorrent-nox -e restore_apply=true" \
  ANSIBLE_PLAYBOOK_FILE_NAME="restore-workloads.yaml" scripts/run-ansible.sh
```

Variables:

- `restore_hosts` (required): the target host; the play refuses to run without
  it, so a restore never fans out.
- `restore_stack` (required unless `restore_paths` is given): the state
  directory name.
- `restore_compose_stack`, `restore_compose_service`: the Compose project and
  service that run that state when they differ from the directory name
  (qBittorrent's state belongs to the `qbittorrent-nox` service of
  `media-stack`); only that service is stopped and started.
- `restore_snapshot`: an ID or `latest`.
- `restore_source_host`: an inventory host whose repository to use, for a host
  that lost its own; the playbook writes that host's repository and password
  (from its job declaration and the shared vault) to a temporary root-only
  environment file, which the run loads instead of the local job's.
- `restore_paths`: a JSON list of paths to restore in place instead of a stack's
  trees, for state outside the stacks: no service is stopped or started.
- `restore_services_to_restart`: a JSON list of systemd units restarted after a
  real restore in either mode (`ssh` after the host keys).
- `restore_apply`: `true` for the real restore.

The host's SSH identity, which the job backs up with the state trees, returns to
a re-imaged host this way (dry run first, then with `restore_apply=true`):

```shell
ADDITIONAL_ANSIBLE_FLAGS="-e restore_hosts=raspberrypi2.edge.lab.ferrari.how -e '{\"restore_paths\": [\"/etc/ssh/ssh_host_rsa_key\", \"/etc/ssh/ssh_host_rsa_key.pub\", \"/etc/ssh/ssh_host_ecdsa_key\", \"/etc/ssh/ssh_host_ecdsa_key.pub\", \"/etc/ssh/ssh_host_ed25519_key\", \"/etc/ssh/ssh_host_ed25519_key.pub\", \"/home/pi/.ssh\"], \"restore_services_to_restart\": [\"ssh\"]}'" \
  ANSIBLE_PLAYBOOK_FILE_NAME="restore-workloads.yaml" scripts/run-ansible.sh
```

Only the host key files come back from `/etc/ssh`, not the directory: an older
release's `sshd_config` and `moduli` must not return, and the node role renders
the SSH configuration. The user's `.ssh` directory comes back whole, with the
authorized lab key and the known hosts (the router's host key among them); the
restored `authorized_keys` replaces the fresh system's, which is safe because
the bootstrap playbook puts the same lab key, the one the control machine
authenticates with, in both.

A state tree absent from the snapshot is skipped; the two trees are restored
independently. The restore log is printed at the end. Blast radius: the service
is stopped for the duration, and the restore overwrites the two subtrees with
the snapshot's content without deleting files that exist only on the host.
Verify through the service's own interface afterwards.

### For inspection, through the script

The restore mode takes the snapshot, the path within it, the target, and whether
it is a dry run (the default). The space guard refuses a restore when the
target's filesystem has less free space than the restore size plus 20 percent of
it, and the file count is checked against the snapshot listing (equal into an
empty target, at least the listing in place). The run goes through
`systemd-run`, which reads the same environment file the units read, so the
guards apply; the textfile directory is unset so that the run writes no job
metrics:

```shell
systemd-run --wait --pipe --collect --quiet --unit "${RESTIC_JOB}-restore" \
  --property EnvironmentFile=/etc/ferrarimarco-home-lab/restic/"${RESTIC_JOB}".env \
  --property CacheDirectory=restic \
  --property UnsetEnvironment=RESTIC_TEXTFILE_COLLECTOR_DIRECTORY \
  --setenv RESTIC_RESTORE_SNAPSHOT=latest \
  --setenv RESTIC_RESTORE_INCLUDE=/etc/ferrarimarco-home-lab/<stack> \
  --setenv RESTIC_RESTORE_TARGET=/media/backup-0/<host>/restore-drill-restic-backup-workloads \
  --setenv RESTIC_RESTORE_DRY_RUN=false \
  /etc/ferrarimarco-home-lab/restic/entrypoint.sh
```

Leave `RESTIC_RESTORE_DRY_RUN` at its default to list what the restore would
write. The drill's scratch directory (`restore-drill-<job>` next to the
repository) is the ready-made target; empty it afterwards, or the next drill
empties it first. A full inspection restore (17 GB on hl01) needs a scratch
filesystem with room for it. On a node, a restore in place of a NAS container's
state directory (`RESTIC_RESTORE_TARGET=/`, the include being the state
directory) needs the container stopped first (`pct stop <id>`), since Samba,
Syncthing, and Tailscale rewrite their state while running.

### A fresh host after a re-image

In this order: bootstrap, Docker (the container engine playbook), the share
mount (the disks playbook), the backup playbook (it never re-initializes an
existing repository), the job's first [drill](#the-drill) by hand (its timer may
not fire for a month; it reads the repository's latest snapshot, here the last
one from before the re-image, and fails when that snapshot lacks the drill
file), the SSH identity restore above (the host then presents its old host key
again: clear the control machine's known-hosts entry a second time and accept
it), the in-place restore of each stack with the playbook, then the node role
for the stacks. A host that lost its repository as well restores from nothing:
the second-copy item in the
[specs todo list](../../architecture/README.md#backup) exists for that case. A
Proxmox node restores the NAS container's state directories from its own node
job before the container first starts, through the restore mode above.

## The drill

Monthly, on the first Sunday at 03:00 (`<job>-restore-drill.timer`, persistent),
the job restores one secret-free file of the latest snapshot (the job script on
the Debian hosts, a public cached file on the nodes, per job) into the scratch
directory with `--verify`, checks the file count, and empties the directory
before and after. Run it by hand with
`sudo systemctl start <job>-restore-drill.service`, which is also the first step
after deploying a job on a host: `ResticRestoreDrillMissing` fires for a job
that never drilled, `ResticRestoreDrillStale` after 40 days without success. The
job's restic commands wait up to 30 minutes for a repository lock held by
another run.

## The exporter

`<job>-restic-exporter.service` serves the repository's metrics on the job's
port and runs its own structural `restic check` at every refresh (every twelve
hours). It opens the repository at start and exits on a restic error, so it
stays down, and `ResticExporterDown` fires, while the repository is unreachable;
systemd restarts it after a minute, and the share's mount unit starts it when
the share mounts. Its venv is built at start from the requirements file next to
the job script, and the role restarts a unit that started before its venv or its
unit file last changed, so a new exporter release lands with the apply.

On a repository that holds no snapshot yet, the exporter serves the repository
series and no snapshot series, so `ResticMetricsMissing` fires after 30 minutes,
and a first backup shows only at the next refresh. The role starts the exporter
right after it initializes a repository: after a host's first apply, run the job
by hand (`sudo systemctl start <job>.service`), restart the exporter, then run
the drill.

## Re-seed qBittorrent's settings

qBittorrent's settings file (`qBittorrent/qBittorrent.conf` in its configuration
directory) is rendered by the node role as a seed and then owned by the client,
which rewrites it with its own keys. To bring a changed template onto a host
that already has the file: save a copy, stop the client with
`docker compose --file /etc/ferrarimarco-home-lab/media-stack/compose.yaml stop qbittorrent-nox`
(the grace period lets it flush its resume data), move the live file aside, run
the node role for the media stack on the host, start the client the same way,
and compare the file it rewrote against the copy. The torrents and the
categories live in other files and survive; what the re-seed drops is any
setting changed in the web interface that the template does not carry, so read
the copy before deciding.

## Forget a snapshot group

The nightly `restic forget` groups snapshots by host label and tags and keeps
the daily ones within a week of each group's newest snapshot, so a group that
stops receiving snapshots (the Compose-era job of a host switched to the backup
role, which labelled its snapshots with the container's hostname) keeps its last
week forever. The job script forgets and prunes the snapshots named in
`RESTIC_SNAPSHOT_TO_PRUNE`, which is also how the last survivor of a keep policy
goes, since restic never empties a group through a policy. Dry-run first with
the shorthand above, then run the script through the job's environment, as a
restore does; the script prunes without a cache, so restic's warning about a
slow prune is expected:

```shell
# What would go: the IDs of the group, from restic snapshots
restic_run forget --dry-run --no-lock <id> [<id> ...]

sudo systemd-run --wait --pipe --collect --quiet --unit "<job>-forget" \
  --property EnvironmentFile=/etc/ferrarimarco-home-lab/restic/<job>.env \
  --property CacheDirectory=restic \
  --property UnsetEnvironment=RESTIC_TEXTFILE_COLLECTOR_DIRECTORY \
  --setenv "RESTIC_SNAPSHOT_TO_PRUNE=<id> [<id> ...]" \
  /etc/ferrarimarco-home-lab/restic/entrypoint.sh
```

The exporter lists the repository every 12 hours; restart its service
(`<job>-restic-exporter.service`) to see the change on the dashboard at once.

## The media manifest

The media library is replaceable and has no backup: its second copy is the
[replica on pve2](../../architecture/zfs-replication.md#what-a-replica-covers),
and what the backup holds is the list of its files. On hl01 the `media-manifest`
service of the node role lists every file under the media directory of the share
(`/media/data0/media`, downloads included) into
`/var/lib/ferrarimarco-home-lab/media-manifest/media-manifest.tsv`: the path
relative to that directory, the size in bytes, and the modification time in UTC,
tab-separated and sorted by path. The service has no timer of its own: the
host's restic job units want it and are ordered after it, so every backup run,
whether nightly, caught up after a boot, or started by hand, first writes the
list and then takes the snapshot that holds it. A separate timer ahead of the
backup's was tried first and dropped: ordering two units only delays the second
while the first is already queued, and the backup started first in one of two
trials (2026-11-18).

- An empty listing is written like any other, since an emptied library is a
  valid state. When it replaces a manifest that lists files, that manifest is
  first kept beside it as `media-manifest.last-non-empty.tsv`: a share that is
  served empty with that directory present (a dataset that did not mount on the
  node, once something recreated the directory) reads the same from hl01. The
  kept file protects that one transition: it is replaced at the next one, a few
  files reappearing in between included, and a listing that drops to a few files
  without reaching zero keeps nothing.
- A listing that fails (an I/O error, an unreadable or missing directory) fails
  the unit and leaves the manifest as it was. The unit requires the share's
  mount, so it does not run against the bare mount point. Neither stops the
  backup, which only wants the unit; a listing that hangs delays it until the
  unit's ten-minute timeout.
- The `media_manifest_files` gauge in the textfile directory carries the file
  count of the last run, and `MediaManifestShrunk` warns for three days when it
  falls below half of what it was: the signal to save an earlier list while one
  exists.

After a disk loss, the replica holds the library as of its last pull (the
[ZFS replication guide](./zfs-replication.md#serve-a-replica-as-the-live-dataset)
serves it in place of the lost dataset), and the list says what the share held:
read the two files on hl01. When hl01 is gone too, or the files no longer hold
the full list, the workloads repository holds one manifest per daily snapshot,
for the seven days its retention keeps:

```shell
restic_run snapshots
restic_run dump <snapshot> /var/lib/ferrarimarco-home-lab/media-manifest/media-manifest.tsv
```

## Repair

A repository that `restic check` reports as damaged (`ResticCheckFailed`, or a
failed nightly job) must be repaired before any restore: follow the command's
instructions (`restic repair index`, `restic repair snapshots`) and the
[restic troubleshooting chapter](https://restic.readthedocs.io/en/stable/077_troubleshooting.html),
through `restic_run`.

## The secret files of the checkout

`scripts/backup-secrets.sh` backs up the gitignored secret files of the main
checkout to restic repositories outside the lab; its usage text (`--help`) lists
the modes and the files under `config/secrets-backup/`, and the
[Backups specification](../../architecture/backups.md#the-secret-files-of-the-checkout)
holds the decisions. Every command below runs from the main checkout.

### Set up a destination

1. Generate the repository password in a password manager that needs neither the
   workstation nor the lab, and keep a second copy on paper. Write it as the
   only line of `config/secrets-backup/password`, in a directory and a file that
   only their owner can read:

    ```shell
    install --directory --mode 700 config/secrets-backup
    install --mode 600 /dev/null config/secrets-backup/password
    ```

2. For a repository behind an rclone remote, create the remote with
   `nix develop ./config/nix#operations --command rclone config`, with the
   narrowest scope the provider offers (access to the files rclone created, not
   to the whole account).
3. Add a line to `config/secrets-backup/destinations`, a name and the restic
   repository, and store the repository beside the password: the list of
   destinations is inside the backup, so a blank workstation cannot read it
   there.
4. List in `config/secrets-backup/extra-paths` the secret files outside the
   checkout, such as the SSH key pairs.
5. Create the repository, which the backup never does on its own, then run the
   first backup:

    ```shell
    nix develop ./config/nix#operations --command scripts/backup-secrets.sh run <destination> init
    nix develop ./config/nix#operations --command scripts/backup-secrets.sh
    ```

A remote on rclone's built-in OAuth client shares that client's API quota with
every other rclone user. On 2026-11-20 a first backup of under 200 KiB took 15
minutes, ten of them on one request that the provider kept answering with
`403 RATE_LIMIT_EXCEEDED` until a retry went through: the run is slow, not
failed, and its log shows the retries.

### Back up after a change

A script that changes the set warns on exit when a destination has no verified
backup of it, and does not run the backup:

```shell
# What the warning checks, without restic or the network
scripts/backup-secrets.sh status

# Back up to the destinations that are behind, and verify
nix develop ./config/nix#operations --command scripts/backup-secrets.sh

# Read every repository again and compare it with the working copy
nix develop ./config/nix#operations --command scripts/backup-secrets.sh verify
```

The backup first fetches the newest snapshot of the secrets store from pve1,
over SSH with the lab key, as the
[Secrets Management specification](../../architecture/secrets-management.md#backup)
describes. A run that ends with the status of a snapshot that is not fresh has
backed the set up: its last lines say why the fetch left the snapshot behind,
and the next run fetches again.

Run `verify` before an event that may need the backup (a workstation
replacement, a change of the vault password): it is the one mode that reads the
repositories again.

### Restore on a blank workstation

What it needs from outside the backup: the repository password, the repository
of one destination, and access to that destination (for an rclone remote, the
remote created again under the same name).

1. Clone the repository and enter the shell with
   `nix develop ./config/nix#operations`.
2. Restore the latest snapshot into an empty directory that only its owner can
   read, in memory where the system has a runtime directory; restic asks for the
   password:

    ```shell
    RESTORE_DIRECTORY="$(mktemp --directory --tmpdir="${XDG_RUNTIME_DIR:-/tmp}")"
    restic --repo <repository> restore latest --target "${RESTORE_DIRECTORY}" --verify
    ```

3. The snapshot holds every file under its absolute path at the time of the
   backup. Copy the `config` tree of the old checkout over the new one, and the
   other files (the SSH key pairs) back to their paths; restic restored their
   modes:

    ```shell
    cp --archive "${RESTORE_DIRECTORY}/<old checkout path>/config/." config/
    ```

4. Remove the directory, and write `config/secrets-backup/password` again as in
   the setup: the backup does not hold it. Then run `scripts/backup-secrets.sh`:
   a checkout at a new path is a new set, and the workstation has no record yet,
   so the run writes and verifies a snapshot.
