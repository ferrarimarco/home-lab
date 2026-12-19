#!/usr/bin/env python3
"""Write the error counts and the last scrub of every ZFS pool as node exporter
textfile metrics, read from zpool status, and the snapshots and the bookmarks
of the datasets that sanoid's configuration names.

Usage: zpool-status-collector.py <output file>
"""

import configparser
import json
import os
import subprocess
import sys
import tempfile

METRICS = {
    "zpool_vdev_errors": "Errors ZFS counted on a device since the pool was imported or cleared.",
    "zpool_data_errors": "Data errors the pool could not repair.",
    "zpool_scrub_errors": "Errors the last finished scrub of the pool found.",
    "zpool_last_scrub_end_timestamp_seconds": "End time of the last finished scrub of the pool.",
    "zfs_replication_source_newest_snapshot_timestamp_seconds": "Creation time of a source's newest sanoid snapshot.",
    "zfs_replication_source_newest_bookmark_timestamp_seconds": "Creation time of a source's newest bookmark.",
    "zfs_replica_newest_snapshot_timestamp_seconds": "Creation time of the newest snapshot of a replica.",
    "zfs_replication_snapshots": "Snapshots of a replicated dataset or of a replica.",
    "zfs_replication_snapshots_to_keep": "Snapshots that sanoid keeps of a replicated dataset or of a replica.",
}

# The replication role renders one section per dataset: one that takes
# snapshots is a replicated dataset, and one that does not is a replica
SANOID_CONFIGURATION_PATH = "/etc/sanoid/sanoid.conf"
SANOID_SNAPSHOT_PREFIX = "autosnap_"


def label(value):
    """Escape a label value for the text exposition format."""
    return value.replace("\\", "\\\\").replace("\n", "\\n").replace('"', '\\"')


def devices(vdevs):
    """Yield every vdev under a pool except the root, which sums its children."""
    for vdev in vdevs.values():
        if vdev["vdev_type"] != "root":
            yield vdev
        yield from devices(vdev.get("vdevs", {}))


def collect(status):
    """Return the samples of each metric as (labels, value) pairs."""
    samples = {name: [] for name in METRICS}
    for pool in status["pools"].values():
        zpool = f'zpool="{label(pool["name"])}"'
        samples["zpool_data_errors"].append((zpool, int(pool["error_count"])))
        for vdev in devices(pool["vdevs"]):
            for error_type in ("read", "write", "checksum"):
                samples["zpool_vdev_errors"].append(
                    (
                        f'{zpool},vdev="{label(vdev["name"])}",type="{error_type}"',
                        int(vdev[f"{error_type}_errors"]),
                    )
                )
        # A pool that was never scrubbed has no scan, and a scrub that is
        # running or was canceled, or a resilver, has no result to report
        scan = pool.get("scan_stats", {})
        if scan.get("function") == "SCRUB" and scan.get("state") == "FINISHED":
            samples["zpool_scrub_errors"].append((zpool, int(scan["errors"])))
            samples["zpool_last_scrub_end_timestamp_seconds"].append(
                (zpool, int(scan["end_time"]))
            )
    return samples


def run(command):
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout


def creation_times(dataset):
    """Return the creation times of the snapshots and of the bookmarks of a
    dataset, each by name."""
    snapshots, bookmarks = {}, {}
    command = ["zfs", "list", "-H", "-p", "-o", "name,creation"]
    command += ["-t", "snapshot,bookmark", "-d", "1", dataset]
    for line in run(command).splitlines():
        name, creation = line.split("\t")
        if name.startswith(f"{dataset}@"):
            snapshots[name.removeprefix(f"{dataset}@")] = int(creation)
        elif name.startswith(f"{dataset}#"):
            bookmarks[name.removeprefix(f"{dataset}#")] = int(creation)
    return snapshots, bookmarks


def collect_replication(samples):
    """Add the samples of the datasets of sanoid's configuration, and return
    whether every dataset was read. A dataset whose pool is not imported gets
    no sample, and neither does one whose section or listing cannot be read;
    one that does not exist counts as one without snapshots."""
    sanoid = configparser.ConfigParser(
        delimiters=("=",), comment_prefixes=("#",), interpolation=None
    )
    # A node that replicates nothing has no configuration
    if not sanoid.read(SANOID_CONFIGURATION_PATH):
        return True
    pools = run(["zpool", "list", "-H", "-o", "name"]).splitlines()
    command = ["zfs", "list", "-H", "-o", "name", "-t", "filesystem"]
    filesystems = run(command).splitlines()
    complete = True
    for dataset in sanoid.sections():
        if dataset.split("/")[0] not in pools:
            continue
        snapshots, bookmarks = {}, {}
        try:
            takes_snapshots = sanoid.getboolean(dataset, "autosnap")
            to_keep = sanoid.getint(dataset, "daily")
            if dataset in filesystems:
                snapshots, bookmarks = creation_times(dataset)
        except (configparser.Error, ValueError, subprocess.CalledProcessError) as error:
            print(f"Cannot read {dataset}: {error}", file=sys.stderr)
            complete = False
            continue
        labels = f'dataset="{label(dataset)}"'
        if takes_snapshots:
            taken = [
                creation
                for name, creation in snapshots.items()
                if name.startswith(SANOID_SNAPSHOT_PREFIX)
            ]
            samples["zfs_replication_source_newest_snapshot_timestamp_seconds"].append(
                (labels, max(taken, default=0))
            )
            samples["zfs_replication_source_newest_bookmark_timestamp_seconds"].append(
                (labels, max(bookmarks.values(), default=0))
            )
        else:
            samples["zfs_replica_newest_snapshot_timestamp_seconds"].append(
                (labels, max(snapshots.values(), default=0))
            )
        samples["zfs_replication_snapshots"].append((labels, len(snapshots)))
        samples["zfs_replication_snapshots_to_keep"].append((labels, to_keep))
    return complete


def render(samples):
    lines = []
    for name, help_text in METRICS.items():
        if samples[name]:
            lines.append(f"# HELP {name} {help_text}")
            lines.append(f"# TYPE {name} gauge")
            lines.extend(
                f"{name}{{{labels}}} {value}" for labels, value in samples[name]
            )
    return "".join(f"{line}\n" for line in lines)


def main():
    output_path = sys.argv[1]
    samples = collect(json.loads(run(["zpool", "status", "--json", "--json-int"])))
    # A configuration or a listing that cannot be read leaves the pools to write
    try:
        complete = collect_replication(samples)
    except (configparser.Error, subprocess.CalledProcessError) as error:
        print(f"Cannot read the replicated datasets: {error}", file=sys.stderr)
        complete = False
    metrics = render(samples)
    # The node exporter must never read a partial file: write beside the
    # destination and rename
    with tempfile.NamedTemporaryFile(
        "w", dir=os.path.dirname(output_path), prefix=".zpool-status-", delete=False
    ) as output_file:
        try:
            output_file.write(metrics)
            output_file.flush()
            os.fchmod(output_file.fileno(), 0o644)
            os.replace(output_file.name, output_path)
        except BaseException:
            os.unlink(output_file.name)
            raise
    # After the write: the unit fails, and the series that were read are current
    if not complete:
        sys.exit(1)


if __name__ == "__main__":
    main()
