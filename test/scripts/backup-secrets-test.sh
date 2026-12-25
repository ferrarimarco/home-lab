#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail
shopt -s inherit_errexit

SCRIPT_FULL_DIRECTORY_PATH="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
REPOSITORY_SCRIPTS_DIRECTORY_PATH="$(readlink -f "${SCRIPT_FULL_DIRECTORY_PATH}/../../scripts")"

# shellcheck source=/dev/null
. "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/common.sh"

# Runs scripts/backup-secrets.sh against a fixture checkout and local restic
# repositories. The script finds its checkout from its own location, so the
# test runs a copy of it inside the fixture.

TEST_DIRECTORY_PATH="$(mktemp --directory)"
# shellcheck disable=SC2064 # Once the path is set, we don't expect it to change
trap "rm -fr '${TEST_DIRECTORY_PATH}'" EXIT

CHECKOUT_PATH="${TEST_DIRECTORY_PATH}/checkout"
SCRIPT_TO_TEST_PATH="${CHECKOUT_PATH}/scripts/backup-secrets.sh"
VAULT_PASSWORD_FILE_PATH="${CHECKOUT_PATH}/config/ansible/home_lab_vault_password_file"
VAULT_FILE_PATH="${CHECKOUT_PATH}/config/ansible/inventory/host_vars/host1/vault.yaml"
OPERATOR_KEY_FILE_PATH="${CHECKOUT_PATH}/config/openbao/operator-key.pem"
SEAL_KEY_FILE_PATH="${CHECKOUT_PATH}/config/openbao/seal-keys/20260101-1.key"
EXTRA_FILE_PATH="${TEST_DIRECTORY_PATH}/extra/id_test"
OUTPUT_FILE_PATH="${TEST_DIRECTORY_PATH}/output"
FIRST_REPOSITORY_PATH="${TEST_DIRECTORY_PATH}/repository-first"
SECOND_REPOSITORY_PATH="${TEST_DIRECTORY_PATH}/repository-second"
THIRD_REPOSITORY_PATH="${TEST_DIRECTORY_PATH}/repository-third"

export XDG_CACHE_HOME="${TEST_DIRECTORY_PATH}/cache"
export XDG_STATE_HOME="${TEST_DIRECTORY_PATH}/state"
export XDG_RUNTIME_DIR="${TEST_DIRECTORY_PATH}/runtime"
CONFIG_DIRECTORY_PATH="${CHECKOUT_PATH}/config/secrets-backup"
DESTINATIONS_FILE_PATH="${CONFIG_DIRECTORY_PATH}/destinations"
EXTRA_PATHS_FILE_PATH="${CONFIG_DIRECTORY_PATH}/extra-paths"
REPOSITORY_PASSWORD_FILE_PATH="${CONFIG_DIRECTORY_PATH}/password"

mkdir --parents \
  "${CHECKOUT_PATH}/.git" \
  "${CHECKOUT_PATH}/scripts" \
  "$(dirname "${VAULT_FILE_PATH}")" \
  "$(dirname "${SEAL_KEY_FILE_PATH}")" \
  "${CHECKOUT_PATH}/config/terraform/environments/backend/local/000-test/.terraform" \
  "$(dirname "${EXTRA_FILE_PATH}")" \
  "${CONFIG_DIRECTORY_PATH}" \
  "${XDG_RUNTIME_DIR}"
cp "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/common.sh" "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/backup-secrets.sh" "${CHECKOUT_PATH}/scripts/"

echo "vault password" >"${VAULT_PASSWORD_FILE_PATH}"
echo "vault file" >"${VAULT_FILE_PATH}"
echo "operator key" >"${OPERATOR_KEY_FILE_PATH}"
echo "seal key" >"${SEAL_KEY_FILE_PATH}"
echo "secret variables" >"${CHECKOUT_PATH}/config/terraform/environments/test-secrets.tfvars"
echo "state" >"${CHECKOUT_PATH}/config/terraform/environments/backend/local/000-test/terraform.tfstate"
echo "extra file" >"${EXTRA_FILE_PATH}"
# Two files that are not part of the set
echo "not a secret" >"$(dirname "${VAULT_FILE_PATH}")/main.yaml"
echo "state pointer" >"${CHECKOUT_PATH}/config/terraform/environments/backend/local/000-test/.terraform/terraform.tfstate"

