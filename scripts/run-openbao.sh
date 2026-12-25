#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail
shopt -s inherit_errexit

# shellcheck source=/dev/null
. "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"

# Operates the secrets store from the workstation. The recovery material is
# what rebuilds the store: the seal keys, the operator's key, and the newest
# snapshot, which Git ignores, and the operator's certificate, which is
# committed. The temporary instance serves that snapshot from the workstation,
# and proves the snapshots that the server saves.

# One file per seal key, named after the key's identifier
OPENBAO_SEAL_KEYS_DIRECTORY_PATH="${OPENBAO_RECOVERY_DIRECTORY_PATH}/seal-keys"
OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH="${NIX_CONFIG_DIR_PATH}/certificates/operator.pem"
# What the server role declares: the self-initialization and the access model,
# as first-start.nix and declaration.nix, and the program that applies the
# access model
OPENBAO_SERVER_ROLE_DIRECTORY_PATH="${NIX_CONFIG_DIR_PATH}/roles/openbao-server"
OPENBAO_APPLY_DECLARATION_FILE_PATH="${OPENBAO_SERVER_ROLE_DIRECTORY_PATH}/apply-declaration.sh"
# The API port of the temporary instance; its cluster port is the next one
OPENBAO_TEMPORARY_INSTANCE_PORT="${OPENBAO_TEMPORARY_INSTANCE_PORT:-8200}"
# Where the server saves its snapshots: the node that holds the directory, as
# SSH reaches it, and the directory there
OPENBAO_SNAPSHOTS_SSH_DESTINATION="${OPENBAO_SNAPSHOTS_SSH_DESTINATION:-root@pve1.edge.lab.ferrari.how}"
OPENBAO_SNAPSHOTS_DIRECTORY_PATH="${OPENBAO_SNAPSHOTS_DIRECTORY_PATH:-/var/lib/openbao-state/secrets-pve1/snapshots}"

# Set from mktemp only: the cleanup deletes what this variable names
SCRATCH_DIRECTORY_PATH=
# The server of the temporary instance, while it runs
SERVER_PID=
# While the storage of the instance holds a write that no snapshot holds, the
# cleanup leaves the scratch directory in place, whatever ends the run
STORAGE_HOLDS_UNSAVED_WRITES="false"
# Set by a signal: the instance stops as it does at the operator's request
STOP_REQUESTED="false"
# How far ahead of the clock of the workstation the name of a snapshot of the
# server may be dated
SNAPSHOT_CLOCK_TOLERANCE_SECONDS=300
# The exit status for a snapshot that an instance does not take
SNAPSHOT_REFUSAL_STATUS="${ERR_OPENBAO_TEMPORARY_INSTANCE}"
CURRENT_SEAL_KEY_IDENTIFIER=
PREVIOUS_SEAL_KEY_IDENTIFIER=
OPERATOR_TOKEN=
MISSING_SUPPLIED_SECRETS=
MOUNT_NAME=

# A message that cannot be written, to a terminal that is gone or to a closed
# pipe, leaves the run and its exit status alone: the subshell takes the signal
# of a closed pipe
report() {
  (printf '%s\n' "${1}") 2>/dev/null || true
}

# The command that the operator pastes to log in as operator-admin
operator_login_command() {
  # shellcheck disable=SC2016 # The operator's shell runs the substitution
  printf 'export BAO_TOKEN="$(bao login -no-store -token-only -method=cert -client-cert=%q -client-key=%q name=operator-admin)"' \
    "${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}" "${OPENBAO_OPERATOR_KEY_FILE_PATH}"
}

stop_server() {
  if [ -n "${SERVER_PID}" ]; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
    SERVER_PID=
  fi
}

clean_up() {
  # A signal would end the wait for the server while it still writes to the
  # scratch directory
  trap '' INT TERM HUP
  stop_server
  if [ -n "${SCRATCH_DIRECTORY_PATH}" ]; then
    if [ "${STORAGE_HOLDS_UNSAVED_WRITES}" = "true" ]; then
      report "The storage of the instance holds writes that no snapshot holds. It stays in ${SCRATCH_DIRECTORY_PATH}, which a logout may empty. To save them, start its server:
  bao server -config=${SCRATCH_DIRECTORY_PATH}/config.json
and save a snapshot from another terminal:
  export BAO_ADDR=${BAO_ADDR:-}
  export BAO_CACERT=${SCRATCH_DIRECTORY_PATH}/listener.pem
  $(operator_login_command)
  bao operator raft snapshot save ${OPENBAO_SNAPSHOT_FILE_PATH}
Then stop the server and remove the directory." >&2 || true
    else
      rm -rf -- "${SCRATCH_DIRECTORY_PATH}"
    fi
    SCRATCH_DIRECTORY_PATH=
  fi
}

# The modes change the secret files, so the exit reports a set without a backup
clean_up_and_warn() {
  clean_up
  warn_about_secrets_without_backup
}
trap clean_up_and_warn EXIT

fail_recovery_material() {
  report "${1}"
  exit "${ERR_OPENBAO_RECOVERY_MATERIAL}"
}

fail_temporary_instance() {
  report "${1}"
  exit "${ERR_OPENBAO_TEMPORARY_INSTANCE}"
}

fail_snapshot() {
  report "${1}"
  exit "${SNAPSHOT_REFUSAL_STATUS}"
}

fail_snapshot_source() {
  report "${1}"
  exit "${ERR_OPENBAO_SNAPSHOT_SOURCE_OUT_OF_REACH}"
}

