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
# checkout from its own location, so the test runs a copy of it there. The
# temporary instance starts from snapshots of a store that the test builds.

TEST_DIRECTORY_PATH="$(mktemp --directory)"
# The processes that the test starts, while they run
FIXTURE_SERVER_PID=
INSTANCE_PID=
INSTANCE_SERVER_PID=
OUTPUT_READER_PID=

stop_fixture_server() {
  if [ -n "${FIXTURE_SERVER_PID}" ]; then
    kill "${FIXTURE_SERVER_PID}" 2>/dev/null || true
    wait "${FIXTURE_SERVER_PID}" 2>/dev/null || true
    FIXTURE_SERVER_PID=
  fi
}

# After this, the script of an instance writes to a pipe that nothing reads, as
# to a terminal that is gone
stop_output_reader() {
  if [ -n "${OUTPUT_READER_PID}" ]; then
    kill "${OUTPUT_READER_PID}" 2>/dev/null || true
    wait "${OUTPUT_READER_PID}" 2>/dev/null || true
    OUTPUT_READER_PID=
  fi
}

clean_up() {
  stop_fixture_server
  stop_output_reader
  if [ -n "${INSTANCE_PID}" ]; then
    kill "${INSTANCE_PID}" 2>/dev/null || true
    # The script waits for its server, so the server goes first
    if [ -n "${INSTANCE_SERVER_PID}" ]; then
      kill -KILL "${INSTANCE_SERVER_PID}" 2>/dev/null || true
    fi
    wait "${INSTANCE_PID}" 2>/dev/null || true
  fi
  # A server that outlived its script, which is what a failed case found
  if [ -n "${INSTANCE_SERVER_PID}" ]; then
    kill -KILL "${INSTANCE_SERVER_PID}" 2>/dev/null || true
  fi
  rm -fr "${TEST_DIRECTORY_PATH}"
}
trap clean_up EXIT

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
  "${CHECKOUT_PATH}/config/nix/roles/openbao-server" \
  "${XDG_RUNTIME_DIR}"
cp "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/../config/nix/roles/openbao-server/first-start.nix" \
  "${CHECKOUT_PATH}/config/nix/roles/openbao-server/"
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

