#!/usr/bin/env bash
# Stand-in for zfs and zpool on the Molecule instance of the monitoring test,
# which has no ZFS. It answers the commands that the pool status collector
# runs, and no other, from the files that the prepare playbook writes: a pool
# status, the imported pools, the filesystems, and the snapshots and bookmarks
# of each. A dataset with a file named after it and ending in .unreadable
# fails its listing.

set -o errexit
set -o nounset
set -o pipefail
shopt -s inherit_errexit

STATE_DIRECTORY_PATH=/usr/local/share/zfs-stand-in

case "$(basename "${0}") ${*}" in
"zpool status --json --json-int")
  cat "${STATE_DIRECTORY_PATH}/zpool-status.json"
  ;;
"zpool list -H -o name")
  cat "${STATE_DIRECTORY_PATH}/pools"
  ;;
"zfs list -H -o name -t filesystem")
  cat "${STATE_DIRECTORY_PATH}/filesystems"
  ;;
"zfs list -H -p -o name,creation -t snapshot,bookmark -d 1 "*)
  if [[ "${#}" -ne 10 ]]; then
    exit 2
  fi
  dataset="${10}"
  points_file_path="${STATE_DIRECTORY_PATH}/points/${dataset//\//_}"
  if ! grep --fixed-strings --line-regexp --quiet "${dataset}" "${STATE_DIRECTORY_PATH}/filesystems"; then
    echo "cannot open '${dataset}': dataset does not exist" >&2
    exit 1
  fi
  if [[ -e "${points_file_path}.unreadable" ]]; then
    echo "cannot open '${dataset}': I/O error" >&2
    exit 1
  fi
  if [[ -f "${points_file_path}" ]]; then
    cat "${points_file_path}"
  fi
  ;;
*)
  echo "zfs stand-in: unsupported command: $(basename "${0}") ${*}" >&2
  exit 2
  ;;
esac