# What a run writes there, keys included, stays out of a directory that others
# read
create_scratch_directory() {
  SCRATCH_DIRECTORY_PATH="$(mktemp --directory --tmpdir="${XDG_RUNTIME_DIR:-"${TMPDIR:-/tmp}"}" home-lab-openbao.XXXXXXXXXX)"
}

# A Git worktree has a .git file, not a directory: the recovery material is in
# the main checkout, and material written in a worktree would be a second set,
# outside the backup
exit_unless_main_checkout() {
  if [ ! -d "${REPOSITORY_ROOT_PATH}/.git" ]; then
    fail_recovery_material "Run from the main checkout: ${REPOSITORY_ROOT_PATH} is a Git worktree."
  fi
}

exit_unless_commands_are_available() {
  local command_name
  for command_name in "$@"; do
    if ! is_command_available "${command_name}"; then
      report "${command_name} is not available. Run inside the operations Nix development shell."
      exit "${ERR_MISSING_RUNTIME_DEPENDENCY}"
    fi
  done
}

# generate_certificate <subject> <usage> <key file> <certificate file>
# [<subject alternative names>]: a self-signed certificate that is not an
# authority, with a P-256 key, valid ten years
generate_certificate() {
  local -a names_option=()
  if [ -n "${5:-}" ]; then
    names_option=(-addext "subjectAltName=${5}")
  fi
  # openssl reports its progress on the standard error, which may be gone
  if ! openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc \
    -days 3650 \
    -subj "/CN=${1}" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=${2}" \
    "${names_option[@]}" \
    -keyout "${3}" \
    -out "${4}" 2>"${SCRATCH_DIRECTORY_PATH}/openssl-error"; then
    report "$(<"${SCRATCH_DIRECTORY_PATH}/openssl-error")"
    return 1
  fi
}

# Generates the material where none of it exists. A new seal key opens no
# storage, and a new key pair cannot log in where the old certificate is
# registered, so no part is generated beside one that exists.
generate_material_where_absent() {
  local -a present_parts=()
  local -a missing_parts=()

  if [ -d "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}" ] && [ -n "$(find "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}" -mindepth 1 -print -quit)" ]; then
    present_parts+=("a seal key")
  else
    missing_parts+=("a seal key")
  fi
  local part_file_path
  for part_file_path in "${OPENBAO_OPERATOR_KEY_FILE_PATH}" "${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}"; do
    if [ -e "${part_file_path}" ] || [ -L "${part_file_path}" ]; then
      present_parts+=("${part_file_path}")
    else
      missing_parts+=("${part_file_path}")
    fi
  done

  if [ "${#missing_parts[@]}" -eq 0 ]; then
    return 0
  fi
  if [ "${#present_parts[@]}" -gt 0 ]; then
    local missing_list
    printf -v missing_list '%s, ' "${missing_parts[@]}"
    local present_list
    printf -v present_list '%s, ' "${present_parts[@]}"
    fail_recovery_material "Part of the recovery material is missing (${missing_list%, }) beside what exists (${present_list%, }). Restore the keys from the secret files backup and the certificate from Git; if none of it was put to use, remove what exists and run again."
  fi

  create_scratch_directory
  install --directory --mode 700 "${OPENBAO_RECOVERY_DIRECTORY_PATH}" "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}"
  install --directory --mode 755 "$(dirname "${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}")"

  local identifier
  identifier="$(date --utc +%Y%m%d)-1"
  openssl rand -out "${SCRATCH_DIRECTORY_PATH}/seal.key" 32 ||
    fail_recovery_material "The seal key was not generated."
  install --mode 600 "${SCRATCH_DIRECTORY_PATH}/seal.key" "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}/${identifier}.key"
  report "Seal key ${identifier}: generated"

  generate_certificate "home-lab-operator" "clientAuth" \
    "${SCRATCH_DIRECTORY_PATH}/operator-key.pem" "${SCRATCH_DIRECTORY_PATH}/operator.pem" ||
    fail_recovery_material "The operator's key pair was not generated."
  install --mode 600 "${SCRATCH_DIRECTORY_PATH}/operator-key.pem" "${OPENBAO_OPERATOR_KEY_FILE_PATH}"
  install --mode 644 "${SCRATCH_DIRECTORY_PATH}/operator.pem" "${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}"
  report "Operator's key pair: generated. Commit ${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}"
}

# A file that is not a whole key would not open the storage it is kept for
check_seal_keys() {
  local seal_key_file_paths=
  if [ -d "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}" ]; then
    seal_key_file_paths="$(find "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}" -mindepth 1 | LC_ALL=C sort)"
  fi
  if [ -z "${seal_key_file_paths}" ]; then
    fail_recovery_material "No seal key in ${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}. Restore the seal keys from the secret files backup."
  fi
  chmod 700 "${OPENBAO_RECOVERY_DIRECTORY_PATH}" "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}"

  local seal_key_file_path
  local seal_key_file_name
  while IFS= read -r seal_key_file_path; do
    seal_key_file_name="$(basename "${seal_key_file_path}")"
    if [[ ! ${seal_key_file_name} =~ ^[0-9]{8}-[0-9]+\.key$ ]] ||
      [ ! -f "${seal_key_file_path}" ] || [ -L "${seal_key_file_path}" ] ||
      [ "$(stat --format=%s "${seal_key_file_path}")" -ne 32 ]; then
      fail_recovery_material "Not a seal key (a regular file of 32 bytes, named <date>-<serial>.key): ${seal_key_file_path}"
    fi
    chmod 600 "${seal_key_file_path}"
    report "Seal key ${seal_key_file_name%.key}: in place"
  done <<<"${seal_key_file_paths}"
}