# expect_status_without_output <status> <argument>...: runs the script with its
# output closed, where no message can be written
expect_status_without_output() {
  local expected_status="${1}"
  shift

  local actual_status=0
  "${SCRIPT_TO_TEST_PATH}" "$@" >&- 2>&- || actual_status="${?}"
  : >"${OUTPUT_FILE_PATH}"
  if [ "${actual_status}" -ne "${expected_status}" ]; then
    fail "expected status ${expected_status} with the output closed, got ${actual_status}, from: ${*:-"(no arguments)"}"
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

# The temporary instance. A fixture server builds the store that the snapshots
# come from: a mount, the canary, and an operator's login with the rights that
# a rebuild uses once the snapshot is restored.

FIXTURE_DIRECTORY_PATH="${TEST_DIRECTORY_PATH}/fixture"
SNAPSHOT_FILE_PATH="${RECOVERY_DIRECTORY_PATH}/store.snap"
INSTANCE_INPUT_FILE_PATH="${TEST_DIRECTORY_PATH}/instance-input"
INSTANCE_OUTPUT_PIPE_PATH="${TEST_DIRECTORY_PATH}/instance-output"
OLDEST_SEAL_KEY_IDENTIFIER="${SEAL_KEY_IDENTIFIER}"
OLDER_SEAL_KEY_IDENTIFIER="${SEAL_KEY_IDENTIFIER%-1}-2"
NEWER_SEAL_KEY_IDENTIFIER="${SEAL_KEY_IDENTIFIER%-1}-10"
OLDEST_SEAL_KEY_FILE_PATH="${SEAL_KEYS_DIRECTORY_PATH}/${OLDEST_SEAL_KEY_IDENTIFIER}.key"
OLDER_SEAL_KEY_FILE_PATH="${SEAL_KEYS_DIRECTORY_PATH}/${OLDER_SEAL_KEY_IDENTIFIER}.key"
NEWER_SEAL_KEY_FILE_PATH="${SEAL_KEYS_DIRECTORY_PATH}/${NEWER_SEAL_KEY_IDENTIFIER}.key"

is_port_in_use() {
  (exec 3<>"/dev/tcp/127.0.0.1/${1}") 2>/dev/null
}

for PORT_CANDIDATE in 18200 18300 18400 18500 18600; do
  if ! is_port_in_use "${PORT_CANDIDATE}" && ! is_port_in_use "$((PORT_CANDIDATE + 1))"; then
    export OPENBAO_TEMPORARY_INSTANCE_PORT="${PORT_CANDIDATE}"
    break
  fi
done
if [ -z "${OPENBAO_TEMPORARY_INSTANCE_PORT:-}" ]; then
  echo "FAILED: no free port for the instance"
  exit 1
fi
INSTANCE_ADDRESS="https://127.0.0.1:${OPENBAO_TEMPORARY_INSTANCE_PORT}"

# bao_as <login entry> <listener certificate> <argument>...: runs bao at the
# instance's address, logged in with the operator's certificate
bao_as() {
  local login_entry="${1}"
  local listener_certificate_file_path="${2}"
  shift 2

  local token
  token="$(BAO_ADDR="${INSTANCE_ADDRESS}" BAO_CACERT="${listener_certificate_file_path}" \
    bao login -no-store -token-only -method=cert \
    -client-cert="${OPERATOR_CERTIFICATE_FILE_PATH}" -client-key="${OPERATOR_KEY_FILE_PATH}" \
    name="${login_entry}")"
  BAO_ADDR="${INSTANCE_ADDRESS}" BAO_CACERT="${listener_certificate_file_path}" BAO_TOKEN="${token}" bao "$@"
}

# start_server <directory>: starts a server at the instance's address from the
# configuration and the listener certificate of a directory, and waits until
# it is active
start_server() {
  bao server -config="${1}/config.json" >"${FIXTURE_DIRECTORY_PATH}/server.log" 2>&1 </dev/null &
  FIXTURE_SERVER_PID="${!}"

  local server_status
  for _ in {1..60}; do
    if server_status="$(BAO_ADDR="${INSTANCE_ADDRESS}" BAO_CACERT="${1}/listener.pem" bao status -format=json 2>/dev/null)" &&
      jq --exit-status '.is_self' <<<"${server_status}" >/dev/null; then
      return 0
    fi
    sleep 0.5
  done
  echo "FAILED: the server did not start"
  cat "${FIXTURE_DIRECTORY_PATH}/server.log"
  exit 1
}

# The store that the snapshots come from, under the older of two seal keys
mkdir "${FIXTURE_DIRECTORY_PATH}" "${FIXTURE_DIRECTORY_PATH}/storage"
mv "${SEAL_KEY_FILE_PATH}" "${OLDER_SEAL_KEY_FILE_PATH}"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc -days 2 \
  -subj "/CN=fixture" -addext "subjectAltName=IP:127.0.0.1" \
  -keyout "${FIXTURE_DIRECTORY_PATH}/listener-key.pem" -out "${FIXTURE_DIRECTORY_PATH}/listener.pem" 2>/dev/null
jq --null-input \
  --arg directory "${FIXTURE_DIRECTORY_PATH}" \
  --arg port "${OPENBAO_TEMPORARY_INSTANCE_PORT}" \
  --arg cluster_port "$((OPENBAO_TEMPORARY_INSTANCE_PORT + 1))" \
  --arg seal_key_identifier "${OLDER_SEAL_KEY_IDENTIFIER}" \
  --arg seal_key_file_path "${OLDER_SEAL_KEY_FILE_PATH}" \
  --arg certificate_file_path "${OPERATOR_CERTIFICATE_FILE_PATH}" '
  def login($name): {("login-" + $name): {operation: "update", path: ("auth/cert/certs/" + $name),
    data: {certificate: {eval_type: "string", eval_source: "file", path: $certificate_file_path}, token_policies: [$name]}}};
  def policy($name; $rules): {("policy-" + $name): {operation: "update", path: ("sys/policies/acl/" + $name),
    data: {policy: $rules}}};
  {
    ui: false,
    api_addr: ("https://127.0.0.1:" + $port),
    cluster_addr: ("https://127.0.0.1:" + $cluster_port),
    storage: {raft: {path: ($directory + "/storage"), node_id: "fixture"}},
    listener: {tcp: {
      address: ("127.0.0.1:" + $port),
      cluster_address: ("127.0.0.1:" + $cluster_port),
      tls_cert_file: ($directory + "/listener.pem"),
      tls_key_file: ($directory + "/listener-key.pem")
    }},
    seal: {static: {current_key_id: $seal_key_identifier, current_key: ("file://" + $seal_key_file_path)}},
    initialize: [{logins: {request: [
      {"enable-certificate-logins": {operation: "update", path: "sys/auth/cert", data: {type: "cert"}}},
      policy("operator-admin"; "path \"lab/data/*\" { capabilities = [\"create\", \"read\", \"update\"] }\npath \"sys/storage/raft/snapshot\" { capabilities = [\"read\", \"update\"] }"),
      login("operator-admin"),
      policy("fixture-admin"; "path \"sys/mounts/lab\" { capabilities = [\"create\", \"update\"] }"),
      login("fixture-admin")
    ]}}]
  }' >"${FIXTURE_DIRECTORY_PATH}/config.json"
start_server "${FIXTURE_DIRECTORY_PATH}"
bao_as fixture-admin "${FIXTURE_DIRECTORY_PATH}/listener.pem" secrets enable -path=lab -version=2 kv >/dev/null
bao_as operator-admin "${FIXTURE_DIRECTORY_PATH}/listener.pem" operator raft snapshot save "${FIXTURE_DIRECTORY_PATH}/without-canary.snap" >/dev/null
CANARY_IS_WRITTEN="false"
for _ in {1..20}; do
  if bao_as operator-admin "${FIXTURE_DIRECTORY_PATH}/listener.pem" kv put -mount=lab provisioning/canary value=fixture >/dev/null 2>&1; then
    CANARY_IS_WRITTEN="true"
    break
  fi
  sleep 0.5
done
if [ "${CANARY_IS_WRITTEN}" != "true" ]; then
  echo "FAILED: the fixture store took no canary"
  exit 1
fi
bao_as operator-admin "${FIXTURE_DIRECTORY_PATH}/listener.pem" operator raft snapshot save "${FIXTURE_DIRECTORY_PATH}/store.snap" >/dev/null

# The path of the scratch directory of the instance, while one exists
instance_scratch_directory_path() {
  find "${XDG_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -name "home-lab-openbao.*"
}

# launch_instance <mode> [<output path>]: starts the script with its input held
# open, and confirms the start
launch_instance() {
  rm --force "${INSTANCE_INPUT_FILE_PATH}"
  mkfifo "${INSTANCE_INPUT_FILE_PATH}"
  # A process group of its own, as a script started from a terminal has
  set -o monitor
  "${SCRIPT_TO_TEST_PATH}" "${1}" <"${INSTANCE_INPUT_FILE_PATH}" >"${2:-"${OUTPUT_FILE_PATH}"}" 2>&1 &
  INSTANCE_PID="${!}"
  set +o monitor
  exec {INSTANCE_INPUT_FD}>"${INSTANCE_INPUT_FILE_PATH}"
  echo "yes" >&"${INSTANCE_INPUT_FD}"
}

# start_instance <mode> [<output path>]: launches the script, and waits until
# the instance serves
start_instance() {
  launch_instance "$@"

  for _ in {1..120}; do
    if grep --fixed-strings "Press Enter here to stop it" "${OUTPUT_FILE_PATH}" >/dev/null; then
      INSTANCE_SCRATCH_DIRECTORY_PATH="$(instance_scratch_directory_path)"
      INSTANCE_SERVER_PID="$(<"${INSTANCE_SCRATCH_DIRECTORY_PATH}/server.pid")"
      INSTANCE_LISTENER_CERTIFICATE_FILE_PATH="$(sed --quiet 's/^  export BAO_CACERT=//p' "${OUTPUT_FILE_PATH}")"
      if [ "$(sed --quiet 's/^  export BAO_ADDR=//p' "${OUTPUT_FILE_PATH}")" != "${INSTANCE_ADDRESS}" ]; then
        fail "the instance does not print its address"
      fi
      return 0
    fi
    if ! kill -0 "${INSTANCE_PID}" 2>/dev/null; then
      break
    fi
    sleep 0.5
  done
  fail "the instance does not serve"
}

# start_instance_behind_a_reader <mode>: the same, with the output of the script
# in a pipe, which a reader copies to the output file until a case stops it
start_instance_behind_a_reader() {
  rm --force "${INSTANCE_OUTPUT_PIPE_PATH}"
  mkfifo "${INSTANCE_OUTPUT_PIPE_PATH}"
  cat "${INSTANCE_OUTPUT_PIPE_PATH}" >"${OUTPUT_FILE_PATH}" &
  OUTPUT_READER_PID="${!}"
  start_instance "${1}" "${INSTANCE_OUTPUT_PIPE_PATH}"
}

# expect_instance_exit <status>: waits two minutes at most for the script, and
# checks that its server is gone
expect_instance_exit() {
  for _ in {1..240}; do
    if ! kill -0 "${INSTANCE_PID}" 2>/dev/null; then
      break
    fi
    sleep 0.5
  done
  if kill -0 "${INSTANCE_PID}" 2>/dev/null; then
    fail "the script of the instance does not stop"
  fi
  local actual_status=0
  wait "${INSTANCE_PID}" || actual_status="${?}"
  INSTANCE_PID=
  exec {INSTANCE_INPUT_FD}>&-
  if [ "${actual_status}" -ne "${1}" ]; then
    fail "expected status ${1} from the instance, got ${actual_status}"
  fi
  if kill -0 "${INSTANCE_SERVER_PID}" 2>/dev/null; then
    fail "the server of the instance outlived the run"
  fi
  INSTANCE_SERVER_PID=
}

expect_no_scratch_directory() {
  local leftovers
  leftovers="$(find "${XDG_RUNTIME_DIR}" -mindepth 1)"
  if [ -n "${leftovers}" ]; then
    fail "a scratch directory outlived the run: ${leftovers}"
  fi
}

# instance_secret <name>: prints a secret of the instance, as the operator
instance_secret() {
  bao_as operator-admin "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value "provisioning/${1}"
}

write_instance_secret() {
  bao_as operator-admin "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv put -mount=lab "provisioning/${1}" value="${1}" >/dev/null
}

expect_instance_secret() {
  local actual_value
  if ! actual_value="$(instance_secret "${1}" 2>&1)" || [ "${actual_value}" != "${2}" ]; then
    fail "expected ${2} in the secret ${1} of the instance, got: ${actual_value}"
  fi
}

# The instance answers that the secret does not exist, which an instance out
# of reach or a refused login does not
expect_no_instance_secret() {
  local answer
  if answer="$(instance_secret "${1}" 2>&1)" || [[ ${answer} != *"No value found at lab/data/provisioning/${1}"* ]]; then
    fail "expected no secret ${1} in the instance, got: ${answer}"
  fi
}

snapshot_digest() {
  sha256sum "${SNAPSHOT_FILE_PATH}"
}

echo "Case: without a snapshot, and from a Git worktree, no instance starts"
expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage </dev/null
expect_output "No snapshot to start from: ${SNAPSHOT_FILE_PATH}"
ln --symbolic "${FIXTURE_DIRECTORY_PATH}/store.snap" "${SNAPSHOT_FILE_PATH}"
expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage <<<"yes"
expect_output "No snapshot to start from: ${SNAPSHOT_FILE_PATH}"
rm "${SNAPSHOT_FILE_PATH}"
install --mode 600 "${FIXTURE_DIRECTORY_PATH}/store.snap" "${SNAPSHOT_FILE_PATH}"
rmdir "${CHECKOUT_PATH}/.git"
echo "gitdir: elsewhere" >"${CHECKOUT_PATH}/.git"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" rebuild <<<"yes"
expect_output "Run from the main checkout"
rm "${CHECKOUT_PATH}/.git"
mkdir "${CHECKOUT_PATH}/.git"

echo "Case: a port that is not a number, and a directory without a seal key, start no instance"
OPENBAO_TEMPORARY_INSTANCE_PORT="8200+1" expect_status "${ERR_ARGUMENT_EVAL}" outage <<<"yes"
expect_output "Not a port: OPENBAO_TEMPORARY_INSTANCE_PORT=8200+1"
OPENBAO_TEMPORARY_INSTANCE_PORT="08200" expect_status "${ERR_ARGUMENT_EVAL}" outage <<<"yes"
expect_output "Not a port: OPENBAO_TEMPORARY_INSTANCE_PORT=08200"
mv "${OLDER_SEAL_KEY_FILE_PATH}" "${TEST_DIRECTORY_PATH}/seal.key"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" outage <<<"yes"
expect_output "No seal key in ${SEAL_KEYS_DIRECTORY_PATH}"
rmdir "${SEAL_KEYS_DIRECTORY_PATH}"
expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" outage <<<"yes"
expect_output "No seal key in ${SEAL_KEYS_DIRECTORY_PATH}"
mkdir --mode 700 "${SEAL_KEYS_DIRECTORY_PATH}"
mv "${TEST_DIRECTORY_PATH}/seal.key" "${OLDER_SEAL_KEY_FILE_PATH}"

echo "Case: the run states the age of the snapshot, and starts nothing without the operator's yes"
expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" rebuild </dev/null
expect_output "0 days and 0 hours old"
expect_output "its snapshot takes the place of that one, and its age starts again"
expect_output "Not confirmed: the instance was not started."
# Elapsed seconds, which a day of the calendar is not across a clock change
touch --date="@$(($(date +%s) - 3 * 86400 - 5 * 3600 - 60))" "${SNAPSHOT_FILE_PATH}"
expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage <<<"no"
expect_output "3 days and 5 hours old"
expect_output "What is written to the instance is lost when it stops"
expect_output "Not confirmed: the instance was not started."

echo "Case: a run that cannot write its messages keeps its exit status"
expect_status_without_output 0 recovery-material
expect_status_without_output "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage <<<"no"
expect_status_without_output "${ERR_ARGUMENT_EVAL}" first-run

echo "Case: a port in use fails the start, with the server's error"
expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage <<<"yes"
expect_output "The instance did not start:"
expect_output "address already in use"
stop_fixture_server

echo "Case: an outage serves the snapshot at the printed address, and drops what was written"
SNAPSHOT_DIGEST="$(snapshot_digest)"
start_instance outage
expect_instance_secret canary fixture
write_instance_secret written-in-an-outage
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit 0
expect_output "what was written to it is dropped"
expect_no_scratch_directory
if [ "$(snapshot_digest)" != "${SNAPSHOT_DIGEST}" ]; then
  fail "an outage changed the snapshot"
fi

echo "Case: the end of the input stops an instance as Enter does"
expect_status 0 outage <<<"yes"
expect_output "Press Enter here to stop it"
expect_output "what was written to it is dropped"

echo "Case: signals that keep coming while an instance stops do not end the wait for its server"
start_instance outage
echo >&"${INSTANCE_INPUT_FD}"
for _ in {1..100}; do
  if ! kill -TERM "${INSTANCE_PID}" 2>/dev/null; then
    break
  fi
  sleep 0.02
done
expect_instance_exit 0
expect_no_scratch_directory

echo "Case: a rebuild saves a snapshot that holds its last write"
start_instance rebuild
expect_no_instance_secret written-in-an-outage
write_instance_secret written-in-a-rebuild
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit 0
expect_output "its snapshot is saved: ${SNAPSHOT_FILE_PATH}"
expect_no_scratch_directory
expect_mode 600 "${SNAPSHOT_FILE_PATH}"
if [ "$(snapshot_digest)" = "${SNAPSHOT_DIGEST}" ]; then
  fail "a rebuild left the snapshot as it was"
fi

echo "Case: an interrupt of the process group stops a rebuild as Enter does, the server last"
SNAPSHOT_DIGEST="$(snapshot_digest)"
start_instance rebuild
expect_instance_secret written-in-a-rebuild written-in-a-rebuild
write_instance_secret written-before-an-interrupt
kill -INT -- "-${INSTANCE_PID}"
expect_instance_exit 0
expect_output "its snapshot is saved: ${SNAPSHOT_FILE_PATH}"
expect_no_scratch_directory
if [ "$(snapshot_digest)" = "${SNAPSHOT_DIGEST}" ]; then
  fail "an interrupted rebuild left the snapshot as it was"
fi

echo "Case: a termination signal stops a rebuild as Enter does"
SNAPSHOT_DIGEST="$(snapshot_digest)"
start_instance rebuild
write_instance_secret written-before-a-termination
kill -TERM "${INSTANCE_PID}"
expect_instance_exit 0
expect_output "its snapshot is saved: ${SNAPSHOT_FILE_PATH}"
expect_no_scratch_directory
if [ "$(snapshot_digest)" = "${SNAPSHOT_DIGEST}" ]; then
  fail "a terminated rebuild left the snapshot as it was"
fi

echo "Case: a hangup stops a rebuild whose output is gone, which saves its snapshot and exits with status 0, the exit warning included"
SNAPSHOT_DIGEST="$(snapshot_digest)"
mkdir "${CHECKOUT_PATH}/config/secrets-backup"
echo "first ${TEST_DIRECTORY_PATH}/repository" >"${CHECKOUT_PATH}/config/secrets-backup/destinations"
start_instance_behind_a_reader rebuild
expect_instance_secret written-before-a-termination written-before-a-termination
write_instance_secret written-before-a-hangup
stop_output_reader
kill -HUP -- "-${INSTANCE_PID}"
expect_instance_exit 0
rm "${CHECKOUT_PATH}/config/secrets-backup/destinations"
rmdir "${CHECKOUT_PATH}/config/secrets-backup"
expect_no_scratch_directory
if [ "$(snapshot_digest)" = "${SNAPSHOT_DIGEST}" ]; then
  fail "a rebuild that a hangup stopped left the snapshot as it was"
fi

echo "Case: a rebuild whose output is gone and whose snapshot cannot be written keeps its status and the storage"
SNAPSHOT_DIGEST="$(snapshot_digest)"
start_instance_behind_a_reader rebuild
expect_instance_secret written-before-a-hangup written-before-a-hangup
mkdir "${SNAPSHOT_FILE_PATH}.new"
stop_output_reader
kill -HUP -- "-${INSTANCE_PID}"
expect_instance_exit "${ERR_OPENBAO_TEMPORARY_INSTANCE}"
if [ ! -d "${INSTANCE_SCRATCH_DIRECTORY_PATH}/storage" ]; then
  fail "the storage of a rebuild whose save failed, with its output gone, is gone"
fi
if [ "$(snapshot_digest)" != "${SNAPSHOT_DIGEST}" ]; then
  fail "a rebuild whose save failed, with its output gone, changed the snapshot"
fi
rmdir "${SNAPSHOT_FILE_PATH}.new"
rm --recursive "${INSTANCE_SCRATCH_DIRECTORY_PATH}"

echo "Case: a server that exits fails a rebuild, which keeps the storage and the snapshot"
SNAPSHOT_DIGEST="$(snapshot_digest)"
start_instance rebuild
expect_instance_secret written-before-an-interrupt written-before-an-interrupt
kill -KILL "${INSTANCE_SERVER_PID}"
expect_instance_exit "${ERR_OPENBAO_TEMPORARY_INSTANCE}"
expect_output "The server of the instance exited"
expect_output "It stays in ${INSTANCE_SCRATCH_DIRECTORY_PATH}"
if [ ! -d "${INSTANCE_SCRATCH_DIRECTORY_PATH}/storage" ]; then
  fail "the storage of a rebuild whose server exited is gone"
fi
if [ "$(snapshot_digest)" != "${SNAPSHOT_DIGEST}" ]; then
  fail "a rebuild whose server exited changed the snapshot"
fi
rm --recursive "${INSTANCE_SCRATCH_DIRECTORY_PATH}"

echo "Case: a snapshot that cannot be written fails a rebuild, which keeps a storage that starts again"
start_instance rebuild
write_instance_secret written-before-a-failed-save
mkdir "${SNAPSHOT_FILE_PATH}.new"
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit "${ERR_OPENBAO_TEMPORARY_INSTANCE}"
expect_output "The snapshot of the instance was not saved."
expect_output "start it with 'bao server -config=${INSTANCE_SCRATCH_DIRECTORY_PATH}/config.json'"
if [ "$(snapshot_digest)" != "${SNAPSHOT_DIGEST}" ]; then
  fail "a rebuild whose save failed changed the snapshot"
fi
rmdir "${SNAPSHOT_FILE_PATH}.new"
start_server "${INSTANCE_SCRATCH_DIRECTORY_PATH}"
expect_instance_secret written-before-a-failed-save written-before-a-failed-save
stop_fixture_server
rm --recursive "${INSTANCE_SCRATCH_DIRECTORY_PATH}"

echo "Case: a snapshot that cannot take the place of the old one fails a rebuild, which keeps the storage"
start_instance rebuild
mv "${SNAPSHOT_FILE_PATH}" "${TEST_DIRECTORY_PATH}/store.snap"
mkdir "${SNAPSHOT_FILE_PATH}"
touch "${SNAPSHOT_FILE_PATH}/in-the-way"
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit "${ERR_OPENBAO_TEMPORARY_INSTANCE}"
expect_output "The snapshot of the instance was not saved."
expect_output "It stays in ${INSTANCE_SCRATCH_DIRECTORY_PATH}"
if [ ! -d "${INSTANCE_SCRATCH_DIRECTORY_PATH}/storage" ]; then
  fail "the storage of a rebuild whose snapshot was not renamed is gone"
fi
rm --recursive "${SNAPSHOT_FILE_PATH}" "${INSTANCE_SCRATCH_DIRECTORY_PATH}"
rm --force "${SNAPSHOT_FILE_PATH}.new"
mv "${TEST_DIRECTORY_PATH}/store.snap" "${SNAPSHOT_FILE_PATH}"

echo "Case: a run that writes during each save fails a rebuild, which keeps the storage and the snapshot"
STAND_IN_DIRECTORY_PATH="${TEST_DIRECTORY_PATH}/stand-in"
mkdir "${STAND_IN_DIRECTORY_PATH}"
REAL_BAO_FILE_PATH="$(command -v bao)"
export REAL_BAO_FILE_PATH
# A bao that writes a secret before each save, with the token of the save
cat >"${STAND_IN_DIRECTORY_PATH}/bao" <<'STAND_IN'
#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

if [ "${1:-} ${2:-} ${3:-} ${4:-}" = "operator raft snapshot save" ]; then
  "${REAL_BAO_FILE_PATH}" kv put -mount=lab provisioning/written-during-a-save value=written >/dev/null
fi
exec "${REAL_BAO_FILE_PATH}" "$@"
STAND_IN
chmod +x "${STAND_IN_DIRECTORY_PATH}/bao"
PATH="${STAND_IN_DIRECTORY_PATH}:${PATH}" start_instance rebuild
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit "${ERR_OPENBAO_TEMPORARY_INSTANCE}"
expect_output "The storage changed during each save: a run is writing to the instance."
expect_output "It stays in ${INSTANCE_SCRATCH_DIRECTORY_PATH}"
if [ "$(snapshot_digest)" != "${SNAPSHOT_DIGEST}" ]; then
  fail "a rebuild whose saves a run wrote during changed the snapshot"
fi
rm --recursive "${INSTANCE_SCRATCH_DIRECTORY_PATH}"

echo "Case: a server that does not exit at the stop holds the script, signals included, until it is killed"
# A bao whose server ignores the stop: the signal reaches this shell alone
cat >"${STAND_IN_DIRECTORY_PATH}/bao" <<'STAND_IN'
#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

if [ "${1:-}" = "server" ]; then
  trap '' TERM
  "${REAL_BAO_FILE_PATH}" "$@" &
  wait "${!}"
  exit
fi
exec "${REAL_BAO_FILE_PATH}" "$@"
STAND_IN
PATH="${STAND_IN_DIRECTORY_PATH}:${PATH}" start_instance outage
echo >&"${INSTANCE_INPUT_FD}"
for _ in {1..40}; do
  if grep --fixed-strings "what was written to it is dropped" "${OUTPUT_FILE_PATH}" >/dev/null; then
    break
  fi
  sleep 0.5
done
kill -TERM "${INSTANCE_PID}"
sleep 3
if ! kill -0 "${INSTANCE_PID}" 2>/dev/null || ! kill -0 "${INSTANCE_SERVER_PID}" 2>/dev/null; then
  fail "the script did not wait for a server that does not exit"
fi
if [ ! -d "${INSTANCE_SCRATCH_DIRECTORY_PATH}" ]; then
  fail "the scratch directory was removed under a running server"
fi
kill -KILL "${INSTANCE_SERVER_PID}"
expect_instance_exit 0
expect_no_scratch_directory

# A bao that fails or alters the calls that the files of its directory name
export STAND_IN_DIRECTORY_PATH
cat >"${STAND_IN_DIRECTORY_PATH}/bao" <<'STAND_IN'
#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

case "${1:-}" in
login)
  if [ -e "${STAND_IN_DIRECTORY_PATH}/refuse-logins" ]; then
    echo "stand-in: the login is refused" >&2
    exit 2
  fi
  ;;