echo "repository password" >"${REPOSITORY_PASSWORD_FILE_PATH}"
echo "${EXTRA_FILE_PATH}" >"${EXTRA_PATHS_FILE_PATH}"
cat >"${DESTINATIONS_FILE_PATH}" <<EOF
# A comment
first ${FIRST_REPOSITORY_PATH}
second ${SECOND_REPOSITORY_PATH}
EOF

# A restic that fails when an argument is the command that
# FAILING_RESTIC_COMMAND names, or on every call when it names "any"
REAL_RESTIC_PATH="$(command -v restic)"
export REAL_RESTIC_PATH
FAILING_RESTIC_DIRECTORY_PATH="${TEST_DIRECTORY_PATH}/failing-restic"
mkdir "${FAILING_RESTIC_DIRECTORY_PATH}"
cat >"${FAILING_RESTIC_DIRECTORY_PATH}/restic" <<'EOF'
#!/usr/bin/env bash
for argument in "$@"; do
  if [ "${FAILING_RESTIC_COMMAND}" = "any" ] || [ "${argument}" = "${FAILING_RESTIC_COMMAND}" ]; then
    exit 99
  fi
done
exec "${REAL_RESTIC_PATH}" "$@"
EOF
chmod +x "${FAILING_RESTIC_DIRECTORY_PATH}/restic"

# Stands in for the script that the backup mode starts to fetch the snapshot
# of the secrets store. It logs its arguments and the variable that silences
# its exit warning, and does what the files of its directory name: it puts a
# snapshot in place, or fails with a status.
FETCH_STAND_IN_DIRECTORY_PATH="${TEST_DIRECTORY_PATH}/fetch"
STORE_SNAPSHOT_FILE_PATH="${CHECKOUT_PATH}/config/openbao/store.snap"
export FETCH_STAND_IN_DIRECTORY_PATH STORE_SNAPSHOT_FILE_PATH
mkdir "${FETCH_STAND_IN_DIRECTORY_PATH}"
cat >"${CHECKOUT_PATH}/scripts/run-openbao.sh" <<'EOF'
#!/usr/bin/env bash
set -o errexit
set -o nounset
set -o pipefail
echo "${*} ${SECRETS_BACKUP_IN_PROGRESS:-}" >>"${FETCH_STAND_IN_DIRECTORY_PATH}/calls"
if [ -e "${FETCH_STAND_IN_DIRECTORY_PATH}/snapshot" ]; then
  mv "${FETCH_STAND_IN_DIRECTORY_PATH}/snapshot" "${STORE_SNAPSHOT_FILE_PATH}"
  echo "stand-in: a snapshot of the server is in place"
fi
if [ -e "${FETCH_STAND_IN_DIRECTORY_PATH}/status" ]; then
  echo "stand-in: restoring the snapshot"
  echo "stand-in: the snapshot is refused" >&2
  exit "$(<"${FETCH_STAND_IN_DIRECTORY_PATH}/status")"
fi
EOF
chmod +x "${CHECKOUT_PATH}/scripts/run-openbao.sh"

# Stands in for a script that warns on exit about a set without a backup, and
# exits with a status of its own
EXIT_WARNING_SCRIPT_PATH="${CHECKOUT_PATH}/scripts/exit-warning.sh"
cat >"${EXIT_WARNING_SCRIPT_PATH}" <<'EOF'
#!/usr/bin/env bash
set -o errexit
set -o nounset
set -o pipefail
# shellcheck source=/dev/null
. "$(dirname "${0}")/common.sh"
trap warn_about_secrets_without_backup EXIT
exit 3
EOF
chmod +x "${EXIT_WARNING_SCRIPT_PATH}"

fail() {
  echo "FAILED: ${1}"
  echo "Output of the last run:"
  cat "${OUTPUT_FILE_PATH}"
  exit 1
}

# Runs the script with the given arguments and checks its exit status
expect_status() {
  local expected_status="${1}"
  shift

  local actual_status=0
  "${SCRIPT_TO_TEST_PATH}" "$@" >"${OUTPUT_FILE_PATH}" 2>&1 || actual_status="${?}"
  if [ "${actual_status}" -ne "${expected_status}" ]; then
    fail "expected status ${expected_status}, got ${actual_status}, from: ${*:-"(no arguments)"}"
  fi

  local leftovers
  leftovers="$(find "${XDG_RUNTIME_DIR}" -mindepth 1)"
  if [ -n "${leftovers}" ]; then
    fail "a restore directory outlived the run: ${leftovers}"
  fi
}

