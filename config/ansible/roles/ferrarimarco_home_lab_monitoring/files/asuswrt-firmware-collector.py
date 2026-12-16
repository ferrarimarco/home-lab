#!/usr/bin/env python3
"""Write the state of the Asus router's firmware as node exporter textfile
metrics: the build it runs, the build its own daily check was offered, and the
newest build on the model's support page.

A source that cannot be read keeps its last reading, and the age of that
reading is a metric of its own, so a failed run neither resolves the update
alert nor fails the unit. A source that was never read fails the run.
"""

import argparse
import http.client
import json
import os
import re
import subprocess
import sys
import time
import urllib.request

ROUTER_VARIABLES = (
    "firmver",
    "buildno",
    "extendno",
    "webs_state_info",
    "webs_update_ts",
)

# The title of a box of the support page: a version, or a version and a remark.
# The page also holds its data as JSON, where a quote ends the title.
TITLE = re.compile(r'Firmware version\s+([^<>"]*?)\s*</div>')
BETA = re.compile(r".*\(Beta\s+Version\)", re.DOTALL)
RELEASE = re.compile(r"3\.0\.0\.\d+\.\d+[._]\d+")
RELEASE_DATE = re.compile(r">\s*(\d{4}/\d{2}/\d{2})\s*<")

READ_ERRORS = (
    OSError,
    ValueError,
    http.client.HTTPException,
    subprocess.SubprocessError,
)


def version_key(version):
    """Return the numbers of a version, which order it among the others."""
    return tuple(int(number) for number in re.split(r"[._]", version))


def read_router(ssh_destination, ssh_port):
    """Return what the router runs, what it was offered, and when it checked."""
    names = " ".join(ROUTER_VARIABLES)
    command = f'for v in {names}; do echo "$v=$(nvram get $v)"; done'
    output = subprocess.run(
        [
            "ssh",
            "-o",
            "BatchMode=yes",
            "-o",
            "ConnectTimeout=10",
            "-p",
            ssh_port,
            ssh_destination,
            command,
        ],
        check=True,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        text=True,
        timeout=30,
    ).stdout
    values = dict(line.split("=", 1) for line in output.splitlines())
    missing = [name for name in ROUTER_VARIABLES if name not in values]
    if missing:
        raise ValueError(f"the router did not print {', '.join(missing)}")

    # The build number precedes a commit hash: 24436-ge7c0b5e
    running = "{firmver}.{buildno}_{extendno}".format(**values).split("-")[0]
    version_key(running)

    # 3004_388_24447-g81951d7, or nothing when no build was offered
    offered = running
    if values["webs_state_info"]:
        match = re.match(r"(\d)(\d)(\d)(\d)_(\d+)_(\d+)", values["webs_state_info"])
        if not match:
            raise ValueError(f"unknown offer: {values['webs_state_info']!r}")
        offered = "{}.{}.{}.{}.{}_{}".format(*match.groups())

    return {
        "running": running,
        "offered": offered,
        # 1797396725>WDG
        "timestamp": int(values["webs_update_ts"].split(">")[0]),
    }


def find_releases(page):
    """Return the version and the date of every release on the support page.

    An unknown title is an error: skipping it would hide a release behind the
    older ones that still match.
    """
    titles = list(TITLE.finditer(page))
    ends = [title.start() for title in titles[1:]] + [len(page)]
    releases = []
    for title, end in zip(titles, ends):
        version = title[1]
        if BETA.fullmatch(version):
            continue
        if not RELEASE.fullmatch(version):
            raise ValueError(f"unknown release title: {version!r}")
        date = RELEASE_DATE.search(page, title.end(), end)
        if not date:
            raise ValueError(f"no date for release {version}")
        releases.append((version, date[1]))
    return releases


def read_support_page(url):
    """Return the newest build on the support page and its release date."""
    with urllib.request.urlopen(url, timeout=60) as response:
        releases = find_releases(response.read().decode())
    if not releases:
        raise ValueError("no release found on the support page")
    version, date = max(releases, key=lambda release: version_key(release[0]))
    return {"published": version, "date": date, "timestamp": int(time.time())}


def render(state):
    """Return the metrics in the text exposition format."""
    router, page = state["router"], state["support-page"]
    # The router can be offered a build that the last reading of the page lacks
    newest = max(page["published"], router["offered"], key=version_key)
    available = version_key(newest) > version_key(router["running"])
    labels = (
        f'running="{router["running"]}",newest="{newest}",'
        f'offered="{router["offered"]}",published="{page["published"]}",'
        f'published_date="{page["date"]}"'
    )
    lines = [
        "# HELP asuswrt_firmware_update_available Whether a newer build exists.",
        "# TYPE asuswrt_firmware_update_available gauge",
        f"asuswrt_firmware_update_available{{{labels}}} {int(available)}",
        "# HELP asuswrt_firmware_check_timestamp_seconds Time of the last check.",
        "# TYPE asuswrt_firmware_check_timestamp_seconds gauge",
    ]
    lines.extend(
        f'asuswrt_firmware_check_timestamp_seconds{{source="{source}"}}'
        f' {reading["timestamp"]}'
        for source, reading in sorted(state.items())
    )
    return "".join(f"{line}\n" for line in lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ssh-destination", required=True)
    parser.add_argument("--ssh-port", required=True)
    parser.add_argument("--support-page-url", required=True)
    parser.add_argument("--state-path", required=True)
    parser.add_argument("--metrics-path", required=True)
    arguments = parser.parse_args()

    state = {}
    if os.path.exists(arguments.state_path):
        with open(arguments.state_path, encoding="utf-8") as state_file:
            state = json.load(state_file)

    sources = {
        "router": lambda: read_router(arguments.ssh_destination, arguments.ssh_port),
        "support-page": lambda: read_support_page(arguments.support_page_url),
    }
    for source, read in sources.items():
        try:
            state[source] = read()
        except READ_ERRORS as error:
            print(f"Cannot read the {source}: {error}", file=sys.stderr)

    temporary_state_path = f"{arguments.state_path}.new"
    with open(temporary_state_path, "w", encoding="utf-8") as state_file:
        json.dump(state, state_file)
    os.replace(temporary_state_path, arguments.state_path)

    never_read = sorted(sources.keys() - state.keys())
    if never_read:
        sys.exit(f"Never read: {', '.join(never_read)}")

    with open(arguments.metrics_path, "w", encoding="utf-8") as metrics_file:
        metrics_file.write(render(state))


if __name__ == "__main__":
    main()