server)
  if [ -e "${STAND_IN_DIRECTORY_PATH}/server-never-starts" ]; then
    echo "${$}" >"${STAND_IN_DIRECTORY_PATH}/server.pid"
    exec sleep 60
  fi
  ;;
status)
  if [ "${2:-}" = "-format=json" ] && [ -e "${STAND_IN_DIRECTORY_PATH}/index-not-applied" ]; then
    "${REAL_BAO_FILE_PATH}" "$@" | jq '.raft_applied_index = .raft_committed_index - 1'
    exit
  fi
  ;;
kv)
  if [ "${2:-}" = "get" ] && [ -e "${STAND_IN_DIRECTORY_PATH}/canary-read-failures" ]; then
    REMAINING_FAILURES="$(<"${STAND_IN_DIRECTORY_PATH}/canary-read-failures")"
    if [ "${REMAINING_FAILURES}" -gt 0 ]; then
      echo "$((REMAINING_FAILURES - 1))" >"${STAND_IN_DIRECTORY_PATH}/canary-read-failures"
      echo "stand-in: the canary is not there yet" >&2
      exit 2
    fi
  fi
  ;;
operator)
  if [ "${2:-} ${3:-} ${4:-}" = "raft snapshot restore" ] && [ -e "${STAND_IN_DIRECTORY_PATH}/refuse-logins-after-restore" ]; then
    RESTORE_STATUS=0
    "${REAL_BAO_FILE_PATH}" "$@" || RESTORE_STATUS="${?}"
    touch "${STAND_IN_DIRECTORY_PATH}/refuse-logins"
    exit "${RESTORE_STATUS}"
  fi
  ;;