check_operator_key_pair() {
  local operator_file_path
  for operator_file_path in "${OPENBAO_OPERATOR_KEY_FILE_PATH}" "${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}"; do
    if [ ! -f "${operator_file_path}" ] || [ -L "${operator_file_path}" ]; then
      fail_recovery_material "Not a regular file: ${operator_file_path}"
    fi
  done
  chmod 600 "${OPENBAO_OPERATOR_KEY_FILE_PATH}"

  local key_public_key
  if ! key_public_key="$(openssl pkey -in "${OPENBAO_OPERATOR_KEY_FILE_PATH}" -pubout)"; then
    fail_recovery_material "Not a private key: ${OPENBAO_OPERATOR_KEY_FILE_PATH}"
  fi
  local certificate_public_key
  if ! certificate_public_key="$(openssl x509 -in "${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}" -noout -pubkey)"; then
    fail_recovery_material "Not a certificate: ${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}"
  fi
  if [ "${key_public_key}" != "${certificate_public_key}" ]; then
    fail_recovery_material "${OPENBAO_OPERATOR_KEY_FILE_PATH} is not the key of ${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}."
  fi
  report "Operator's key pair: in place"
}

# The seal keys that the server declares: the newest as the current one, and
# the one before it as the previous one, which opens the storage of a snapshot
# saved before a rotation moved the root key
select_seal_keys() {
  local seal_key_identifiers
  seal_key_identifiers="$(find "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}" -mindepth 1 -printf '%f\n' | sed 's/\.key$//' | LC_ALL=C sort --field-separator=- --key=1,1n --key=2,2n)"
  local -a seal_key_identifier_list
  readarray -t seal_key_identifier_list <<<"${seal_key_identifiers}"

  CURRENT_SEAL_KEY_IDENTIFIER="${seal_key_identifier_list[-1]}"
  if [ "${#seal_key_identifier_list[@]}" -gt 1 ]; then
    PREVIOUS_SEAL_KEY_IDENTIFIER="${seal_key_identifier_list[-2]}"
  fi
}

# A run renders what the snapshot holds, so the operator reads its age first
confirm_start() {
  if [ "${1}" = "first-run" ]; then
    report "A first run starts a new store: it creates provisioning/canary and the generated secrets of the declaration, and saves a snapshot as ${OPENBAO_SNAPSHOT_FILE_PATH}."
    confirm_with_yes
    return 0
  fi

  local snapshot_time
  snapshot_time="$(stat --format=%Y "${OPENBAO_SNAPSHOT_FILE_PATH}")"
  local current_time
  current_time="$(date +%s)"
  local snapshot_age="$((current_time - snapshot_time))"
  local snapshot_date
  snapshot_date="$(date --date="@${snapshot_time}" "+%Y-%m-%d %H:%M %Z")"

  report "The instance starts from the snapshot of ${snapshot_date}, $((snapshot_age / 86400)) days and $(((snapshot_age % 86400) / 3600)) hours old: a run renders what it holds, which rolls back a secret that was rotated since."
  if [ "${1}" = "rebuild" ]; then
    report "A rebuild replaces a server that is lost: when the instance stops, its snapshot takes the place of that one, and its age starts again."
  else
    report "What is written to the instance is lost when it stops: write secrets to the server alone."
  fi
  confirm_with_yes
}

confirm_with_yes() {
  report "Type yes to start it:"

  local answer=
  read -r answer || true
  if [ "${answer}" != "yes" ]; then
    fail_temporary_instance "Not confirmed: the instance was not started."
  fi
}

# An unsealed server refuses a login until it is the active node
instance_is_active() {
  local instance_status
  instance_status="$(bao status -format=json 2>/dev/null)" || return
  jq --exit-status '.initialized and (.sealed | not) and .is_self' <<<"${instance_status}" >/dev/null
}

