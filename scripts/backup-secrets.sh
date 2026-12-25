#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail
shopt -s inherit_errexit

# shellcheck source=/dev/null
. "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"

# Backs up the gitignored secret files of the checkout, plus the files a
# gitignored list names, to one restic repository per destination, and proves
# each backup by restoring it and comparing it with the working copy.

# The configuration directory and its destinations file are set in common.sh.
# The two lists are part of the set, so that a restore brings them back; the
# password cannot be.
# Optional. One absolute file path per line, for secrets outside the checkout
SECRETS_BACKUP_EXTRA_PATHS_FILE_PATH="${SECRETS_BACKUP_CONFIG_DIRECTORY_PATH}/extra-paths"
export RESTIC_PASSWORD_FILE="${SECRETS_BACKUP_CONFIG_DIRECTORY_PATH}/password"

# Holds, for each destination, a digest of the set and of the repository, written
# once a snapshot of that set is verified there, so that an unchanged set costs
# no repository access
SECRETS_BACKUP_STATE_DIRECTORY_PATH="${XDG_STATE_HOME:-"${HOME}/.local/state"}/home-lab-secrets-backup"

# A checkout that lacks this file, such as a fresh clone, does not hold the
# whole set
SECRETS_BACKUP_SENTINEL_FILE_PATH="${OPENBAO_OPERATOR_KEY_FILE_PATH}"

usage() {
  cat <<EOF_USAGE
Usage: scripts/backup-secrets.sh [backup | status | verify | run <destination> <restic arguments>]

Backs up the secret files of the main checkout, which Git ignores, to one
restic repository per destination, and proves each backup by a restore. Run it
inside the operations Nix shell, which provides restic, rclone for a
repository behind an rclone remote, and what scripts/run-openbao.sh needs.

The set:
  Under config/: the Ansible vault password file and vault files, the
    Terraform secret variable files and local state, the device secrets, the
    bootstrap private key, and config/openbao/, the recovery material of the
    secrets store. The developer token is left out: it is reissued, not
    restored
  The destinations and extra-paths files below, and the files that
    extra-paths lists

Modes:
  backup (the default)
    Run scripts/run-openbao.sh fetch-snapshot, which brings the snapshot of
    the secrets store in the set up to the newest of the server. Then write
    a snapshot to every destination that has no record of the current set,
    and verify it as the verify mode does. A destination that fails does not
    stop the others, and the next run tries it again. Neither does a snapshot
    of the store that stays behind: the set is backed up as it is, and the
    run ends with what the fetch reported
  status
    Name the destinations that have no record of the current set. Needs
    neither restic nor the network
  verify
    Read every pack file of each repository, restore its latest snapshot
    into a temporary directory (under XDG_RUNTIME_DIR when it is set), and
    compare it with the working copy, file by file
  run <destination> <restic arguments>
    Run restic on the repository of one destination: snapshots lists its
    snapshots, and init creates it, which backup never does. The arguments
    may remove snapshots, so the run clears the record of the destination

Files of config/secrets-backup/, which Git ignores:
  destinations
    One destination per line: a name (lowercase letters, digits, hyphens),
    then the restic repository. A line that starts with # is a comment
  password
    The password of the repositories, which the set cannot hold
  extra-paths (optional)
    One absolute path per line, of a secret file outside the checkout. A
    symbolic link is refused: list the file that it names

Records:
  ${SECRETS_BACKUP_STATE_DIRECTORY_PATH}/<destination>.sha256
    A digest of the set and of the repository, written once a snapshot of
    that set is verified there. It does not see a repository that changed
    from elsewhere, which verify does

Exit status:
  ${ERR_ARGUMENT_EVAL}: a mode or a destination that is not one
  ${ERR_MISSING_RUNTIME_DEPENDENCY}: restic or a tool of scripts/run-openbao.sh is not available
  ${ERR_SECRETS_BACKUP_FAILED}: a Git worktree, a checkout without the operator's key of the secrets
    store, a set or a configuration that is not usable, a destination that
    failed, or, in the status mode, a destination without a record
  ${ERR_SECRETS_BACKUP_SNAPSHOT_NOT_FRESH}: in the backup mode, every destination holds the set, and its snapshot of
    the secrets store is not the newest of the server:
    scripts/run-openbao.sh fetch-snapshot failed, with the status and the
    report that end the run
  Any other, in the run mode: the exit status of restic
EOF_USAGE
}

declare -a SECRET_FILE_PATHS=()
declare -a DESTINATION_NAMES=()
declare -A DESTINATION_REPOSITORIES=()
declare -a PENDING_DESTINATION_NAMES=()
SECRETS_SET_DIGEST=
# What the fetch of the snapshot of the secrets store reported, when it left
# the one of the set behind the server
STORE_SNAPSHOT_FETCH_FAILURE=