*) ;;
esac
exec "${REAL_BAO_FILE_PATH}" "$@"
STAND_IN

echo "Case: a login that is refused before the restore, and after it, fails the start"
touch "${STAND_IN_DIRECTORY_PATH}/refuse-logins"
PATH="${STAND_IN_DIRECTORY_PATH}:${PATH}" expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage <<<"yes"
expect_output "The operator's certificate does not log in to the instance: stand-in: the login is refused"
rm "${STAND_IN_DIRECTORY_PATH}/refuse-logins"
touch "${STAND_IN_DIRECTORY_PATH}/refuse-logins-after-restore"
PATH="${STAND_IN_DIRECTORY_PATH}:${PATH}" expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage <<<"yes"
expect_output "The operator's certificate does not log in to the restored snapshot: stand-in: the login is refused"
rm "${STAND_IN_DIRECTORY_PATH}/refuse-logins" "${STAND_IN_DIRECTORY_PATH}/refuse-logins-after-restore"

echo "Case: a login that is refused at the save fails a rebuild, which keeps the storage and the snapshot"
SNAPSHOT_DIGEST="$(snapshot_digest)"
PATH="${STAND_IN_DIRECTORY_PATH}:${PATH}" start_instance rebuild
touch "${STAND_IN_DIRECTORY_PATH}/refuse-logins"
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit "${ERR_OPENBAO_TEMPORARY_INSTANCE}"
expect_output "The snapshot of the instance was not saved."
expect_output "It stays in ${INSTANCE_SCRATCH_DIRECTORY_PATH}"
if [ "$(snapshot_digest)" != "${SNAPSHOT_DIGEST}" ]; then
  fail "a rebuild whose login was refused at the save changed the snapshot"