# Each step returns its failure: the caller tests the function, which turns
# errexit off inside it
write_instance_files() {
  local cluster_port="$((OPENBAO_TEMPORARY_INSTANCE_PORT + 1))"

  generate_certificate "home-lab-temporary-instance" "serverAuth" \
    "${SCRATCH_DIRECTORY_PATH}/listener-key.pem" "${SCRATCH_DIRECTORY_PATH}/listener.pem" \
    "DNS:localhost,IP:127.0.0.1" || return 1

  # The login of the server itself, which applies the declaration: the
  # instance has a key pair of its own for it
  generate_certificate "home-lab-temporary-instance-local" "clientAuth" \
    "${SCRATCH_DIRECTORY_PATH}/local-key.pem" "${SCRATCH_DIRECTORY_PATH}/local.pem" || return 1

  local role_file_name
  for role_file_name in "first-start" "declaration"; do
    nix-instantiate --eval --strict --json "${OPENBAO_SERVER_ROLE_DIRECTORY_PATH}/${role_file_name}.nix" \
      --argstr operatorCertificateFile "${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}" \
      --argstr localCertificateFile "${SCRATCH_DIRECTORY_PATH}/local.pem" \
      >"${SCRATCH_DIRECTORY_PATH}/${role_file_name}.json" || return 1
  done
  MOUNT_NAME="$(jq --raw-output '.mount' "${SCRATCH_DIRECTORY_PATH}/declaration.json")" || return 1

  # A single node on the loopback interface takes the shortest Raft timings,
  # which a start and a restore wait for
  mkdir "${SCRATCH_DIRECTORY_PATH}/storage" || return 1
  jq --null-input \
    --arg directory "${SCRATCH_DIRECTORY_PATH}" \
    --arg port "${OPENBAO_TEMPORARY_INSTANCE_PORT}" \
    --arg cluster_port "${cluster_port}" \
    --arg seal_keys_directory "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}" \
    --arg current "${CURRENT_SEAL_KEY_IDENTIFIER}" \
    --arg previous "${PREVIOUS_SEAL_KEY_IDENTIFIER}" '
    {
      ui: false,
      pid_file: ($directory + "/server.pid"),
      api_addr: ("https://127.0.0.1:" + $port),
      cluster_addr: ("https://127.0.0.1:" + $cluster_port),
      storage: {raft: {path: ($directory + "/storage"), node_id: "workstation", performance_multiplier: 1}},
      listener: {tcp: {
        address: ("127.0.0.1:" + $port),
        cluster_address: ("127.0.0.1:" + $cluster_port),
        tls_cert_file: ($directory + "/listener.pem"),
        tls_key_file: ($directory + "/listener-key.pem")
      }},
      seal: {static: ({
        current_key_id: $current,
        current_key: ("file://" + $seal_keys_directory + "/" + $current + ".key")
      } + (if $previous == "" then {} else {
        previous_key_id: $previous,
        previous_key: ("file://" + $seal_keys_directory + "/" + $previous + ".key")
      } end))}
    }' >"${SCRATCH_DIRECTORY_PATH}/config.json" || return 1
}

start_instance() {
  if [ -z "${SCRATCH_DIRECTORY_PATH}" ]; then
    create_scratch_directory
  fi
  if ! write_instance_files; then
    fail_temporary_instance "The files of the instance were not written."
  fi

  # Job control gives the server a process group of its own, so an interrupt
  # typed at the terminal reaches this script alone, which stops the server
  # once the snapshot is saved
  set -o monitor
  bao server \
    -config="${SCRATCH_DIRECTORY_PATH}/config.json" \
    -config="${SCRATCH_DIRECTORY_PATH}/first-start.json" \
    >"${SCRATCH_DIRECTORY_PATH}/server.log" 2>&1 </dev/null &
  SERVER_PID="${!}"
  set +o monitor

  unset BAO_TOKEN VAULT_TOKEN
  export BAO_ADDR="https://127.0.0.1:${OPENBAO_TEMPORARY_INSTANCE_PORT}"
  export BAO_CACERT="${SCRATCH_DIRECTORY_PATH}/listener.pem"

  for _ in {1..60}; do
    if instance_is_active; then
      return 0
    fi
    if [ "${STOP_REQUESTED}" = "true" ]; then
      fail_temporary_instance "Stopped before the instance started."
    fi
    if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
      break
    fi
    # An interrupt typed at the terminal ends the sleep too
    sleep 0.5 || true
  done
  fail_temporary_instance "The instance did not start: $(tail --lines=5 "${SCRATCH_DIRECTORY_PATH}/server.log")"
}

# Sets OPERATOR_TOKEN, which the commands receive through their environment
log_in_as_operator_admin() {
  OPERATOR_TOKEN="$(bao login -no-store -token-only -method=cert \
    -client-cert="${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}" \
    -client-key="${OPENBAO_OPERATOR_KEY_FILE_PATH}" \
    name=operator-admin 2>"${SCRATCH_DIRECTORY_PATH}/client-error")"
}

# restore_snapshot <snapshot file>: restores it into the instance, and reads
# the canary from it
restore_snapshot() {
  local declared_seal_keys="${CURRENT_SEAL_KEY_IDENTIFIER}${PREVIOUS_SEAL_KEY_IDENTIFIER:+" and ${PREVIOUS_SEAL_KEY_IDENTIFIER}"}"

  if ! log_in_as_operator_admin; then
    fail_temporary_instance "The operator's certificate does not log in to the instance: $(<"${SCRATCH_DIRECTORY_PATH}/client-error")"
  fi
  if ! BAO_TOKEN="${OPERATOR_TOKEN}" bao operator raft snapshot restore "${1}" 2>"${SCRATCH_DIRECTORY_PATH}/client-error"; then
    fail_snapshot "The snapshot does not restore into an instance that declares the seal key ${declared_seal_keys}: $(<"${SCRATCH_DIRECTORY_PATH}/client-error")"
  fi

  # OpenBao answers the restore before it applies the snapshot and reads the
  # keys that the snapshot stores: until then the store of the first start
  # answers, which holds no canary, and the instance seals when no declared
  # seal key opens those keys
  local status_code
  local canary_failures=0
  for _ in {1..20}; do
    if log_in_as_operator_admin; then
      if BAO_TOKEN="${OPERATOR_TOKEN}" bao kv get -mount="${MOUNT_NAME}" -field=value provisioning/canary >/dev/null 2>"${SCRATCH_DIRECTORY_PATH}/client-error"; then
        return 0
      fi
      canary_failures="$((canary_failures + 1))"
      if [ "${canary_failures}" -ge 5 ]; then
        fail_snapshot "The snapshot does not hold provisioning/canary, or the operator does not read it there: $(<"${SCRATCH_DIRECTORY_PATH}/client-error")"
      fi
    fi
    status_code=0
    bao status >/dev/null 2>&1 || status_code="${?}"
    if [ "${status_code}" -eq 2 ]; then
      fail_snapshot "The instance sealed after the restore: the storage of the snapshot is under a seal key other than ${declared_seal_keys}."
    fi
    sleep 0.5 || true
  done
  fail_snapshot "The operator's certificate does not log in to the restored snapshot: $(<"${SCRATCH_DIRECTORY_PATH}/client-error")"
}