# Set from mktemp only: the cleanup deletes what this variable names
RESTORE_DIRECTORY_PATH=

remove_restore_directory() {
  if [ -n "${RESTORE_DIRECTORY_PATH}" ]; then
    rm -rf -- "${RESTORE_DIRECTORY_PATH}"
    RESTORE_DIRECTORY_PATH=
  fi
}
trap remove_restore_directory EXIT

# A Git worktree has a .git file, not a directory, and holds at most the links
# to the vault files that a playbook run needs: a snapshot taken there would
# lack the rest of the set
exit_unless_whole_checkout() {
  if [ ! -d "${REPOSITORY_ROOT_PATH}/.git" ] || [ ! -f "${SECRETS_BACKUP_SENTINEL_FILE_PATH}" ]; then
    echo "Run from the main checkout, with its secret files in place: ${REPOSITORY_ROOT_PATH} is a Git worktree, or ${SECRETS_BACKUP_SENTINEL_FILE_PATH} does not exist (scripts/run-openbao.sh recovery-material generates it, once)."
    exit "${ERR_SECRETS_BACKUP_FAILED}"
  fi
}

# Brings the snapshot of the secrets store in the set up to the newest of the
# server. A snapshot that stays behind does not hold the rest of the set back:
# the run backs it up, and reports the snapshot when it ends.
fetch_store_snapshot() {
  local fetch_output
  local fetch_status=0
  # Each line shows as the fetch writes it, and stays for the report that ends
  # the run
  {
    fetch_output="$(SECRETS_BACKUP_IN_PROGRESS="true" "${REPOSITORY_ROOT_PATH}/scripts/run-openbao.sh" fetch-snapshot 2>&1 |
      while IFS= read -r fetch_line || [ -n "${fetch_line}" ]; do
        printf '%s\n' "${fetch_line}" >&3
        printf '%s\n' "${fetch_line}"
      done)" || fetch_status="${?}"
  } 3>&1

  case "${fetch_status}" in
  0) ;;
  "${ERR_MISSING_RUNTIME_DEPENDENCY}")
    # Without its tools, the shell is not the one of the backup either
    exit "${fetch_status}"
    ;;
  *)
    STORE_SNAPSHOT_FETCH_FAILURE="scripts/run-openbao.sh fetch-snapshot ended with status ${fetch_status}:
${fetch_output}"
    ;;
  esac
}

