#!/usr/bin/env python3
"""Write the error counts and the last scrub of every ZFS pool as node exporter
textfile metrics, read from zpool status.

Usage: zpool-status-collector.py <output file>
"""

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
}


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
    status = json.loads(
        subprocess.run(
            ["zpool", "status", "--json", "--json-int"],
            check=True,
            stdout=subprocess.PIPE,
            text=True,
        ).stdout
    )
    metrics = render(collect(status))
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


if __name__ == "__main__":
    main()