# A restored snapshot holds the certificate of the server that saved it under
# server-local, so the instance registers its own before it applies the
# declaration under that login
register_local_login() {
  local token_lifetime
  token_lifetime="$(jq --raw-output '.logins["server-local"].tokenLifetime' "${SCRATCH_DIRECTORY_PATH}/declaration.json")"
  if ! log_in_as_operator_admin ||
    ! BAO_TOKEN="${OPERATOR_TOKEN}" bao write auth/cert/certs/server-local \
      "certificate=@${SCRATCH_DIRECTORY_PATH}/local.pem" \
      token_policies=server-local \
      "token_ttl=${token_lifetime}" \
      "token_max_ttl=${token_lifetime}" >/dev/null 2>"${SCRATCH_DIRECTORY_PATH}/client-error"; then
    fail_temporary_instance "The operator does not register the instance's certificate under server-local: $(<"${SCRATCH_DIRECTORY_PATH}/client-error")"
  fi
}

# Runs the program that the unit of the server runs
apply_declaration() {
  if ! "${OPENBAO_APPLY_DECLARATION_FILE_PATH}" apply \
    "${SCRATCH_DIRECTORY_PATH}/declaration.json" "${SCRATCH_DIRECTORY_PATH}/local-key.pem" \
    >"${SCRATCH_DIRECTORY_PATH}/declaration-output" 2>&1; then
    fail_temporary_instance "The declaration was not applied: $(<"${SCRATCH_DIRECTORY_PATH}/declaration-output")"
  fi
  if [ -s "${SCRATCH_DIRECTORY_PATH}/declaration-output" ]; then
    report "$(<"${SCRATCH_DIRECTORY_PATH}/declaration-output")"
  fi
}

# Only the operator's tooling creates the canary, once: the check-and-set of 0
# refuses a store that holds one
create_canary() {
  if ! log_in_as_operator_admin ||
    ! BAO_TOKEN="${OPERATOR_TOKEN}" bao kv put -mount="${MOUNT_NAME}" -cas=0 provisioning/canary value=canary \
      >/dev/null 2>"${SCRATCH_DIRECTORY_PATH}/client-error"; then
    fail_temporary_instance "The operator does not create provisioning/canary: $(<"${SCRATCH_DIRECTORY_PATH}/client-error")"
  fi
}

# Sets MISSING_SUPPLIED_SECRETS to the paths of the supplied secrets that the
# store does not hold, one per line
find_missing_supplied_secrets() {
  local program_status=0
  MISSING_SUPPLIED_SECRETS="$("${OPENBAO_APPLY_DECLARATION_FILE_PATH}" missing-supplied \
    "${SCRATCH_DIRECTORY_PATH}/declaration.json" "${SCRATCH_DIRECTORY_PATH}/local-key.pem" \
    2>"${SCRATCH_DIRECTORY_PATH}/declaration-output")" || program_status="${?}"
  # Status 3 is the program's answer that one is missing
  if [ "${program_status}" -ne 0 ] && [ "${program_status}" -ne 3 ]; then
    fail_temporary_instance "The supplied secrets were not checked: $(<"${SCRATCH_DIRECTORY_PATH}/declaration-output")"
  fi
}

report_access() {
  report "For the runs, and for bao, in another terminal:"
  report "  export BAO_ADDR=${BAO_ADDR}"
  report "  export BAO_CACERT=${BAO_CACERT}"
}

# Returns once the operator presses Enter, and fails when the server exited by
# itself. The end of the input and a signal ask for the stop.
wait_for_enter() {
  local read_status
  while [ "${STOP_REQUESTED}" = "false" ]; do
    read_status=0
    read -r -t 2 || read_status="${?}"
    if [ "${read_status}" -eq 0 ]; then
      return 0
    fi
    # Above 128, the wait timed out or a signal ended it
    if [ "${read_status}" -le 128 ]; then
      STOP_REQUESTED="true"
      return 0
    fi
    if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
      return 1
    fi
  done
}

# A first run saves a snapshot once every supplied secret is written, before
# any run reads from the instance
wait_for_supplied_secrets() {
  while [ "${STOP_REQUESTED}" = "false" ]; do
    find_missing_supplied_secrets
    if [ -z "${MISSING_SUPPLIED_SECRETS}" ]; then
      if ! save_snapshot; then
        fail_temporary_instance "The snapshot of the instance was not saved."
      fi
      report "Every declared secret exists, and a snapshot is saved: ${OPENBAO_SNAPSHOT_FILE_PATH}"
      return 0
    fi
    report "The store lacks these supplied secrets:"
    report "${MISSING_SUPPLIED_SECRETS}"
    report_access
    report "Then write each one as operator-admin, whose token lasts $(jq --raw-output '.logins["operator-admin"].tokenLifetime' "${SCRATCH_DIRECTORY_PATH}/declaration.json"), its value on the standard input:"
    report "  $(operator_login_command)"
    report "  bao kv put -mount=${MOUNT_NAME} <path> value=-"
    report "Press Enter here once they are written."
    if ! wait_for_enter; then
      return 1
    fi
  done
}

