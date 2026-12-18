#!/usr/bin/env bash
# Stand-in for syncoid on the Molecule instance that pulls, which has no ZFS
# to replicate. It records the user that ran it and its arguments, then does
# what the test case wrote in the behavior file: succeed, fail, or meet an
# interrupted receive whose source snapshot is gone, where syncoid 2.2.0
# prints the warning below and fails on a discard that the account may not
# run. The interrupted receive is the file that the ZFS stand-in keeps for it,
# so the run after root's discard succeeds.

set -o errexit
set -o nounset
set -o pipefail

STATE_DIRECTORY_PATH=/var/lib/zfs-replication-test
REPLICA_DATASET="${!#}"

echo "$(id --user --name) ${*}" >>"${STATE_DIRECTORY_PATH}/syncoid-calls"

behavior="$(cat "${STATE_DIRECTORY_PATH}/syncoid-behavior")"
case "${behavior}" in
succeed)
  echo "INFO: no snapshots on source newer than the one on target. Nothing to do, not syncing."
  ;;
fail)
  echo "CRITICAL ERROR: the stand-in was told to fail" >&2
  exit 2
  ;;
interrupted)
  if [[ -e "/var/lib/zfs-stand-in/${REPLICA_DATASET}/.interrupted-receive" ]]; then
    echo "WARN: resetting partially receive state because the snapshot source no longer exists"
    echo "CRITICAL ERROR:  zfs receive -A '${REPLICA_DATASET}' failed: 256" >&2
    exit 1
  fi
  echo "INFO: sending the newest snapshot to ${REPLICA_DATASET}"
  ;;
*)
  echo "syncoid stand-in: unknown behavior: ${behavior}" >&2
  exit 3
  ;;
esac
