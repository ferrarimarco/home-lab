#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail
shopt -s inherit_errexit

# Saves a snapshot of the secrets store into a directory, as the login
# server-local, and removes the old ones. The unit of the server's timer runs
# it. Its usage text describes the names and what a run removes.

ERR_USAGE=2
ERR_SNAPSHOT=3

SNAPSHOTS_TO_KEEP=7
# The time of the save in the name, so that the names sort by their age
SNAPSHOT_NAME_PATTERN='store-[0-9]{8}T[0-9]{6}Z'
WITHOUT_CANARY_SUFFIX=".without-canary"

usage() {
  cat <<EOF_USAGE
Usage: ${0} <declaration file> <key file of server-local> <snapshots directory>

Saves a snapshot of the secrets store into the directory, as the login
server-local of the declaration (declaration.nix, as JSON). BAO_ADDR and
BAO_CACERT name the store.

The file is named after the time of the save, in UTC, and after its kind:
  store-<YYYYMMDD>T<HHMMSS>Z.snap
    The store holds provisioning/canary
  store-<YYYYMMDD>T<HHMMSS>Z${WITHOUT_CANARY_SUFFIX}.snap
    The store does not: it is new, or it lost its storage

The run then removes the files of the kind that it saved, beyond the newest
${SNAPSHOTS_TO_KEEP}, and no file of the other kind: a store that lost its storage does not
push out the snapshots of the store that it replaces.

Exit status:
  0: the snapshot is saved, and the old ones of its kind are removed
  ${ERR_USAGE}: the arguments are not the three above, or a call to OpenBao failed
  ${ERR_SNAPSHOT}: the directory is not one, the store does not answer whether it
    holds the canary, or the snapshot is empty
  Any other: the exit status of the command that failed
EOF_USAGE
}

case "${1:-}" in
-h | --help)
  usage
  exit 0
  ;;
esac

if [ "${#}" -ne 3 ]; then
  usage >&2
  exit "${ERR_USAGE}"
fi

DECLARATION_FILE_PATH="${1}"
LOCAL_KEY_FILE_PATH="${2}"
SNAPSHOTS_DIRECTORY_PATH="${3}"

if [[ ${SNAPSHOTS_DIRECTORY_PATH} != /* ]] || [ ! -d "${SNAPSHOTS_DIRECTORY_PATH}" ]; then
  echo "Not a directory, given by its absolute path: ${SNAPSHOTS_DIRECTORY_PATH}" >&2
  exit "${ERR_SNAPSHOT}"
fi

MOUNT="$(jq --raw-output '.mount' "${DECLARATION_FILE_PATH}")"

unset BAO_TOKEN VAULT_TOKEN
BAO_TOKEN="$(bao login -no-store -token-only -method=cert \
  -client-cert="$(jq --raw-output '.logins["server-local"].certificateFile' "${DECLARATION_FILE_PATH}")" \
  -client-key="${LOCAL_KEY_FILE_PATH}" \
  name=server-local)"
export BAO_TOKEN

# The login lists the names of the secrets and reads no value. OpenBao answers
# a listing that holds nothing with status 2 and an empty object.
LISTING_STATUS=0
LISTING="$(bao list -format=json "${MOUNT}/metadata/provisioning")" || LISTING_STATUS="${?}"
STORE_HOLDS_CANARY=
if [ "${LISTING_STATUS}" -eq 0 ]; then
  STORE_HOLDS_CANARY="$(jq 'index("canary") != null' <<<"${LISTING}")"
elif [ "${LISTING_STATUS}" -eq 2 ] && [ "$(jq --compact-output '.' <<<"${LISTING}")" = "{}" ]; then
  STORE_HOLDS_CANARY="false"
fi
case "${STORE_HOLDS_CANARY}" in
"true")
  KIND_SUFFIX=""
  ;;
"false")
  KIND_SUFFIX="${WITHOUT_CANARY_SUFFIX}"
  ;;
*)
  echo "The store does not answer whether it holds provisioning/canary." >&2
  exit "${ERR_SNAPSHOT}"
  ;;
esac

umask 077

# A run that failed halfway left its file under the name of a file in progress
find "${SNAPSHOTS_DIRECTORY_PATH}" -mindepth 1 -maxdepth 1 -type f -name '.store-*.snap.partial' -delete

SNAPSHOT_FILE_NAME="store-$(date --utc +%Y%m%dT%H%M%SZ)${KIND_SUFFIX}.snap"
PARTIAL_FILE_PATH="${SNAPSHOTS_DIRECTORY_PATH}/.${SNAPSHOT_FILE_NAME}.partial"
bao operator raft snapshot save "${PARTIAL_FILE_PATH}"
if [ ! -s "${PARTIAL_FILE_PATH}" ]; then
  echo "The snapshot is empty: ${PARTIAL_FILE_PATH}" >&2
  exit "${ERR_SNAPSHOT}"
fi
# A reader of the directory finds whole snapshots alone under the two names
mv --no-target-directory "${PARTIAL_FILE_PATH}" "${SNAPSHOTS_DIRECTORY_PATH}/${SNAPSHOT_FILE_NAME}"
echo "Snapshot ${SNAPSHOT_FILE_NAME}: saved"

FILE_NAMES="$(find "${SNAPSHOTS_DIRECTORY_PATH}" -mindepth 1 -maxdepth 1 -type f -printf '%f\n')"
# The file just saved matches, and the newest names come first
SNAPSHOT_FILE_NAMES="$(grep --extended-regexp --line-regexp -- "${SNAPSHOT_NAME_PATTERN}${KIND_SUFFIX//./\\.}\\.snap" <<<"${FILE_NAMES}" | LC_ALL=C sort --reverse)"
KEPT_SNAPSHOTS=0
while IFS= read -r OLD_SNAPSHOT_FILE_NAME; do
  KEPT_SNAPSHOTS="$((KEPT_SNAPSHOTS + 1))"
  if [ "${KEPT_SNAPSHOTS}" -gt "${SNAPSHOTS_TO_KEEP}" ]; then
    rm -- "${SNAPSHOTS_DIRECTORY_PATH}/${OLD_SNAPSHOT_FILE_NAME}"
    echo "Snapshot ${OLD_SNAPSHOT_FILE_NAME}: removed"
  fi
done <<<"${SNAPSHOT_FILE_NAMES}"
