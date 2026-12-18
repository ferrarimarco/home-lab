#!/usr/bin/env bash
# Pulls the newest snapshot of a dataset on another node into its replica on
# this one. Root starts the script. syncoid, its SSH client, and the bookmark
# check run as the replication account, which handles what the source sends;
# root runs the two commands that the account's ZFS permissions do not cover:
# the discard of an interrupted receive and the mount of a new replica.

set -o errexit
set -o nounset
set -o pipefail
shopt -s inherit_errexit

if [[ "${#}" -ne 3 ]]; then
  echo "Usage: ${0} <source host> <source dataset> <replica dataset>" >&2
  exit 2
fi

SOURCE_HOST="${1}"
SOURCE_DATASET="${2}"
REPLICA_DATASET="${3}"

# The unit sets these
REPLICATION_USER="${ZFS_REPLICATION_USER}"
PRIVATE_KEY_PATH="${ZFS_REPLICATION_PRIVATE_KEY_PATH}"
KNOWN_HOSTS_PATH="${ZFS_REPLICATION_KNOWN_HOSTS_PATH}"

# syncoid 2.2.0 prints this line when the source snapshot of an interrupted
# transfer is gone, then fails on a discard that takes the destroy permission
DISCARD_MARKER="WARN: resetting partially receive state because the snapshot source no longer exists"

# The last command of a pipeline runs in this shell, so that watch_for_discard
# sets the variable
shopt -s lastpipe
discard_needed=false

as_account() {
  setpriv --reuid="${REPLICATION_USER}" --regid="${REPLICATION_USER}" --init-groups -- "${@}"
}

# Never --force-delete nor --delete-target-snapshots: sanoid alone removes
# anything from a replica
pull() {
  as_account syncoid \
    --no-sync-snap \
    --no-stream \
    --create-bookmark \
    --no-rollback \
    --no-privilege-elevation \
    --recvoptions=u \
    --compress=none \
    --sshkey="${PRIVATE_KEY_PATH}" \
    --sshoption="UserKnownHostsFile=${KNOWN_HOSTS_PATH}" \
    --sshoption=IdentitiesOnly=yes \
    "${REPLICATION_USER}@${SOURCE_HOST}:${SOURCE_DATASET}" \
    "${REPLICA_DATASET}"
}

# Passes the output of syncoid on, and notes the line that asks for a discard
watch_for_discard() {
  local line
  while IFS= read -r line || [[ -n "${line}" ]]; do
    printf '%s\n' "${line}"
    if [[ "${line}" == *"${DISCARD_MARKER}"* ]]; then
      discard_needed=true
    fi
  done
}

on_source() {
  as_account ssh \
    -i "${PRIVATE_KEY_PATH}" \
    -o "UserKnownHostsFile=${KNOWN_HOSTS_PATH}" \
    -o IdentitiesOnly=yes \
    "${REPLICATION_USER}@${SOURCE_HOST}" \
    "${1}"
}

status=0

pull 2>&1 | watch_for_discard || status="${?}"

if [[ "${status}" -ne 0 && "${discard_needed}" == true ]]; then
  echo "Discarding the interrupted receive of ${REPLICA_DATASET}, and pulling again"
  zfs receive -A "${REPLICA_DATASET}"
  status=0
  pull 2>&1 | watch_for_discard || status="${?}"
fi

if [[ "${status}" -ne 0 ]]; then
  echo "syncoid failed with status ${status}" >&2
fi

filesystems="$(zfs list -H -o name -t filesystem)"
if ! grep --fixed-strings --line-regexp --quiet "${REPLICA_DATASET}" <<<"${filesystems}"; then
  echo "${REPLICA_DATASET} does not exist yet: nothing to mount, no bookmark to check"
  exit "${status}"
fi

# A replica has a snapshot once a receive completed: before that, it is the
# remains of an interrupted first receive
replica_snapshots="$(as_account zfs list -H -o name,guid -t snapshot -s creation -d 1 "${REPLICA_DATASET}")"
if [[ -z "${replica_snapshots}" ]]; then
  echo "${REPLICA_DATASET} has no snapshot yet: nothing to mount, no bookmark to check"
  exit "${status}"
fi
IFS=$'\t' read -r newest_snapshot newest_snapshot_guid <<<"${replica_snapshots##*$'\n'}"

# The receive mounts nothing: mounting takes root, whatever is delegated
replica_mounted="$(zfs get -H -o value mounted "${REPLICA_DATASET}")"
if [[ "${replica_mounted}" == "no" ]]; then
  echo "Mounting ${REPLICA_DATASET}"
  zfs mount "${REPLICA_DATASET}" || status="${?}"
fi

# The next pull starts from the newest snapshot of the replica, which the
# source keeps as a snapshot until it prunes it, and as a bookmark afterwards.
# syncoid 2.2.0 creates no bookmark on a run that resumed a transfer or found
# nothing to send.
source_points="$(on_source "zfs list -H -o name,guid -t snapshot,bookmark -d 1 ${SOURCE_DATASET@Q}")"
source_snapshot=""
source_bookmark=""
while IFS=$'\t' read -r name guid; do
  if [[ "${guid}" != "${newest_snapshot_guid}" ]]; then
    continue
  fi
  case "${name}" in
  *"#"*) source_bookmark="${name}" ;;
  *"@"*) source_snapshot="${name}" ;;
  *) ;;
  esac
done <<<"${source_points}"

if [[ -n "${source_bookmark}" ]]; then
  echo "${newest_snapshot} has the bookmark ${source_bookmark} on ${SOURCE_HOST}"
elif [[ -n "${source_snapshot}" ]]; then
  bookmark_to_create="${source_snapshot/@/#}"
  echo "Creating the bookmark ${bookmark_to_create} on ${SOURCE_HOST}"
  on_source "zfs bookmark ${source_snapshot@Q} ${bookmark_to_create@Q}"
else
  echo "${newest_snapshot} (GUID ${newest_snapshot_guid}) has neither a snapshot nor a bookmark on ${SOURCE_HOST}: the next pull has no base" >&2
  status=1
fi

exit "${status}"