fi
rm "${STAND_IN_DIRECTORY_PATH}/refuse-logins"
rm --recursive "${INSTANCE_SCRATCH_DIRECTORY_PATH}"

echo "Case: an interrupt during the start stops the script, and leaves no server and no scratch directory"
touch "${STAND_IN_DIRECTORY_PATH}/server-never-starts"
PATH="${STAND_IN_DIRECTORY_PATH}:${PATH}" launch_instance outage
for _ in {1..60}; do
  if [ -s "${STAND_IN_DIRECTORY_PATH}/server.pid" ]; then
    break
  fi
  sleep 0.5
done
if [ ! -s "${STAND_IN_DIRECTORY_PATH}/server.pid" ]; then
  fail "the script did not start a server"
fi
INSTANCE_SERVER_PID="$(<"${STAND_IN_DIRECTORY_PATH}/server.pid")"
kill -INT -- "-${INSTANCE_PID}"
expect_instance_exit "${ERR_OPENBAO_TEMPORARY_INSTANCE}"
expect_output "Stopped before the instance started."
expect_no_scratch_directory
rm "${STAND_IN_DIRECTORY_PATH}/server-never-starts" "${STAND_IN_DIRECTORY_PATH}/server.pid"

echo "Case: a Raft index that is not applied fails a rebuild, which keeps the storage and the snapshot"
PATH="${STAND_IN_DIRECTORY_PATH}:${PATH}" start_instance rebuild
touch "${STAND_IN_DIRECTORY_PATH}/index-not-applied"
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit "${ERR_OPENBAO_TEMPORARY_INSTANCE}"
expect_output "The snapshot of the instance was not saved."
expect_output "It stays in ${INSTANCE_SCRATCH_DIRECTORY_PATH}"
if [ "$(snapshot_digest)" != "${SNAPSHOT_DIGEST}" ]; then
  fail "a rebuild whose index was not applied changed the snapshot"
