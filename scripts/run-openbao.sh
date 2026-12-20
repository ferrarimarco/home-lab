#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail
shopt -s inherit_errexit

# shellcheck source=/dev/null
. "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"

# Operates the secrets store from the workstation. The recovery material is
# what rebuilds the store: the seal keys and the operator's key, which Git
# ignores, and the operator's certificate, which is committed.

# One file per seal key, named after the key's identifier
OPENBAO_SEAL_KEYS_DIRECTORY_PATH="${OPENBAO_RECOVERY_DIRECTORY_PATH}/seal-keys"
OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH="${NIX_CONFIG_DIR_PATH}/certificates/operator.pem"

# Set from mktemp only: the cleanup deletes what this variable names
SCRATCH_DIRECTORY_PATH=

# The mode changes the secret files, so the exit reports a set without a backup
clean_up_and_warn() {
  if [ -n "${SCRATCH_DIRECTORY_PATH}" ]; then
    rm -rf -- "${SCRATCH_DIRECTORY_PATH}"
    SCRATCH_DIRECTORY_PATH=
  fi
  warn_about_secrets_without_backup
}
trap clean_up_and_warn EXIT

fail_recovery_material() {
  echo "${1}"
  exit "${ERR_OPENBAO_RECOVERY_MATERIAL}"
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

  # The keys are written with their final mode, and stay out of a directory
  # that others read while they are generated
  SCRATCH_DIRECTORY_PATH="$(mktemp --directory --tmpdir="${XDG_RUNTIME_DIR:-"${TMPDIR:-/tmp}"}" home-lab-openbao.XXXXXXXXXX)"
  install --directory --mode 700 "${OPENBAO_RECOVERY_DIRECTORY_PATH}" "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}"
  install --directory --mode 755 "$(dirname "${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}")"

  local identifier
  identifier="$(date --utc +%Y%m%d)-1"
  openssl rand -out "${SCRATCH_DIRECTORY_PATH}/seal.key" 32
  install --mode 600 "${SCRATCH_DIRECTORY_PATH}/seal.key" "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}/${identifier}.key"
  echo "Seal key ${identifier}: generated"

  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc \
    -days 3650 \
    -subj "/CN=home-lab-operator" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=clientAuth" \
    -keyout "${SCRATCH_DIRECTORY_PATH}/operator-key.pem" \
    -out "${SCRATCH_DIRECTORY_PATH}/operator.pem"
  install --mode 600 "${SCRATCH_DIRECTORY_PATH}/operator-key.pem" "${OPENBAO_OPERATOR_KEY_FILE_PATH}"
  install --mode 644 "${SCRATCH_DIRECTORY_PATH}/operator.pem" "${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}"
  echo "Operator's key pair: generated. Commit ${OPENBAO_OPERATOR_CERTIFICATE_FILE_PATH}"
}

# A file that is not a whole key would not open the storage it is kept for
check_seal_keys() {
  chmod 700 "${OPENBAO_RECOVERY_DIRECTORY_PATH}" "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}"

  local seal_key_file_paths
  seal_key_file_paths="$(find "${OPENBAO_SEAL_KEYS_DIRECTORY_PATH}" -mindepth 1 | LC_ALL=C sort)"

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
    echo "Seal key ${seal_key_file_name%.key}: in place"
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
  echo "Operator's key pair: in place"
}

MODE="${1:-}"

case "${MODE}" in
"recovery-material")
  # A Git worktree has a .git file, not a directory: material generated there
  # would be a second set, outside the backup
  if [ ! -d "${REPOSITORY_ROOT_PATH}/.git" ]; then
    fail_recovery_material "Run from the main checkout: ${REPOSITORY_ROOT_PATH} is a Git worktree."
  fi
  if ! is_command_available "openssl"; then
    echo "openssl is not available. Run inside the operations Nix development shell."
    exit "${ERR_MISSING_RUNTIME_DEPENDENCY}"
  fi

  umask 077
  generate_material_where_absent
  check_seal_keys
  check_operator_key_pair
  ;;
*)
  echo "Usage: ${0} recovery-material"
  exit "${ERR_ARGUMENT_EVAL}"
  ;;
esac