# The same, with the restic that fails on the command given first
expect_status_with_failing_restic() {
  local failing_restic_command="${1}"
  shift

  FAILING_RESTIC_COMMAND="${failing_restic_command}" PATH="${FAILING_RESTIC_DIRECTORY_PATH}:${PATH}" expect_status "$@"
}

expect_output() {
  if ! grep --fixed-strings -- "${1}" "${OUTPUT_FILE_PATH}" >/dev/null; then
    fail "the output does not contain: ${1}"
  fi
}

# Runs the script that warns on exit, without a working restic, and checks that
# it keeps its own exit status
run_exit_warning_script() {
  SCRIPT_TO_TEST_PATH="${EXIT_WARNING_SCRIPT_PATH}" expect_status_with_failing_restic any 3
}

expect_no_output() {
  if [ -s "${OUTPUT_FILE_PATH}" ]; then
    fail "expected no output"
  fi
}

# Reads the repositories without the script, whose run mode makes the next
# backup write a snapshot
restic_in_repository() {
  RESTIC_PASSWORD_FILE="${REPOSITORY_PASSWORD_FILE_PATH}" restic --repo "${1}" --quiet "${@:2}"
}

expect_snapshots() {
  local repository_path="${1}"
  local expected_snapshots="${2}"

  local snapshots
  snapshots="$(restic_in_repository "${repository_path}" snapshots --json)"
  local actual_snapshots
  actual_snapshots="$(jq 'length' <<<"${snapshots}")"
  if [ "${actual_snapshots}" -ne "${expected_snapshots}" ]; then
    fail "expected ${expected_snapshots} snapshots in ${repository_path}, got ${actual_snapshots}"
  fi
}

echo "Case: a repository that was not initialized is refused, not created"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Failed destinations: first second"

expect_status 0 run first init
expect_status 0 run second init

echo "Case: the first backup writes one snapshot per destination, with the set and nothing else"
expect_status 0
expect_snapshots "${FIRST_REPOSITORY_PATH}" 1
expect_snapshots "${SECOND_REPOSITORY_PATH}" 1
SNAPSHOT_NODES="$(restic_in_repository "${FIRST_REPOSITORY_PATH}" ls latest --json)"
SNAPSHOT_FILES="$(jq --raw-output 'select(.type == "file") | .path' <<<"${SNAPSHOT_NODES}" | LC_ALL=C sort)"
EXPECTED_SNAPSHOT_FILES="$(printf '%s\n' \
  "${VAULT_PASSWORD_FILE_PATH}" \
  "${VAULT_FILE_PATH}" \
  "${OPERATOR_KEY_FILE_PATH}" \
  "${SEAL_KEY_FILE_PATH}" \
  "${CHECKOUT_PATH}/config/terraform/environments/test-secrets.tfvars" \
  "${CHECKOUT_PATH}/config/terraform/environments/backend/local/000-test/terraform.tfstate" \
  "${DESTINATIONS_FILE_PATH}" \
  "${EXTRA_PATHS_FILE_PATH}" \
  "${EXTRA_FILE_PATH}" | LC_ALL=C sort)"
if [ "${SNAPSHOT_FILES}" != "${EXPECTED_SNAPSHOT_FILES}" ]; then
  fail "the snapshot holds: ${SNAPSHOT_FILES}"
fi

echo "Case: an unchanged set needs no restic at all"
expect_status_with_failing_restic any 0
expect_output "first: up to date"
expect_output "second: up to date"
expect_status_with_failing_restic any 0 status
expect_output "second: up to date"
run_exit_warning_script
expect_no_output

echo "Case: the status mode and the exit warning report a changed set, without restic"
echo "vault file, edited" >"${VAULT_FILE_PATH}"
expect_status_with_failing_restic any "${ERR_SECRETS_BACKUP_FAILED}" status
expect_output "No record of a verified backup of the current secret files at: first second"
run_exit_warning_script
expect_output "No record of a verified backup of the current secret files at: first second"