fi
rm "${STAND_IN_DIRECTORY_PATH}/index-not-applied"
rm --recursive "${INSTANCE_SCRATCH_DIRECTORY_PATH}"

echo "Case: a canary that the instance does not hold yet, until the snapshot is applied, does not fail the start"
echo 3 >"${STAND_IN_DIRECTORY_PATH}/canary-read-failures"
PATH="${STAND_IN_DIRECTORY_PATH}:${PATH}" start_instance outage
if [ "$(<"${STAND_IN_DIRECTORY_PATH}/canary-read-failures")" -ne 0 ]; then
  fail "the script did not read the canary until it was there"
fi
expect_instance_secret canary fixture
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit 0
expect_no_scratch_directory
rm "${STAND_IN_DIRECTORY_PATH}/canary-read-failures"

echo "Case: a snapshot saved under a seal key that the instance does not declare is refused"
mv "${OLDER_SEAL_KEY_FILE_PATH}" "${TEST_DIRECTORY_PATH}/seal.key"
openssl rand -out "${OLDER_SEAL_KEY_FILE_PATH}" 32
expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage <<<"yes"
expect_output "The snapshot does not restore into an instance that declares the seal key ${OLDER_SEAL_KEY_IDENTIFIER}:"
mv "${TEST_DIRECTORY_PATH}/seal.key" "${OLDER_SEAL_KEY_FILE_PATH}"

