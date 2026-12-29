#!/usr/bin/env python3
"""Write the time of the newest snapshot of the secrets store, for each kind of
snapshot, as node exporter textfile metrics.

The server names a snapshot after the time of its save and after its kind:
store-<YYYYMMDD>T<HHMMSS>Z.snap from a store that holds provisioning/canary,
and store-<YYYYMMDD>T<HHMMSS>Z.without-canary.snap from one that does not. A
file under another name is not a snapshot of the server, and is left out. A
kind without a snapshot gets the value 0.
"""

import argparse
import calendar
import os
import re
import tempfile
import time

METRIC = "openbao_snapshot_newest_timestamp_seconds"
HELP = "Time of the save of the newest snapshot of the secrets store, by whether the store held the canary."
SNAPSHOT_NAME = re.compile(r"store-(\d{8}T\d{6})Z(\.without-canary)?\.snap")


def newest(names):
    """Return the newest time of save of each kind, keyed by the canary label."""
    times = {"true": 0, "false": 0}
    for name in names:
        match = SNAPSHOT_NAME.fullmatch(name)
        if not match:
            continue
        try:
            saved = calendar.timegm(time.strptime(match.group(1), "%Y%m%dT%H%M%S"))
        except ValueError:
            # Digits that are not a date
            continue
        canary = "false" if match.group(2) else "true"
        times[canary] = max(times[canary], saved)
    return times


def render(times):
    lines = [f"# HELP {METRIC} {HELP}", f"# TYPE {METRIC} gauge"]
    lines.extend(
        f'{METRIC}{{canary="{canary}"}} {saved}' for canary, saved in times.items()
    )
    return "".join(f"{line}\n" for line in lines)


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "snapshots_directory", help="the directory that holds the snapshots"
    )
    parser.add_argument("output_file", help="the textfile to write")
    arguments = parser.parse_args()

    # A directory that cannot be read fails the run, and the unit with it
    metrics = render(newest(os.listdir(arguments.snapshots_directory)))
    # The node exporter must never read a partial file: write beside the
    # destination and rename
    with tempfile.NamedTemporaryFile(
        "w",
        dir=os.path.dirname(arguments.output_file),
        prefix=".openbao-snapshots-",
        delete=False,
    ) as output_file:
        try:
            output_file.write(metrics)
            output_file.flush()
            os.fchmod(output_file.fileno(), 0o644)
            os.replace(output_file.name, arguments.output_file)
        except BaseException:
            os.unlink(output_file.name)
            raise


if __name__ == "__main__":
    main()