echo "Case: the exit warning goes to the standard error, and a warning that cannot be written leaves the exit status alone"
EXIT_WARNING_STATUS=0
"${EXIT_WARNING_SCRIPT_PATH}" >"${OUTPUT_FILE_PATH}" 2>/dev/null || EXIT_WARNING_STATUS="${?}"
expect_no_output
if [ "${EXIT_WARNING_STATUS}" -ne 3 ]; then
  fail "expected status 3, got ${EXIT_WARNING_STATUS}"
fi
EXIT_WARNING_STATUS=0
"${EXIT_WARNING_SCRIPT_PATH}" >"${OUTPUT_FILE_PATH}" 2>&- || EXIT_WARNING_STATUS="${?}"
if [ "${EXIT_WARNING_STATUS}" -ne 3 ]; then
  fail "expected status 3 with the standard error closed, got ${EXIT_WARNING_STATUS}"
fi

echo "Case: a failing backup fails the run"
expect_status_with_failing_restic backup "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Failed destinations: first second"
expect_snapshots "${FIRST_REPOSITORY_PATH}" 1

echo "Case: verify reports a working copy that the latest snapshot does not hold"
expect_status "${ERR_SECRETS_BACKUP_FAILED}" verify
expect_output "first: the latest snapshot differs from the working copy: ${VAULT_FILE_PATH}"

echo "Case: a snapshot whose check or restore fails does not make its destination up to date"
expect_status_with_failing_restic check "${ERR_SECRETS_BACKUP_FAILED}"
expect_snapshots "${FIRST_REPOSITORY_PATH}" 2
expect_status_with_failing_restic restore "${ERR_SECRETS_BACKUP_FAILED}"
expect_snapshots "${FIRST_REPOSITORY_PATH}" 3
expect_status 0
expect_output "first: backing up"
expect_output "second: backing up"
expect_snapshots "${FIRST_REPOSITORY_PATH}" 4
expect_snapshots "${SECOND_REPOSITORY_PATH}" 4
expect_status 0 verify

echo "Case: a new file that matches a secret pattern gets a snapshot"
NEW_VAULT_FILE_PATH="${CHECKOUT_PATH}/config/ansible/inventory/host_vars/host2/vault.yaml"
mkdir "$(dirname "${NEW_VAULT_FILE_PATH}")"
echo "new vault file" >"${NEW_VAULT_FILE_PATH}"
expect_status 0
expect_snapshots "${FIRST_REPOSITORY_PATH}" 5
expect_status 0 verify

echo "Case: verify reports a snapshot that holds a file the working copy lost"
rm "${NEW_VAULT_FILE_PATH}"
expect_status "${ERR_SECRETS_BACKUP_FAILED}" verify
expect_output "first: the latest snapshot holds 10 files, the working copy 9"

echo "Case: a destination out of reach fails the run, and the other one is backed up"
mv "${SECOND_REPOSITORY_PATH}" "${SECOND_REPOSITORY_PATH}-away"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Failed destinations: second"
mv "${SECOND_REPOSITORY_PATH}-away" "${SECOND_REPOSITORY_PATH}"
expect_snapshots "${FIRST_REPOSITORY_PATH}" 6
expect_snapshots "${SECOND_REPOSITORY_PATH}" 5
expect_status_with_failing_restic any "${ERR_SECRETS_BACKUP_FAILED}" status
expect_output "first: up to date"
expect_output "No record of a verified backup of the current secret files at: second."

echo "Case: the next run brings only the destination that failed up to date"
expect_status 0
expect_output "first: up to date"
expect_snapshots "${FIRST_REPOSITORY_PATH}" 6
expect_snapshots "${SECOND_REPOSITORY_PATH}" 6

echo "Case: the run mode makes the next backup of its destination write a snapshot"
expect_status 0 run first snapshots
expect_status 0
expect_output "first: backing up"
expect_output "second: up to date"
expect_snapshots "${FIRST_REPOSITORY_PATH}" 7

echo "Case: a backup fetches the snapshot of the secrets store first and holds what the fetch brings, and the other modes fetch nothing"
: >"${FETCH_STAND_IN_DIRECTORY_PATH}/calls"
echo "snapshot of the server" >"${FETCH_STAND_IN_DIRECTORY_PATH}/snapshot"
expect_status 0
expect_output "stand-in: a snapshot of the server is in place"
expect_output "first: backing up"
expect_snapshots "${FIRST_REPOSITORY_PATH}" 8
expect_snapshots "${SECOND_REPOSITORY_PATH}" 7
SNAPSHOT_NODES="$(restic_in_repository "${FIRST_REPOSITORY_PATH}" ls latest --json)"
if ! jq --exit-status --arg path "${STORE_SNAPSHOT_FILE_PATH}" 'select(.path == $path)' <<<"${SNAPSHOT_NODES}" >/dev/null; then
  fail "the backup does not hold the snapshot that the fetch brought"