# Returns once the operator asks for the stop, and fails when the server exited
# by itself
serve() {
  if [ "${STOP_REQUESTED}" = "true" ]; then
    return 0
  fi
  report "The instance serves the store."
  report_access
  report "Press Enter here to stop it, once the runs ended."
  wait_for_enter
}

# The Raft index of the storage, once every entry of the log is applied
raft_index() {
  local instance_status
  instance_status="$(bao status -format=json)" || return
  jq --raw-output 'if .raft_committed_index == .raft_applied_index then .raft_committed_index else "unapplied" end' <<<"${instance_status}"
}

# Replaces the snapshot of the recovery material with one that holds the last
# write. The caller tests the result, which turns errexit off here, so each
# command returns its own failure.
save_snapshot() {
  local scratch_snapshot_file_path="${SCRATCH_DIRECTORY_PATH}/store.snap"
  local new_snapshot_file_path="${OPENBAO_SNAPSHOT_FILE_PATH}.new"

  log_in_as_operator_admin || return

  local index_before_save
  local index_after_save
  for _ in {1..3}; do
    index_before_save="$(raft_index)" || return
    BAO_TOKEN="${OPERATOR_TOKEN}" bao operator raft snapshot save "${scratch_snapshot_file_path}" || return
    index_after_save="$(raft_index)" || return
    if [[ ${index_before_save} =~ ^[0-9]+$ ]] && [ "${index_before_save}" = "${index_after_save}" ]; then
      # The rename replaces the snapshot in one step
      install --mode 600 --no-target-directory "${scratch_snapshot_file_path}" "${new_snapshot_file_path}" || return
      mv --force --no-target-directory "${new_snapshot_file_path}" "${OPENBAO_SNAPSHOT_FILE_PATH}" || return
      return 0
    fi
  done
  report "The storage changed during each save: a run is writing to the instance."
  return 1
}

exit_unless_instance_can_start() {
  exit_unless_main_checkout
  exit_unless_commands_are_available "bao" "jq" "nix-instantiate" "openssl"
  # A leading zero would make the arithmetic on the port octal
  if [[ ! ${OPENBAO_TEMPORARY_INSTANCE_PORT} =~ ^[1-9][0-9]*$ ]]; then
    report "Not a port: OPENBAO_TEMPORARY_INSTANCE_PORT=${OPENBAO_TEMPORARY_INSTANCE_PORT}"
    exit "${ERR_ARGUMENT_EVAL}"
  fi
}

# run_on_snapshots_node <output file> <command>: runs a command on the node
# that holds the snapshots of the server. SSH ends with status 255 when it does
# not reach the node, does not log in there, or loses it: the keepalives end a
# session whose node stopped answering, which the connection timeout does not
# cover. Without a terminal, the output is the bytes that the command wrote.
run_on_snapshots_node() {
  local ssh_status=0
  ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 \
    "${OPENBAO_SNAPSHOTS_SSH_DESTINATION}" "${2}" \
    >"${1}" 2>"${SCRATCH_DIRECTORY_PATH}/ssh-error" </dev/null || ssh_status="${?}"
  if [ "${ssh_status}" -eq 255 ]; then
    fail_snapshot_source "SSH did not reach ${OPENBAO_SNAPSHOTS_SSH_DESTINATION}, did not log in there, or lost it, so the snapshot of the recovery material is not the newest of the server: $(<"${SCRATCH_DIRECTORY_PATH}/ssh-error")"
  fi
  if [ "${ssh_status}" -ne 0 ]; then
    fail_snapshot "The command on ${OPENBAO_SNAPSHOTS_SSH_DESTINATION} failed with status ${ssh_status}: $(<"${SCRATCH_DIRECTORY_PATH}/ssh-error")"
  fi
}

