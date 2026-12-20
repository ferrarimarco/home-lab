#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail
shopt -s inherit_errexit

SCRIPT_FULL_DIRECTORY_PATH="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
REPOSITORY_SCRIPTS_DIRECTORY_PATH="$(readlink -f "${SCRIPT_FULL_DIRECTORY_PATH}/../../scripts")"

# shellcheck source=/dev/null
. "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/common.sh"

# Runs scripts/run-openbao.sh inside a fixture checkout. The script finds its
# checkout from its own location, so the test runs a copy of it there.

TEST_DIRECTORY_PATH="$(mktemp --directory)"
# shellcheck disable=SC2064 # Once the path is set, we don't expect it to change
trap "rm -fr '${TEST_DIRECTORY_PATH}'" EXIT

CHECKOUT_PATH="${TEST_DIRECTORY_PATH}/checkout"
SCRIPT_TO_TEST_PATH="${CHECKOUT_PATH}/scripts/run-openbao.sh"
RECOVERY_DIRECTORY_PATH="${CHECKOUT_PATH}/config/openbao"
SEAL_KEYS_DIRECTORY_PATH="${RECOVERY_DIRECTORY_PATH}/seal-keys"
OPERATOR_KEY_FILE_PATH="${RECOVERY_DIRECTORY_PATH}/operator-key.pem"
OPERATOR_CERTIFICATE_FILE_PATH="${CHECKOUT_PATH}/config/nix/certificates/operator.pem"
OUTPUT_FILE_PATH="${TEST_DIRECTORY_PATH}/output"

export XDG_STATE_HOME="${TEST_DIRECTORY_PATH}/state"
export XDG_RUNTIME_DIR="${TEST_DIRECTORY_PATH}/runtime"

mkdir --parents \
  "${CHECKOUT_PATH}/scripts" \
  "${CHECKOUT_PATH}/config/nix" \
  "${XDG_RUNTIME_DIR}"
cp "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/common.sh" \
  "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/backup-secrets.sh" \
  "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/run-openbao.sh" \
  "${CHECKOUT_PATH}/scripts/"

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
    fail "a scratch directory outlived the run: ${leftovers}"
  fi
}

expect_output() {
  if ! grep --fixed-strings -- "${1}" "${OUTPUT_FILE_PATH}" >/dev/null; then
    fail "the output does not contain: ${1}"
  fi
}

expect_mode() {
  local actual_mode
  actual_mode="$(stat --format=%a "${2}")"
  if [ "${actual_mode}" != "${1}" ]; then
    fail "expected mode ${1} on ${2}, got ${actual_mode}"
  fi
}

# The path and the digest of every file of the material
material_digests() {
  local material_file_paths
  material_file_paths="$(find "${RECOVERY_DIRECTORY_PATH}" "${OPERATOR_CERTIFICATE_FILE_PATH}" -type f | LC_ALL=C sort)"
  local -a material_file_path_list
  readarray -t material_file_path_list <<<"${material_file_paths}"
  sha256sum -- "${material_file_path_list[@]}"
}

expect_unchanged_material() {
  local actual_material_digests
  actual_material_digests="$(material_digests)"
  if [ "${actual_material_digests}" != "${MATERIAL_DIGESTS}" ]; then
    fail "the material changed: ${actual_material_digests}"
  fi
}

echo "Case: a Git worktree is refused, and nothing is generated there"
echo "gitdir: elsewhere" >"${CHECKOUT_PATH}/.git"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Run from the main checkout"
if [ -e "${RECOVERY_DIRECTORY_PATH}" ]; then
  fail "the recovery directory exists in a worktree"
fi
rm "${CHECKOUT_PATH}/.git"
mkdir "${CHECKOUT_PATH}/.git"

echo "Case: a clone that holds the certificate alone is refused, and nothing is generated beside it"
mkdir --parents "$(dirname "${OPERATOR_CERTIFICATE_FILE_PATH}")"
echo "certificate" >"${OPERATOR_CERTIFICATE_FILE_PATH}"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Part of the recovery material is missing (a seal key, ${OPERATOR_KEY_FILE_PATH}) beside what exists (${OPERATOR_CERTIFICATE_FILE_PATH})"
if [ -e "${RECOVERY_DIRECTORY_PATH}" ]; then
  fail "the recovery directory exists beside a certificate without its key"
fi
rm "${OPERATOR_CERTIFICATE_FILE_PATH}"

echo "Case: the first run generates one seal key and the operator's key pair, readable by their owner only"
expect_status 0 recovery-material
SEAL_KEY_FILE_PATH="$(find "${SEAL_KEYS_DIRECTORY_PATH}" -mindepth 1)"
if [[ ! ${SEAL_KEY_FILE_PATH} =~ ^"${SEAL_KEYS_DIRECTORY_PATH}"/[0-9]{8}-1\.key$ ]]; then
  fail "the seal keys directory holds: ${SEAL_KEY_FILE_PATH}"