fi
expect_status 0 status
expect_status 0 verify
expect_status 0 run first snapshots
expect_status 0 --help
if [ "$(<"${FETCH_STAND_IN_DIRECTORY_PATH}/calls")" != "fetch-snapshot true" ]; then
  fail "expected one fetch, by the backup, got: $(<"${FETCH_STAND_IN_DIRECTORY_PATH}/calls")"
fi

echo "Case: a fetch that leaves the snapshot behind does not hold the set back, and gives the run a status of its own, after its report"
echo "${ERR_OPENBAO_SNAPSHOT_REFUSED}" >"${FETCH_STAND_IN_DIRECTORY_PATH}/status"
echo "vault file, edited before a fetch that fails" >"${VAULT_FILE_PATH}"
expect_status "${ERR_SECRETS_BACKUP_SNAPSHOT_NOT_FRESH}"
expect_output "second: backing up"
expect_output "The snapshot of the secrets store in the set is not the newest of the server. scripts/run-openbao.sh fetch-snapshot ended with status ${ERR_OPENBAO_SNAPSHOT_REFUSED}:"
if [ "$(tail --lines=2 "${OUTPUT_FILE_PATH}")" != "stand-in: restoring the snapshot
stand-in: the snapshot is refused" ]; then
  fail "the run does not end with the report of the fetch"
fi
expect_snapshots "${FIRST_REPOSITORY_PATH}" 9
expect_snapshots "${SECOND_REPOSITORY_PATH}" 8
expect_status_with_failing_restic any 0 status
expect_status_with_failing_restic any "${ERR_SECRETS_BACKUP_SNAPSHOT_NOT_FRESH}"
expect_output "second: up to date"

echo "Case: a destination that fails gives the run its status, whatever the fetch did"
echo "vault file, edited before a backup that fails" >"${VAULT_FILE_PATH}"
expect_status_with_failing_restic backup "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Failed destinations: first second"
expect_output "fetch-snapshot ended with status ${ERR_OPENBAO_SNAPSHOT_REFUSED}:"

echo "Case: a fetch without its tools ends the run before any backup, and one that fails on its arguments does not"
echo "${ERR_MISSING_RUNTIME_DEPENDENCY}" >"${FETCH_STAND_IN_DIRECTORY_PATH}/status"
expect_status "${ERR_MISSING_RUNTIME_DEPENDENCY}"
expect_output "stand-in: the snapshot is refused"
if grep --fixed-strings "backing up" "${OUTPUT_FILE_PATH}" >/dev/null; then
  fail "a backup ran after a fetch without its tools"
fi
expect_snapshots "${FIRST_REPOSITORY_PATH}" 9
echo "${ERR_ARGUMENT_EVAL}" >"${FETCH_STAND_IN_DIRECTORY_PATH}/status"
expect_status "${ERR_SECRETS_BACKUP_SNAPSHOT_NOT_FRESH}"
expect_output "first: backing up"
expect_output "fetch-snapshot ended with status ${ERR_ARGUMENT_EVAL}:"
rm "${FETCH_STAND_IN_DIRECTORY_PATH}/status"
expect_snapshots "${FIRST_REPOSITORY_PATH}" 10
expect_snapshots "${SECOND_REPOSITORY_PATH}" 9
expect_status 0
expect_snapshots "${FIRST_REPOSITORY_PATH}" 10

echo "Case: a name pointed at another repository gets a backup there"
restic_in_repository "${THIRD_REPOSITORY_PATH}" init
cat >"${DESTINATIONS_FILE_PATH}" <<EOF
first ${THIRD_REPOSITORY_PATH}
second ${SECOND_REPOSITORY_PATH}
EOF
expect_status 0
expect_output "first: backing up"
expect_snapshots "${THIRD_REPOSITORY_PATH}" 1

echo "Case: a link in the recovery material of the secrets store fails the run before any fetch or backup"
FETCH_CALLS="$(<"${FETCH_STAND_IN_DIRECTORY_PATH}/calls")"
ln --symbolic "${SEAL_KEY_FILE_PATH}" "${CHECKOUT_PATH}/config/openbao/link"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Not a regular file: ${CHECKOUT_PATH}/config/openbao/link"
rm "${CHECKOUT_PATH}/config/openbao/link"
expect_snapshots "${THIRD_REPOSITORY_PATH}" 1

echo "Case: an extra path that is missing, a link, relative, or repeated fails the run before any fetch or backup"
echo "${TEST_DIRECTORY_PATH}/extra/missing" >>"${EXTRA_PATHS_FILE_PATH}"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Not a regular file: ${TEST_DIRECTORY_PATH}/extra/missing"
ln --symbolic "${EXTRA_FILE_PATH}" "${TEST_DIRECTORY_PATH}/extra/link"
echo "${TEST_DIRECTORY_PATH}/extra/link" >"${EXTRA_PATHS_FILE_PATH}"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Not a regular file: ${TEST_DIRECTORY_PATH}/extra/link"
echo "extra/id_test" >"${EXTRA_PATHS_FILE_PATH}"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Not an absolute path"
printf '%s\n' "${EXTRA_FILE_PATH}" "${EXTRA_FILE_PATH}" >"${EXTRA_PATHS_FILE_PATH}"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "In the set more than once: ${EXTRA_FILE_PATH}"
echo "${EXTRA_FILE_PATH}" >"${EXTRA_PATHS_FILE_PATH}"
expect_snapshots "${THIRD_REPOSITORY_PATH}" 1
if [ "$(<"${FETCH_STAND_IN_DIRECTORY_PATH}/calls")" != "${FETCH_CALLS}" ]; then
  fail "a run whose set is refused started a fetch, which changes the set"
fi

echo "Case: a destinations file that is malformed, empty, or missing fails the run"
cp "${DESTINATIONS_FILE_PATH}" "${DESTINATIONS_FILE_PATH}.saved"
echo "first" >"${DESTINATIONS_FILE_PATH}"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Expected a name"
echo "# Only a comment" >"${DESTINATIONS_FILE_PATH}"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "No destination in"
rm "${DESTINATIONS_FILE_PATH}"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "The destinations file does not exist"

echo "Case: the exit warning says nothing where the backup is not configured, and reports a broken configuration"
run_exit_warning_script
expect_no_output
echo "first" >"${DESTINATIONS_FILE_PATH}"
run_exit_warning_script
expect_output "Expected a name"
mv "${DESTINATIONS_FILE_PATH}.saved" "${DESTINATIONS_FILE_PATH}"

echo "Case: a damaged pack file fails verify"
PACK_FILE_PATHS="$(find "${SECOND_REPOSITORY_PATH}/data" -type f | LC_ALL=C sort)"
PACK_FILE_PATH="${PACK_FILE_PATHS%%$'\n'*}"
chmod u+w "${PACK_FILE_PATH}"
printf 'damage' | dd of="${PACK_FILE_PATH}" bs=1 seek=16 conv=notrunc status=none
expect_status "${ERR_SECRETS_BACKUP_FAILED}" verify
expect_output "Failed destinations: second"

echo "Case: a Git worktree and a checkout without the operator's key of the secrets store are refused"
rmdir "${CHECKOUT_PATH}/.git"
echo "gitdir: elsewhere" >"${CHECKOUT_PATH}/.git"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Run from the main checkout"
rm "${CHECKOUT_PATH}/.git"
mkdir "${CHECKOUT_PATH}/.git"
rm "${OPERATOR_KEY_FILE_PATH}"
expect_status "${ERR_SECRETS_BACKUP_FAILED}"
expect_output "Run from the main checkout"
expect_snapshots "${THIRD_REPOSITORY_PATH}" 1

echo "Case: an unknown destination and an unknown mode are usage errors, and the usage text names the modes"
expect_status "${ERR_ARGUMENT_EVAL}" run third snapshots
expect_status "${ERR_ARGUMENT_EVAL}" restore
expect_output "Not a mode: restore"
expect_output "Usage: scripts/backup-secrets.sh"
for HELP_OPTION in -h --help; do
  expect_status 0 "${HELP_OPTION}"
  for MODE_NAME in "backup (the default)" "status" "verify" "run <destination> <restic arguments>"; do
    expect_output "  ${MODE_NAME}"
  done
done

echo "All the cases passed"