# Replaces the snapshot of the recovery material with the newest one of the
# server, once a temporary instance restored it and read the canary from it
fetch_snapshot() {
  exit_unless_instance_can_start
  if ! is_command_available "ssh"; then
    report "ssh is not available."
    exit "${ERR_MISSING_RUNTIME_DEPENDENCY}"
  fi
  # Both go into a command that a remote shell reads
  if [[ ! ${OPENBAO_SNAPSHOTS_SSH_DESTINATION} =~ ^[A-Za-z0-9_][A-Za-z0-9._@-]*$ ]] ||
    [[ ! ${OPENBAO_SNAPSHOTS_DIRECTORY_PATH} =~ ^(/[A-Za-z0-9._-]+)+$ ]]; then
    report "Not an SSH destination and the absolute path of a directory, of letters, digits, dots, hyphens, and underscores: OPENBAO_SNAPSHOTS_SSH_DESTINATION=${OPENBAO_SNAPSHOTS_SSH_DESTINATION} OPENBAO_SNAPSHOTS_DIRECTORY_PATH=${OPENBAO_SNAPSHOTS_DIRECTORY_PATH}"
    exit "${ERR_ARGUMENT_EVAL}"
  fi

  umask 077
  check_seal_keys
  check_operator_key_pair
  select_seal_keys
  SNAPSHOT_REFUSAL_STATUS="${ERR_OPENBAO_SNAPSHOT_REFUSED}"
  create_scratch_directory

  # The server names a snapshot after the time of its save, so the last of
  # those names is the newest, of a store with the canary or without it. A
  # file under another name is not the server's, whose retention leaves it
  # alone too.
  run_on_snapshots_node "${SCRATCH_DIRECTORY_PATH}/file-names" \
    "find ${OPENBAO_SNAPSHOTS_DIRECTORY_PATH} -mindepth 1 -maxdepth 1 -type f -printf '%f\\n'"
  local snapshot_name=
  local snapshot_stamp=0
  local file_name
  while IFS= read -r file_name; do
    # The base keeps a stamp that starts with a zero from being read as octal
    if [[ ${file_name} =~ ^store-([0-9]{8})T([0-9]{6})Z(\.without-canary)?\.snap$ ]] &&
      [ "$((10#${BASH_REMATCH[1]}${BASH_REMATCH[2]}))" -gt "${snapshot_stamp}" ]; then
      snapshot_name="${file_name}"
      snapshot_stamp="$((10#${BASH_REMATCH[1]}${BASH_REMATCH[2]}))"
    fi
  done <"${SCRATCH_DIRECTORY_PATH}/file-names"
  if [ -z "${snapshot_name}" ]; then
    fail_snapshot "No snapshot of the server in ${OPENBAO_SNAPSHOTS_DIRECTORY_PATH} on ${OPENBAO_SNAPSHOTS_SSH_DESTINATION}."
  fi
  local snapshot_time
  if ! snapshot_time="$(date --utc --date="${snapshot_stamp:0:4}-${snapshot_stamp:4:2}-${snapshot_stamp:6:2}T${snapshot_stamp:8:2}:${snapshot_stamp:10:2}:${snapshot_stamp:12:2}Z" +%s 2>/dev/null)"; then
    fail_snapshot "Not a time, in the name of a snapshot of the server: ${snapshot_name}"
  fi
  # Every later snapshot sorts before one that a clock running ahead named, on
  # the node and here, so the copy would stay that one with no failure
  if [ "${snapshot_time}" -gt "$(($(date +%s) + SNAPSHOT_CLOCK_TOLERANCE_SECONDS))" ]; then
    fail_snapshot "The newest snapshot of the server, ${snapshot_name}, is dated after now: the clock of the node ran ahead when it was saved, and every later snapshot sorts before it until it leaves ${OPENBAO_SNAPSHOTS_DIRECTORY_PATH} on ${OPENBAO_SNAPSHOTS_SSH_DESTINATION}."
  fi
  local snapshot_date
  snapshot_date="$(date --date="@${snapshot_time}" "+%Y-%m-%d %H:%M %Z")"

  # After a rebuild or a first run, the node holds the snapshots of the server
  # that was lost until the new one saves its first
  local current_time=
  if [ -f "${OPENBAO_SNAPSHOT_FILE_PATH}" ] && [ ! -L "${OPENBAO_SNAPSHOT_FILE_PATH}" ]; then
    current_time="$(stat --format=%Y "${OPENBAO_SNAPSHOT_FILE_PATH}")"
    if [ "${current_time}" -gt "${snapshot_time}" ]; then
      report "The snapshot of the recovery material, of $(date --date="@${current_time}" "+%Y-%m-%d %H:%M %Z"), is newer than the newest of the server, ${snapshot_name}: it stays in place."
      return 0
    fi
  fi

  local fetched_snapshot_file_path="${SCRATCH_DIRECTORY_PATH}/fetched.snap"
  run_on_snapshots_node "${fetched_snapshot_file_path}" "cat ${OPENBAO_SNAPSHOTS_DIRECTORY_PATH}/${snapshot_name}"
  if [ ! -s "${fetched_snapshot_file_path}" ]; then
    fail_snapshot "The snapshot ${snapshot_name} of the server is empty."
  fi
  if [ "${current_time}" = "${snapshot_time}" ] && cmp --silent "${fetched_snapshot_file_path}" "${OPENBAO_SNAPSHOT_FILE_PATH}"; then
    report "The snapshot of the recovery material is the newest of the server, ${snapshot_name}, of ${snapshot_date}."
    return 0
  fi

  report "Restoring the snapshot ${snapshot_name} of the server into a temporary instance."
  start_instance
  restore_snapshot "${fetched_snapshot_file_path}"
  stop_server

  # The time of the save is the age that a rebuild and an outage state
  touch --date="@${snapshot_time}" "${fetched_snapshot_file_path}"
  local new_snapshot_file_path="${OPENBAO_SNAPSHOT_FILE_PATH}.new"
  if ! install --mode 600 --preserve-timestamps --no-target-directory "${fetched_snapshot_file_path}" "${new_snapshot_file_path}" ||
    ! mv --force --no-target-directory "${new_snapshot_file_path}" "${OPENBAO_SNAPSHOT_FILE_PATH}"; then
    fail_snapshot "The snapshot ${snapshot_name} passed, and did not take the place of ${OPENBAO_SNAPSHOT_FILE_PATH}."
  fi
  report "The snapshot ${snapshot_name} of the server, of ${snapshot_date}, restores and holds the canary: it is now ${OPENBAO_SNAPSHOT_FILE_PATH}"
}