fi
SEAL_KEY_IDENTIFIER="$(basename "${SEAL_KEY_FILE_PATH}" .key)"
expect_output "Seal key ${SEAL_KEY_IDENTIFIER}: generated"
expect_output "Operator's key pair: generated"
expect_mode 700 "${RECOVERY_DIRECTORY_PATH}"
expect_mode 700 "${SEAL_KEYS_DIRECTORY_PATH}"
expect_mode 600 "${SEAL_KEY_FILE_PATH}"
expect_mode 600 "${OPERATOR_KEY_FILE_PATH}"
expect_mode 644 "${OPERATOR_CERTIFICATE_FILE_PATH}"
SEAL_KEY_SIZE="$(stat --format=%s "${SEAL_KEY_FILE_PATH}")"
if [ "${SEAL_KEY_SIZE}" -ne 32 ]; then
  fail "the seal key has ${SEAL_KEY_SIZE} bytes"
fi

echo "Case: the certificate is a P-256 one for client authentication alone, valid ten years, and not an authority"
CERTIFICATE_TEXT="$(openssl x509 -in "${OPERATOR_CERTIFICATE_FILE_PATH}" -noout -text)"
if ! grep --fixed-strings "ASN1 OID: prime256v1" <<<"${CERTIFICATE_TEXT}" >/dev/null; then
  fail "the certificate's key is not a P-256 one: ${CERTIFICATE_TEXT}"
fi
if ! grep --fixed-strings "Subject: CN=home-lab-operator" <<<"${CERTIFICATE_TEXT}" >/dev/null; then
  fail "the certificate's subject is not the operator: ${CERTIFICATE_TEXT}"
fi
CERTIFICATE_USAGE="$(openssl x509 -in "${OPERATOR_CERTIFICATE_FILE_PATH}" -noout -ext basicConstraints,keyUsage,extendedKeyUsage | sed 's/[[:space:]]*$//')"
EXPECTED_CERTIFICATE_USAGE="X509v3 Basic Constraints: critical
    CA:FALSE
X509v3 Key Usage: critical
    Digital Signature
X509v3 Extended Key Usage:
    TLS Web Client Authentication"
if [ "${CERTIFICATE_USAGE}" != "${EXPECTED_CERTIFICATE_USAGE}" ]; then
  fail "the certificate's usage is: ${CERTIFICATE_USAGE}"
fi
if ! openssl x509 -in "${OPERATOR_CERTIFICATE_FILE_PATH}" -noout -checkend "$((3649 * 86400))" >/dev/null; then
  fail "the certificate expires within 3649 days"
fi
if openssl x509 -in "${OPERATOR_CERTIFICATE_FILE_PATH}" -noout -checkend "$((3651 * 86400))" >/dev/null; then
  fail "the certificate is valid for more than 3651 days"
fi
if [ "$(openssl pkey -in "${OPERATOR_KEY_FILE_PATH}" -pubout)" != "$(openssl x509 -in "${OPERATOR_CERTIFICATE_FILE_PATH}" -noout -pubkey)" ]; then
  fail "the key is not the certificate's"
fi

echo "Case: a second run generates nothing and replaces nothing"
MATERIAL_DIGESTS="$(material_digests)"
expect_status 0 recovery-material
expect_output "Seal key ${SEAL_KEY_IDENTIFIER}: in place"
expect_output "Operator's key pair: in place"
expect_unchanged_material

echo "Case: the run reports a set without a backup on exit, where the set is the recovery material alone"
mkdir "${CHECKOUT_PATH}/config/secrets-backup"
echo "first ${TEST_DIRECTORY_PATH}/repository" >"${CHECKOUT_PATH}/config/secrets-backup/destinations"
expect_status 0 recovery-material
expect_output "No record of a verified backup of the current secret files at: first"
rm "${CHECKOUT_PATH}/config/secrets-backup/destinations"
rmdir "${CHECKOUT_PATH}/config/secrets-backup"

echo "Case: a part that is missing fails the run, and is not generated beside the others"
mv "${OPERATOR_CERTIFICATE_FILE_PATH}" "${TEST_DIRECTORY_PATH}/operator.pem"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Part of the recovery material is missing (${OPERATOR_CERTIFICATE_FILE_PATH}) beside what exists (a seal key, ${OPERATOR_KEY_FILE_PATH})"
if [ -e "${OPERATOR_CERTIFICATE_FILE_PATH}" ]; then
  fail "a certificate was generated for a key that exists"
fi
mv "${TEST_DIRECTORY_PATH}/operator.pem" "${OPERATOR_CERTIFICATE_FILE_PATH}"
mv "${OPERATOR_KEY_FILE_PATH}" "${TEST_DIRECTORY_PATH}/operator-key.pem"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Part of the recovery material is missing (${OPERATOR_KEY_FILE_PATH}) beside what exists (a seal key, ${OPERATOR_CERTIFICATE_FILE_PATH})"
if [ -e "${OPERATOR_KEY_FILE_PATH}" ]; then
  fail "a key was generated for a certificate that exists"