echo "Case: a snapshot without the canary is refused"
mv "${SNAPSHOT_FILE_PATH}" "${TEST_DIRECTORY_PATH}/store.snap"
install --mode 600 "${FIXTURE_DIRECTORY_PATH}/without-canary.snap" "${SNAPSHOT_FILE_PATH}"
expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage <<<"yes"
expect_output "The snapshot does not hold provisioning/canary"
mv "${TEST_DIRECTORY_PATH}/store.snap" "${SNAPSHOT_FILE_PATH}"

echo "Case: with two seal keys, the newest is the current one, and the one before it opens a snapshot of its time"
openssl rand -out "${NEWER_SEAL_KEY_FILE_PATH}" 32
start_instance rebuild
DECLARED_SEAL_KEYS="$(jq --raw-output '.seal.static | "\(.current_key_id) \(.previous_key_id)"' "${INSTANCE_SCRATCH_DIRECTORY_PATH}/config.json")"
if [ "${DECLARED_SEAL_KEYS}" != "${NEWER_SEAL_KEY_IDENTIFIER} ${OLDER_SEAL_KEY_IDENTIFIER}" ]; then
  fail "the instance declares the seal keys: ${DECLARED_SEAL_KEYS}"
fi
expect_instance_secret canary fixture
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit 0
expect_no_scratch_directory