run_temporary_instance() {
  local mode="${1}"

  exit_unless_instance_can_start

  umask 077
  if [ "${mode}" = "first-run" ]; then
    # A first run would replace the snapshot of a store that exists
    if [ -e "${OPENBAO_SNAPSHOT_FILE_PATH}" ] || [ -L "${OPENBAO_SNAPSHOT_FILE_PATH}" ]; then
      fail_temporary_instance "A snapshot exists: ${OPENBAO_SNAPSHOT_FILE_PATH}. A first run is for a lab without a store: run a rebuild."
    fi
  elif [ ! -f "${OPENBAO_SNAPSHOT_FILE_PATH}" ] || [ -L "${OPENBAO_SNAPSHOT_FILE_PATH}" ]; then
    fail_temporary_instance "No snapshot to start from: ${OPENBAO_SNAPSHOT_FILE_PATH} is not a regular file. Restore it from the secret files backup."
  fi
  check_seal_keys
  check_operator_key_pair
  select_seal_keys

  confirm_start "${mode}"

  trap 'STOP_REQUESTED="true"' INT TERM HUP
  start_instance
  if [ "${mode}" != "first-run" ]; then
    restore_snapshot "${OPENBAO_SNAPSHOT_FILE_PATH}"
  fi

  if [ "${mode}" = "outage" ]; then
    if ! serve; then
      fail_temporary_instance "The server of the instance exited: $(tail --lines=5 "${SCRATCH_DIRECTORY_PATH}/server.log")"
    fi
    report "The instance stopped, and what was written to it is dropped."
    return 0
  fi

  STORAGE_HOLDS_UNSAVED_WRITES="true"
  if [ "${mode}" = "first-run" ]; then
    # The first pass creates the mount that the canary goes to, and the second
    # one what waits for the canary
    apply_declaration
    create_canary
    apply_declaration
    if ! wait_for_supplied_secrets; then
      fail_temporary_instance "The server of the instance exited: $(tail --lines=5 "${SCRATCH_DIRECTORY_PATH}/server.log")"
    fi
  else
    register_local_login
    apply_declaration
    find_missing_supplied_secrets
    if [ -n "${MISSING_SUPPLIED_SECRETS}" ]; then
      report "The store lacks these supplied secrets:"
      report "${MISSING_SUPPLIED_SECRETS}"
    fi
  fi
  if ! serve; then
    fail_temporary_instance "The server of the instance exited: $(tail --lines=5 "${SCRATCH_DIRECTORY_PATH}/server.log")"
  fi

  if ! save_snapshot; then
    fail_temporary_instance "The snapshot of the instance was not saved."
  fi
  STORAGE_HOLDS_UNSAVED_WRITES="false"
  report "The instance stopped, and its snapshot is saved: ${OPENBAO_SNAPSHOT_FILE_PATH}"
}

USAGE="Usage: ${0} <mode>

Operates the secrets store from the main checkout, inside the operations Nix
shell.

Modes:
  recovery-material
    Generates the first seal key and the operator's key pair where no part of
    them exists, then checks what exists.
  first-run
    Runs the temporary instance for a lab without a store: it creates
    provisioning/canary, applies the declaration, and saves a snapshot.
  rebuild
    Runs it from the snapshot, applies the declaration, and saves a snapshot
    when it stops.
  outage
    Serves the snapshot, and drops what is written.
  fetch-snapshot
    Copies the newest snapshot of the server from the node that holds them,
    over SSH, restores it into a temporary instance, and reads
    provisioning/canary from it. A snapshot that passes takes the place of
    the one of the recovery material, with the time of its save. One that is
    older than that one leaves it in place, and a file of the node under
    another name than the server's is left out. The run asks nothing, and
    scripts/backup-secrets.sh starts it before a backup.

The snapshot is ${OPENBAO_SNAPSHOT_FILE_PATH}.

Environment:
  OPENBAO_TEMPORARY_INSTANCE_PORT
    The API port of the instance on 127.0.0.1 (8200); the next one is its
    cluster port.
  OPENBAO_SNAPSHOTS_SSH_DESTINATION
    The node that holds the snapshots of the server, as SSH reaches it
    (${OPENBAO_SNAPSHOTS_SSH_DESTINATION}).
  OPENBAO_SNAPSHOTS_DIRECTORY_PATH
    The directory of the snapshots on that node
    (${OPENBAO_SNAPSHOTS_DIRECTORY_PATH}).

Exit status:
  ${ERR_ARGUMENT_EVAL}: a mode or a port that is not one, or, in the fetch-snapshot mode, a
    destination or a directory that is refused.
  ${ERR_MISSING_RUNTIME_DEPENDENCY}: a tool that is missing.
  ${ERR_OPENBAO_RECOVERY_MATERIAL}: recovery material that is missing, not usable, or not generated, or a
    Git worktree.
  ${ERR_OPENBAO_TEMPORARY_INSTANCE}: an instance that was not confirmed, did not start, or did not take the
    snapshot or the declaration, and a snapshot that was not saved.
  ${ERR_OPENBAO_SNAPSHOT_SOURCE_OUT_OF_REACH}: in the fetch-snapshot mode, a node that SSH does not reach, does not log
    in to, or loses.
  ${ERR_OPENBAO_SNAPSHOT_REFUSED}: in the fetch-snapshot mode, a node without a snapshot or whose command
    fails, and a snapshot that is dated after now, that is empty, that
    does not restore, whose
    storage no declared seal key opens, that does not hold the canary, or
    that passed and did not take the place of the one of the recovery
    material, which stays."

MODE="${1:-}"

case "${MODE}" in
"recovery-material")
  exit_unless_main_checkout
  exit_unless_commands_are_available "openssl"

  umask 077
  generate_material_where_absent
  check_seal_keys
  check_operator_key_pair
  ;;
"first-run" | "rebuild" | "outage")
  run_temporary_instance "${MODE}"
  ;;
"fetch-snapshot")
  fetch_snapshot
  ;;
"-h" | "--help")
  # No mode ran, so the exit has no set to report
  trap - EXIT
  report "${USAGE}"
  ;;
*)
  report "${USAGE}"
  exit "${ERR_ARGUMENT_EVAL}"
  ;;
esac