fi
mv "${TEST_DIRECTORY_PATH}/operator-key.pem" "${OPERATOR_KEY_FILE_PATH}"
mv "${SEAL_KEY_FILE_PATH}" "${TEST_DIRECTORY_PATH}/seal.key"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Part of the recovery material is missing (a seal key) beside what exists (${OPERATOR_KEY_FILE_PATH}, ${OPERATOR_CERTIFICATE_FILE_PATH})"
if [ -n "$(find "${SEAL_KEYS_DIRECTORY_PATH}" -mindepth 1)" ]; then
  fail "a seal key was generated beside a key pair that exists"
fi
mv "${TEST_DIRECTORY_PATH}/seal.key" "${SEAL_KEY_FILE_PATH}"
expect_status 0 recovery-material
expect_unchanged_material

echo "Case: a key of another certificate, a file that is not a key or not a certificate, and a link fail the run"
mv "${OPERATOR_KEY_FILE_PATH}" "${TEST_DIRECTORY_PATH}/operator-key.pem"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "${OPERATOR_KEY_FILE_PATH}" 2>/dev/null
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "is not the key of"
echo "not a key" >"${OPERATOR_KEY_FILE_PATH}"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Not a private key: ${OPERATOR_KEY_FILE_PATH}"
rm "${OPERATOR_KEY_FILE_PATH}"
ln --symbolic "${TEST_DIRECTORY_PATH}/operator-key.pem" "${OPERATOR_KEY_FILE_PATH}"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Not a regular file: ${OPERATOR_KEY_FILE_PATH}"
rm "${OPERATOR_KEY_FILE_PATH}"
mv "${TEST_DIRECTORY_PATH}/operator-key.pem" "${OPERATOR_KEY_FILE_PATH}"
mv "${OPERATOR_CERTIFICATE_FILE_PATH}" "${TEST_DIRECTORY_PATH}/operator.pem"
echo "not a certificate" >"${OPERATOR_CERTIFICATE_FILE_PATH}"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Not a certificate: ${OPERATOR_CERTIFICATE_FILE_PATH}"
mv "${TEST_DIRECTORY_PATH}/operator.pem" "${OPERATOR_CERTIFICATE_FILE_PATH}"
expect_status 0 recovery-material
expect_unchanged_material

echo "Case: a seal key that is truncated, a link, a directory, or misnamed fails the run, and no second key is generated"
cp --preserve=mode "${SEAL_KEY_FILE_PATH}" "${TEST_DIRECTORY_PATH}/seal.key"
truncate --size 31 "${SEAL_KEY_FILE_PATH}"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Not a seal key (a regular file of 32 bytes, named <date>-<serial>.key): ${SEAL_KEY_FILE_PATH}"
cp --preserve=mode "${TEST_DIRECTORY_PATH}/seal.key" "${SEAL_KEY_FILE_PATH}"
ln --symbolic "${SEAL_KEY_FILE_PATH}" "${SEAL_KEYS_DIRECTORY_PATH}/20260101-1.key"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Not a seal key (a regular file of 32 bytes, named <date>-<serial>.key): ${SEAL_KEYS_DIRECTORY_PATH}/20260101-1.key"
rm "${SEAL_KEYS_DIRECTORY_PATH}/20260101-1.key"
mkdir "${SEAL_KEYS_DIRECTORY_PATH}/20260101-1.key"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Not a seal key (a regular file of 32 bytes, named <date>-<serial>.key): ${SEAL_KEYS_DIRECTORY_PATH}/20260101-1.key"
rmdir "${SEAL_KEYS_DIRECTORY_PATH}/20260101-1.key"
cp --preserve=mode "${SEAL_KEY_FILE_PATH}" "${SEAL_KEYS_DIRECTORY_PATH}/copy.key"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "Not a seal key (a regular file of 32 bytes, named <date>-<serial>.key): ${SEAL_KEYS_DIRECTORY_PATH}/copy.key"
rm "${SEAL_KEYS_DIRECTORY_PATH}/copy.key"
expect_status 0 recovery-material
expect_unchanged_material

echo "Case: a run closes the modes that someone widened"
chmod 755 "${RECOVERY_DIRECTORY_PATH}" "${SEAL_KEYS_DIRECTORY_PATH}"
chmod 644 "${SEAL_KEY_FILE_PATH}" "${OPERATOR_KEY_FILE_PATH}"
expect_status 0 recovery-material
expect_mode 700 "${RECOVERY_DIRECTORY_PATH}"
expect_mode 700 "${SEAL_KEYS_DIRECTORY_PATH}"
expect_mode 600 "${SEAL_KEY_FILE_PATH}"
expect_mode 600 "${OPERATOR_KEY_FILE_PATH}"
expect_unchanged_material

echo "Case: a missing mode and an unknown mode are usage errors"
expect_status "${ERR_ARGUMENT_EVAL}"
expect_status "${ERR_ARGUMENT_EVAL}" first-run

echo "All the cases passed"