load_secret_file_paths() {
  exit_unless_whole_checkout

  local found_paths
  # The names are the ones .gitignore lists as secrets, except the developer
  # token, which is reissued instead of restored. .terraform directories hold a
  # pointer to the state, not the state. The recovery material of the secrets
  # store joins the set whatever its files are named: it holds the file checked
  # above, so the list is never empty.
  found_paths="$({
    find "${REPOSITORY_ROOT_PATH}/config" \
      -name ".terraform" -prune -o \
      \( -type f -o -type l \) \( \
      -name "home_lab_vault_password_file" \
      -o -name "vault.y*ml" \
      -o -name "secrets.y*ml" \
      -o -name "secret.yaml" \
      -o -name "*-secrets.tfvars" \
      -o -name "*-secrets.tfvars.json" \
      -o -name "terraform.tfstate*" \
      -o -name "home-lab-bootstrap-ssh" \
      \) -print
    find "${OPENBAO_RECOVERY_DIRECTORY_PATH}" \( -type f -o -type l \) -print
  } | LC_ALL=C sort --unique)"
  readarray -t SECRET_FILE_PATHS <<<"${found_paths}"
  SECRET_FILE_PATHS+=("${SECRETS_BACKUP_DESTINATIONS_FILE_PATH}")

  if [ -f "${SECRETS_BACKUP_EXTRA_PATHS_FILE_PATH}" ]; then
    SECRET_FILE_PATHS+=("${SECRETS_BACKUP_EXTRA_PATHS_FILE_PATH}")

    local extra_path
    while IFS= read -r extra_path || [ -n "${extra_path}" ]; do
      if [ -z "${extra_path}" ] || [[ ${extra_path} == "#"* ]]; then
        continue
      fi
      if [[ ${extra_path} != /* ]]; then
        echo "Not an absolute path, in ${SECRETS_BACKUP_EXTRA_PATHS_FILE_PATH}: ${extra_path}"
        exit "${ERR_SECRETS_BACKUP_FAILED}"
      fi
      SECRET_FILE_PATHS+=("${extra_path}")
    done <"${SECRETS_BACKUP_EXTRA_PATHS_FILE_PATH}"
  fi

  local secret_file_path
  for secret_file_path in "${SECRET_FILE_PATHS[@]}"; do
    # restic reports success when it skips a path that does not exist, and when
    # it stores a symbolic link in place of the file the link names
    if [ ! -f "${secret_file_path}" ] || [ -L "${secret_file_path}" ]; then
      echo "Not a regular file: ${secret_file_path}"
      exit "${ERR_SECRETS_BACKUP_FAILED}"
    fi
  done

  local sorted_paths
  sorted_paths="$(printf '%s\n' "${SECRET_FILE_PATHS[@]}" | LC_ALL=C sort)"
  local repeated_paths
  repeated_paths="$(uniq --repeated <<<"${sorted_paths}")"
  if [ -n "${repeated_paths}" ]; then
    echo "In the set more than once: ${repeated_paths}"
    exit "${ERR_SECRETS_BACKUP_FAILED}"
  fi

  local file_digests
  file_digests="$(sha256sum -- "${SECRET_FILE_PATHS[@]}")"
  SECRETS_SET_DIGEST="$(sha256sum <<<"${file_digests}")"
  SECRETS_SET_DIGEST="${SECRETS_SET_DIGEST%% *}"
}

load_destinations() {
  if [ ! -f "${SECRETS_BACKUP_DESTINATIONS_FILE_PATH}" ]; then
    echo "The destinations file does not exist: ${SECRETS_BACKUP_DESTINATIONS_FILE_PATH}"
    exit "${ERR_SECRETS_BACKUP_FAILED}"
  fi

  local name
  local repository
  while read -r name repository || [ -n "${name}" ]; do
    if [ -z "${name}" ] || [[ ${name} == "#"* ]]; then
      continue
    fi
    if [[ ! ${name} =~ ^[a-z0-9-]+$ ]] || [ -z "${repository}" ]; then
      echo "Expected a name (lowercase letters, digits, hyphens) and a restic repository, in ${SECRETS_BACKUP_DESTINATIONS_FILE_PATH}: ${name}"
      exit "${ERR_SECRETS_BACKUP_FAILED}"
    fi
    DESTINATION_NAMES+=("${name}")
    DESTINATION_REPOSITORIES["${name}"]="${repository}"
  done <"${SECRETS_BACKUP_DESTINATIONS_FILE_PATH}"

  if [ "${#DESTINATION_NAMES[@]}" -eq 0 ]; then
    echo "No destination in ${SECRETS_BACKUP_DESTINATIONS_FILE_PATH}"
    exit "${ERR_SECRETS_BACKUP_FAILED}"
  fi
}

check_restic_is_available() {
  if ! is_command_available "restic"; then
    echo "restic is not available. Run inside the operations Nix development shell."
    exit "${ERR_MISSING_RUNTIME_DEPENDENCY}"
  fi
}

destination_digest_file_path() {
  echo "${SECRETS_BACKUP_STATE_DIRECTORY_PATH}/${1}.sha256"
}

# Covers the repository as well as the set, so that a name pointed at another
# repository gets a backup
destination_digest() {
  local digest
  digest="$(sha256sum <<<"${SECRETS_SET_DIGEST} ${DESTINATION_REPOSITORIES["${1}"]}")" || return
  echo "${digest%% *}"
}

is_destination_up_to_date() {
  local digest_file_path
  digest_file_path="$(destination_digest_file_path "${1}")"
  [ -f "${digest_file_path}" ] && [ "$(<"${digest_file_path}")" = "$(destination_digest "${1}")" ]
}

# Collects the destinations that have no record of the current set
load_pending_destination_names() {
  local name
  for name in "${DESTINATION_NAMES[@]}"; do
    if is_destination_up_to_date "${name}"; then
      echo "${name}: up to date"
    else
      PENDING_DESTINATION_NAMES+=("${name}")
    fi
  done
}

# The callers test the status of the two functions below, which turns errexit
# off inside them: every step returns its own failure.

# Reads every pack of the repository, restores the latest snapshot, and compares
# it with the working copy, file by file.
verify_destination() {
  local name="${1}"
  local repository="${DESTINATION_REPOSITORIES["${name}"]}"

  echo "${name}: verifying"
  restic --repo "${repository}" check --read-data || return

  RESTORE_DIRECTORY_PATH="$(mktemp --directory --tmpdir="${XDG_RUNTIME_DIR:-"${TMPDIR:-/tmp}"}" home-lab-secrets-restore.XXXXXXXXXX)" || return
  restic --repo "${repository}" restore latest --target "${RESTORE_DIRECTORY_PATH}" --verify || return

  local differences=0
  local secret_file_path
  for secret_file_path in "${SECRET_FILE_PATHS[@]}"; do
    if ! cmp --silent "${RESTORE_DIRECTORY_PATH}${secret_file_path}" "${secret_file_path}"; then
      echo "${name}: the latest snapshot differs from the working copy: ${secret_file_path}"
      differences=$((differences + 1))
    fi
  done

  local restored_files
  restored_files="$(find "${RESTORE_DIRECTORY_PATH}" -type f -printf '.')" || return
  if [ "${#restored_files}" -ne "${#SECRET_FILE_PATHS[@]}" ]; then
    echo "${name}: the latest snapshot holds ${#restored_files} files, the working copy ${#SECRET_FILE_PATHS[@]}"
    differences=$((differences + 1))
  fi

  remove_restore_directory
  [ "${differences}" -eq 0 ]
}

backup_destination() {
  local name="${1}"

  echo "${name}: backing up"
  restic --repo "${DESTINATION_REPOSITORIES["${name}"]}" backup "${SECRET_FILE_PATHS[@]}" || return
  verify_destination "${name}" || return

  mkdir --parents "${SECRETS_BACKUP_STATE_DIRECTORY_PATH}" || return
  destination_digest "${name}" >"$(destination_digest_file_path "${name}")"
}

# Runs the given function for each given destination and returns its failure
# after the last one, so that a destination out of reach does not keep the
# others behind.
run_for_destinations() {
  local destination_function="${1}"
  shift

  local -a failed_destination_names=()
  local name
  for name in "$@"; do
    if ! "${destination_function}" "${name}"; then
      remove_restore_directory
      failed_destination_names+=("${name}")
    fi
  done

  if [ "${#failed_destination_names[@]}" -gt 0 ]; then
    echo "Failed destinations: ${failed_destination_names[*]}"
    return "${ERR_SECRETS_BACKUP_FAILED}"
  fi
}

MODE="${1:-"backup"}"

case "${MODE}" in
"backup")
  load_destinations
  # A set that is refused, or a shell without restic, ends the run before the
  # fetch changes the set
  load_secret_file_paths
  check_restic_is_available
  fetch_store_snapshot
  load_secret_file_paths
  load_pending_destination_names

  DESTINATIONS_STATUS=0
  if [ "${#PENDING_DESTINATION_NAMES[@]}" -gt 0 ]; then
    check_restic_is_available
    run_for_destinations backup_destination "${PENDING_DESTINATION_NAMES[@]}" || DESTINATIONS_STATUS="${?}"
  fi
  if [ -n "${STORE_SNAPSHOT_FETCH_FAILURE}" ]; then
    echo "The snapshot of the secrets store in the set is not the newest of the server. ${STORE_SNAPSHOT_FETCH_FAILURE}"
  fi
  if [ "${DESTINATIONS_STATUS}" -ne 0 ]; then
    exit "${DESTINATIONS_STATUS}"
  fi
  if [ -n "${STORE_SNAPSHOT_FETCH_FAILURE}" ]; then
    exit "${ERR_SECRETS_BACKUP_SNAPSHOT_NOT_FRESH}"
  fi
  ;;
"status")
  load_destinations
  load_secret_file_paths
  load_pending_destination_names

  if [ "${#PENDING_DESTINATION_NAMES[@]}" -gt 0 ]; then
    echo "No record of a verified backup of the current secret files at: ${PENDING_DESTINATION_NAMES[*]}. Run ${0} inside the operations Nix development shell."
    exit "${ERR_SECRETS_BACKUP_FAILED}"
  fi
  ;;
"verify")
  load_destinations
  load_secret_file_paths
  check_restic_is_available
  run_for_destinations verify_destination "${DESTINATION_NAMES[@]}"
  ;;
"run")
  load_destinations
  check_restic_is_available
  if [ -z "${2:-}" ] || [ -z "${DESTINATION_REPOSITORIES["${2}"]:-}" ]; then
    echo "Usage: ${0} run <destination> <restic arguments>. Destinations: ${DESTINATION_NAMES[*]}"
    exit "${ERR_ARGUMENT_EVAL}"
  fi
  # The arguments may remove snapshots or create the repository anew, so the
  # next backup of this destination writes and verifies a snapshot again
  rm --force -- "$(destination_digest_file_path "${2}")"
  restic --repo "${DESTINATION_REPOSITORIES["${2}"]}" "${@:3}"
  ;;
"-h" | "--help")
  usage
  ;;
*)
  echo "Not a mode: ${MODE}" >&2
  usage >&2
  exit "${ERR_ARGUMENT_EVAL}"
  ;;
esac