echo "Case: with three seal keys, the oldest is not declared"
openssl rand -out "${OLDEST_SEAL_KEY_FILE_PATH}" 32
start_instance outage
DECLARED_SEAL_KEYS="$(jq --raw-output '.seal.static | "\(.current_key_id) \(.previous_key_id)"' "${INSTANCE_SCRATCH_DIRECTORY_PATH}/config.json")"
if [ "${DECLARED_SEAL_KEYS}" != "${NEWER_SEAL_KEY_IDENTIFIER} ${OLDER_SEAL_KEY_IDENTIFIER}" ]; then
  fail "the instance declares the seal keys: ${DECLARED_SEAL_KEYS}"
fi
if grep --fixed-strings "${OLDEST_SEAL_KEY_IDENTIFIER}.key" "${INSTANCE_SCRATCH_DIRECTORY_PATH}/config.json" >/dev/null; then
  fail "the instance reads the oldest seal key"
fi
expect_instance_secret canary fixture
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit 0
expect_no_scratch_directory
rm "${OLDEST_SEAL_KEY_FILE_PATH}"

echo "Case: a snapshot that restores and whose storage no declared key opens fails the run"
mv "${OLDER_SEAL_KEY_FILE_PATH}" "${TEST_DIRECTORY_PATH}/seal.key"
expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage <<<"yes"
expect_output "The instance sealed after the restore: the storage of the snapshot is under a seal key other than ${NEWER_SEAL_KEY_IDENTIFIER}."
mv "${TEST_DIRECTORY_PATH}/seal.key" "${OLDER_SEAL_KEY_FILE_PATH}"
start_instance outage
expect_instance_secret canary fixture
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit 0
expect_no_scratch_directory

echo "Case: a missing mode and an unknown mode are usage errors"
expect_status "${ERR_ARGUMENT_EVAL}"
expect_status "${ERR_ARGUMENT_EVAL}" first-run

echo "All the cases passed"
