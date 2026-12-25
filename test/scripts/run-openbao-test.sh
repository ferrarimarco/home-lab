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
ROLE_DIRECTORY_PATH="${CHECKOUT_PATH}/config/nix/roles/openbao-server"
APPLY_DECLARATION_FILE_PATH="${ROLE_DIRECTORY_PATH}/apply-declaration.sh"
SAVE_SNAPSHOT_FILE_PATH="${ROLE_DIRECTORY_PATH}/save-snapshot.sh"
cp "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/../config/nix/roles/openbao-server/first-start.nix" \
  "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/../config/nix/roles/openbao-server/apply-declaration.sh" \
  "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/../config/nix/roles/openbao-server/save-snapshot.sh" \
  "${ROLE_DIRECTORY_PATH}/"
# The declaration of the role, which the fixture declarations extend
cp "${REPOSITORY_SCRIPTS_DIRECTORY_PATH}/../config/nix/roles/openbao-server/declaration.nix" \
  "${ROLE_DIRECTORY_PATH}/role-declaration.nix"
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

  local leftovers
  leftovers="$(find "${XDG_RUNTIME_DIR}" -mindepth 1)"
  if [ -n "${leftovers}" ]; then
    fail "a scratch directory outlived the run with the output closed: ${leftovers}"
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

echo "Case: a seal key that openssl does not generate fails the run, which installs nothing"
# An openssl whose command named by FAILING_OPENSSL_COMMAND fails
OPENSSL_STAND_IN_DIRECTORY_PATH="${TEST_DIRECTORY_PATH}/stand-in-openssl"
mkdir "${OPENSSL_STAND_IN_DIRECTORY_PATH}"
REAL_OPENSSL_FILE_PATH="$(command -v openssl)"
export REAL_OPENSSL_FILE_PATH
cat >"${OPENSSL_STAND_IN_DIRECTORY_PATH}/openssl" <<'STAND_IN'
#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

if [ "${1:-}" = "${FAILING_OPENSSL_COMMAND:-}" ]; then
  echo "stand-in: openssl ${1} fails" >&2
  exit 1
fi
exec "${REAL_OPENSSL_FILE_PATH}" "$@"
STAND_IN
chmod +x "${OPENSSL_STAND_IN_DIRECTORY_PATH}/openssl"
FAILING_OPENSSL_COMMAND="rand" PATH="${OPENSSL_STAND_IN_DIRECTORY_PATH}:${PATH}" \
  expect_status "${ERR_OPENBAO_RECOVERY_MATERIAL}" recovery-material
expect_output "The seal key was not generated."
if [ -n "$(find "${RECOVERY_DIRECTORY_PATH}" -type f)" ] || [ -e "${OPERATOR_CERTIFICATE_FILE_PATH}" ]; then
  fail "a run whose seal key was not generated installed a part of the recovery material"
fi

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
# come from, as the server does: the first start of the role, and its
# declaration, which the fixture extends with a host login, a password policy,
# and secrets of each kind, applied by the program of the role.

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
HOST_KEY_FILE_PATH="${FIXTURE_DIRECTORY_PATH}/host-key.pem"
HOST_CERTIFICATE_FILE_PATH="${FIXTURE_DIRECTORY_PATH}/host.pem"
SUPPLIED_SECRET_PATH="provisioning/ansible/all/supplied"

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

# bao_with <login entry> <certificate> <key> <listener certificate>
# <argument>...: runs bao at the instance's address, logged in under an entry
bao_with() {
  local login_entry="${1}"
  local certificate_file_path="${2}"
  local key_file_path="${3}"
  local listener_certificate_file_path="${4}"
  shift 4

  local token
  token="$(BAO_ADDR="${INSTANCE_ADDRESS}" BAO_CACERT="${listener_certificate_file_path}" \
    bao login -no-store -token-only -method=cert \
    -client-cert="${certificate_file_path}" -client-key="${key_file_path}" \
    name="${login_entry}")"
  BAO_ADDR="${INSTANCE_ADDRESS}" BAO_CACERT="${listener_certificate_file_path}" BAO_TOKEN="${token}" bao "$@"
}

# bao_as <login entry> <listener certificate> <argument>...: the same, with
# the operator's certificate
bao_as() {
  local login_entry="${1}"
  shift
  bao_with "${login_entry}" "${OPERATOR_CERTIFICATE_FILE_PATH}" "${OPERATOR_KEY_FILE_PATH}" "$@"
}

# apply_declaration <mode> <declaration file> <key of server-local> <listener
# certificate>: runs the program of the role at the instance's address
apply_declaration() {
  BAO_ADDR="${INSTANCE_ADDRESS}" BAO_CACERT="${4}" "${APPLY_DECLARATION_FILE_PATH}" "${1}" "${2}" "${3}"
}

# expect_denied <command>...: the store refuses the command for lack of a right
expect_denied() {
  local answer
  if answer="$("$@" 2>&1)" || [[ ${answer} != *"permission denied"* ]]; then
    fail "expected a refusal for lack of a right, from: ${*}, got: ${answer}"
  fi
}

# start_server <directory> [<second configuration file>]: starts a server at
# the instance's address from the configuration and the listener certificate of
# a directory, and waits until it is active
start_server() {
  bao server -config="${1}/config.json" ${2:+"-config=${2}"} >"${FIXTURE_DIRECTORY_PATH}/server.log" 2>&1 </dev/null &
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

# write_fixture_declaration <host logins> <more secrets>: the declaration of
# the checkout, as Nix expressions that extend the one of the role
write_fixture_declaration() {
  cat >"${ROLE_DIRECTORY_PATH}/declaration.nix" <<DECLARATION
{ operatorCertificateFile, localCertificateFile }@arguments:
let
  role = import ./role-declaration.nix arguments;
  hostLogins = ${1};
in
role
// {
  inherit hostLogins;
  policies =
    role.policies
    // builtins.mapAttrs (name: _: ''
      path "lab/data/hosts/\${builtins.substring 5 (-1) name}/*" {
        capabilities = ["read"]
      }
    '') hostLogins;
  passwordPolicies.fixture = ''
    length = 24
    rule "charset" {
      charset = "abcdefghijklmnopqrstuvwxyz"
    }
    rule "charset" {
      charset = "0123456789"
      min-chars = 2
    }
  '';
  secrets = [
    {
      path = "hosts/alpha/password";
      kind = "password";
      passwordPolicy = "fixture";
    }
    {
      path = "hosts/alpha/key";
      kind = "randomBytes";
      bytes = 32;
      encoding = "base64";
    }
    {
      path = "shared/hex";
      kind = "randomBytes";
      bytes = 16;
      encoding = "hex";
    }
    {
      path = "${SUPPLIED_SECRET_PATH}";
      kind = "supplied";
    }
  ]
  ++ ${2};
}
DECLARATION
}
WITH_THE_HOST="{ host-alpha = { certificateFile = \"${HOST_CERTIFICATE_FILE_PATH}\"; tokenLifetime = \"1h\"; }; }"

# evaluate_role_file <name> <local certificate> <output file>
evaluate_role_file() {
  nix-instantiate --eval --strict --json "${ROLE_DIRECTORY_PATH}/${1}.nix" \
    --argstr operatorCertificateFile "${OPERATOR_CERTIFICATE_FILE_PATH}" \
    --argstr localCertificateFile "${2}" >"${3}"
}

# The store that the snapshots come from, under the older of two seal keys
mkdir "${FIXTURE_DIRECTORY_PATH}" "${FIXTURE_DIRECTORY_PATH}/storage"
mv "${SEAL_KEY_FILE_PATH}" "${OLDER_SEAL_KEY_FILE_PATH}"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc -days 2 \
  -subj "/CN=fixture" -addext "subjectAltName=IP:127.0.0.1" \
  -keyout "${FIXTURE_DIRECTORY_PATH}/listener-key.pem" -out "${FIXTURE_DIRECTORY_PATH}/listener.pem" 2>/dev/null
for CLIENT_NAME in "local" "host"; do
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc -days 2 \
    -subj "/CN=fixture-${CLIENT_NAME}" -addext "extendedKeyUsage=clientAuth" \
    -keyout "${FIXTURE_DIRECTORY_PATH}/${CLIENT_NAME}-key.pem" -out "${FIXTURE_DIRECTORY_PATH}/${CLIENT_NAME}.pem" 2>/dev/null
done
write_fixture_declaration "${WITH_THE_HOST}" "[ ]"
evaluate_role_file first-start "${FIXTURE_DIRECTORY_PATH}/local.pem" "${FIXTURE_DIRECTORY_PATH}/first-start.json"
evaluate_role_file declaration "${FIXTURE_DIRECTORY_PATH}/local.pem" "${FIXTURE_DIRECTORY_PATH}/declaration.json"
jq --null-input \
  --arg directory "${FIXTURE_DIRECTORY_PATH}" \
  --arg port "${OPENBAO_TEMPORARY_INSTANCE_PORT}" \
  --arg cluster_port "$((OPENBAO_TEMPORARY_INSTANCE_PORT + 1))" \
  --arg seal_key_identifier "${OLDER_SEAL_KEY_IDENTIFIER}" \
  --arg seal_key_file_path "${OLDER_SEAL_KEY_FILE_PATH}" '
  {
    ui: false,
    api_addr: ("https://127.0.0.1:" + $port),
    cluster_addr: ("https://127.0.0.1:" + $cluster_port),
    storage: {raft: {path: ($directory + "/storage"), node_id: "fixture", performance_multiplier: 1}},
    listener: {tcp: {
      address: ("127.0.0.1:" + $port),
      cluster_address: ("127.0.0.1:" + $cluster_port),
      tls_cert_file: ($directory + "/listener.pem"),
      tls_key_file: ($directory + "/listener-key.pem")
    }},
    seal: {static: {current_key_id: $seal_key_identifier, current_key: ("file://" + $seal_key_file_path)}}
  }' >"${FIXTURE_DIRECTORY_PATH}/config.json"
start_server "${FIXTURE_DIRECTORY_PATH}" "${FIXTURE_DIRECTORY_PATH}/first-start.json"
FIXTURE_LISTENER_CERTIFICATE_FILE_PATH="${FIXTURE_DIRECTORY_PATH}/listener.pem"

# fixture_as_host <argument>...: runs bao on the fixture store as the host
fixture_as_host() {
  bao_with host-alpha "${HOST_CERTIFICATE_FILE_PATH}" "${HOST_KEY_FILE_PATH}" "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" "$@"
}

# fixture_as_local <argument>...: runs bao on the fixture store as the server
fixture_as_local() {
  bao_with server-local "${FIXTURE_DIRECTORY_PATH}/local.pem" "${FIXTURE_DIRECTORY_PATH}/local-key.pem" "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" "$@"
}

echo "Case: without the canary, the program registers no host login and creates no secret, and the server cannot create the canary"
if ! PROGRAM_OUTPUT="$(apply_declaration apply "${FIXTURE_DIRECTORY_PATH}/declaration.json" "${FIXTURE_DIRECTORY_PATH}/local-key.pem" "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" 2>&1)"; then
  echo "FAILED: the program does not apply the declaration to a new store: ${PROGRAM_OUTPUT}"
  exit 1
fi
EXPECTED_PROGRAM_OUTPUT="Mount lab: created
provisioning/canary does not exist: no host login is registered, and no secret is created."
if [ "${PROGRAM_OUTPUT}" != "${EXPECTED_PROGRAM_OUTPUT}" ]; then
  echo "FAILED: the program reports: ${PROGRAM_OUTPUT}"
  exit 1
fi
if HOST_ANSWER="$(fixture_as_host kv get -mount=lab hosts/alpha/password 2>&1)"; then
  echo "FAILED: the host logs in to a store without the canary: ${HOST_ANSWER}"
  exit 1
fi
if LISTING="$(bao_as operator-admin "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" kv list -format=json -mount=lab 2>&1)" || [ "${LISTING}" != "{}" ]; then
  echo "FAILED: a store without the canary holds: ${LISTING}"
  exit 1
fi
expect_denied fixture_as_local kv put -mount=lab -cas=0 provisioning/canary value=canary
bao_as operator-admin "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" operator raft snapshot save "${FIXTURE_DIRECTORY_PATH}/without-canary.snap" >/dev/null

echo "Case: with the canary, the program registers the host and creates each generated secret once, and names the supplied one that is missing"
bao_as operator-admin "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" kv put -mount=lab -cas=0 provisioning/canary value=fixture >/dev/null
if ! PROGRAM_OUTPUT="$(apply_declaration apply "${FIXTURE_DIRECTORY_PATH}/declaration.json" "${FIXTURE_DIRECTORY_PATH}/local-key.pem" "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" 2>&1)"; then
  echo "FAILED: the program does not apply the declaration once the canary exists: ${PROGRAM_OUTPUT}"
  exit 1
fi
EXPECTED_PROGRAM_OUTPUT="Secret hosts/alpha/password: created
Secret hosts/alpha/key: created
Secret shared/hex: created"
if [ "${PROGRAM_OUTPUT}" != "${EXPECTED_PROGRAM_OUTPUT}" ]; then
  echo "FAILED: the program reports: ${PROGRAM_OUTPUT}"
  exit 1
fi
FIXTURE_PASSWORD="$(fixture_as_host kv get -mount=lab -field=value hosts/alpha/password)"
if [[ ! ${FIXTURE_PASSWORD} =~ ^[a-z0-9]{24}$ ]] || [[ ! ${FIXTURE_PASSWORD} =~ [0-9].*[0-9] ]]; then
  echo "FAILED: the generated password does not follow its policy"
  exit 1
fi
FIXTURE_KEY_SIZE="$(fixture_as_host kv get -mount=lab -field=value hosts/alpha/key | base64 --decode | wc --bytes)"
if [ "${FIXTURE_KEY_SIZE}" -ne 32 ]; then
  echo "FAILED: the generated key decodes to ${FIXTURE_KEY_SIZE} bytes"
  exit 1
fi
FIXTURE_HEX="$(bao_as operator-provisioning "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value shared/hex)"
if [[ ! ${FIXTURE_HEX} =~ ^[0-9a-f]{32}$ ]]; then
  echo "FAILED: the generated bytes are not 16 bytes in hexadecimal"
  exit 1
fi
PROGRAM_OUTPUT="$(apply_declaration apply "${FIXTURE_DIRECTORY_PATH}/declaration.json" "${FIXTURE_DIRECTORY_PATH}/local-key.pem" "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" 2>&1)" || true
if [ -n "${PROGRAM_OUTPUT}" ] || [ "$(fixture_as_host kv get -mount=lab -field=value hosts/alpha/password)" != "${FIXTURE_PASSWORD}" ]; then
  echo "FAILED: a second pass of the program changed the store: ${PROGRAM_OUTPUT}"
  exit 1
fi
PROGRAM_STATUS=0
PROGRAM_OUTPUT="$(apply_declaration missing-supplied "${FIXTURE_DIRECTORY_PATH}/declaration.json" "${FIXTURE_DIRECTORY_PATH}/local-key.pem" "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}")" || PROGRAM_STATUS="${?}"
if [ "${PROGRAM_STATUS}" -ne 3 ] || [ "${PROGRAM_OUTPUT}" != "${SUPPLIED_SECRET_PATH}" ]; then
  echo "FAILED: the program reports the missing supplied secrets with status ${PROGRAM_STATUS}: ${PROGRAM_OUTPUT}"
  exit 1
fi

echo "Case: the program refuses a secret declared without a directory, before it logs in"
jq '.secrets += [{path: "without-a-directory", kind: "supplied"}]' \
  "${FIXTURE_DIRECTORY_PATH}/declaration.json" >"${TEST_DIRECTORY_PATH}/declaration-with-a-bare-path.json"
PROGRAM_STATUS=0
PROGRAM_OUTPUT="$(apply_declaration apply "${TEST_DIRECTORY_PATH}/declaration-with-a-bare-path.json" /nonexistent "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" 2>&1)" || PROGRAM_STATUS="${?}"
if [ "${PROGRAM_STATUS}" -ne 4 ] || [ "${PROGRAM_OUTPUT}" != "A secret of the declaration has a path without a directory." ]; then
  fail "the program answers a secret without a directory with status ${PROGRAM_STATUS}: ${PROGRAM_OUTPUT}"
fi

echo "Case: each login reads and writes what its policy grants, and nothing else"
expect_denied fixture_as_host kv get -mount=lab provisioning/canary
expect_denied fixture_as_host kv get -mount=lab shared/hex
expect_denied fixture_as_host kv put -mount=lab hosts/alpha/password value=replaced
expect_denied fixture_as_local kv get -mount=lab hosts/alpha/password
expect_denied fixture_as_local kv put -mount=lab hosts/alpha/password value=replaced
expect_denied fixture_as_local kv metadata delete -mount=lab hosts/alpha/password
expect_denied fixture_as_local operator raft snapshot restore "${FIXTURE_DIRECTORY_PATH}/without-canary.snap"
expect_denied fixture_as_local write -force sys/rotate/root
expect_denied bao_as operator-provisioning "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab hosts/alpha/password
expect_denied bao_as operator-provisioning "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" kv put -mount=lab provisioning/written value=written
expect_denied bao_as operator-provisioning "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" write -force sys/rotate/root
expect_denied bao_as operator-admin "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab hosts/alpha/password
expect_denied bao_as operator-admin "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab shared/hex
expect_denied bao_as operator-admin "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" kv put -mount=lab provisioning/canary value=replaced
expect_denied bao_as operator-admin "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" write sys/policies/acl/operator-admin policy='path "*" { capabilities = ["read"] }'
if [ "$(bao_as operator-provisioning "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value provisioning/canary)" != "fixture" ] ||
  [ "$(bao_as operator-admin "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value provisioning/canary)" != "fixture" ]; then
  echo "FAILED: the operator does not read the canary"
  exit 1
fi
fixture_as_local operator raft snapshot save "${FIXTURE_DIRECTORY_PATH}/local.snap" >/dev/null ||
  fail "the server does not save a snapshot"
if [ ! -s "${FIXTURE_DIRECTORY_PATH}/local.snap" ]; then
  fail "the snapshot that the server saved is empty"
fi
bao_as operator-admin "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" write -force sys/rotate/root >/dev/null ||
  fail "the operator does not rotate the root key"
# login_lifetime <login entry> <certificate> <key>: the lifetime of a token
login_lifetime() {
  BAO_ADDR="${INSTANCE_ADDRESS}" BAO_CACERT="${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" \
    bao login -no-store -format=json -method=cert -client-cert="${2}" -client-key="${3}" name="${1}" 2>/dev/null |
    jq '.auth.lease_duration'
}
LOGIN_LIFETIMES="$(login_lifetime operator-admin "${OPERATOR_CERTIFICATE_FILE_PATH}" "${OPERATOR_KEY_FILE_PATH}") $(login_lifetime operator-provisioning "${OPERATOR_CERTIFICATE_FILE_PATH}" "${OPERATOR_KEY_FILE_PATH}") $(login_lifetime server-local "${FIXTURE_DIRECTORY_PATH}/local.pem" "${FIXTURE_DIRECTORY_PATH}/local-key.pem") $(login_lifetime host-alpha "${HOST_CERTIFICATE_FILE_PATH}" "${HOST_KEY_FILE_PATH}")"
if [ "${LOGIN_LIFETIMES}" != "900 28800 900 3600" ]; then
  echo "FAILED: the tokens of the logins last: ${LOGIN_LIFETIMES}"
  exit 1
fi

echo "Case: a login registered without a lifetime gets tokens of 32 days"
# The default that the lifetimes of operator-admin and server-local are set
# against. A certificate logs in under each entry that registers it.
fixture_as_local write auth/cert/certs/without-a-lifetime \
  "certificate=@${HOST_CERTIFICATE_FILE_PATH}" token_policies=host-alpha >/dev/null ||
  fail "the server does not register a login without a lifetime"
DEFAULT_LOGIN_LIFETIME="$(login_lifetime without-a-lifetime "${HOST_CERTIFICATE_FILE_PATH}" "${HOST_KEY_FILE_PATH}")"
fixture_as_local delete auth/cert/certs/without-a-lifetime >/dev/null ||
  fail "the server does not remove the login without a lifetime"
if [ "${DEFAULT_LOGIN_LIFETIME}" != "$((32 * 86400))" ]; then
  echo "FAILED: the tokens of a login without a lifetime last ${DEFAULT_LOGIN_LIFETIME} seconds, not 32 days: the Logins section of the Secrets Management specification states the figure"
  exit 1
fi

bao_as operator-admin "${FIXTURE_LISTENER_CERTIFICATE_FILE_PATH}" operator raft snapshot save "${FIXTURE_DIRECTORY_PATH}/store.snap" >/dev/null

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

# wait_for_instance_output <text> [<count>]: waits until the output of the
# script holds the text, that many times, and reads where the instance is
wait_for_instance_output() {
  local occurrences
  for _ in {1..120}; do
    occurrences="$(grep --count --fixed-strings -- "${1}" "${OUTPUT_FILE_PATH}" || true)"
    if [ "${occurrences}" -ge "${2:-1}" ]; then
      INSTANCE_SCRATCH_DIRECTORY_PATH="$(instance_scratch_directory_path)"
      INSTANCE_SERVER_PID="$(<"${INSTANCE_SCRATCH_DIRECTORY_PATH}/server.pid")"
      INSTANCE_LISTENER_CERTIFICATE_FILE_PATH="${INSTANCE_SCRATCH_DIRECTORY_PATH}/listener.pem"
      return 0
    fi
    if ! kill -0 "${INSTANCE_PID}" 2>/dev/null; then
      break
    fi
    sleep 0.5
  done
  fail "the output of the instance does not hold, ${2:-1} times: ${1}"
}

# start_instance <mode> [<output path>]: launches the script, and waits until
# the instance serves at the address and with the certificate that it prints
start_instance() {
  launch_instance "$@"
  wait_for_instance_output "Press Enter here to stop it"
  if [ "$(sed --quiet 's/^  export BAO_ADDR=//p' "${OUTPUT_FILE_PATH}")" != "${INSTANCE_ADDRESS}" ] ||
    [ "$(sed --quiet 's/^  export BAO_CACERT=//p' "${OUTPUT_FILE_PATH}")" != "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" ]; then
    fail "the instance does not print its address and its certificate"
  fi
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

# instance_secret <name>: prints a secret of the instance, as a run reads it
instance_secret() {
  bao_as operator-provisioning "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value "provisioning/${1}"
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
expect_status_without_output "${ERR_ARGUMENT_EVAL}" unknown-mode

echo "Case: a certificate that openssl does not generate fails the start, with status ${ERR_OPENBAO_TEMPORARY_INSTANCE} and no scratch directory"
FAILING_OPENSSL_COMMAND="req" PATH="${OPENSSL_STAND_IN_DIRECTORY_PATH}:${PATH}" \
  expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" outage <<<"yes"
expect_output "stand-in: openssl req fails"
expect_output "The files of the instance were not written."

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

echo "Case: a rebuild applies the declaration under a login of its own, names the supplied secret that is missing, and saves a snapshot that holds its last write"
start_instance rebuild
expect_output "The store lacks these supplied secrets"
expect_output "${SUPPLIED_SECRET_PATH}"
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

echo "Case: a login declared without a lifetime fails a rebuild, which applies nothing and keeps the storage and the snapshot"
SNAPSHOT_DIGEST="$(snapshot_digest)"
write_fixture_declaration "{ host-alpha = { certificateFile = \"${HOST_CERTIFICATE_FILE_PATH}\"; }; }" "[ ]"
ACTUAL_STATUS=0
"${SCRIPT_TO_TEST_PATH}" rebuild <<<"yes" >"${OUTPUT_FILE_PATH}" 2>&1 || ACTUAL_STATUS="${?}"
write_fixture_declaration "${WITH_THE_HOST}" "[ ]"
if [ "${ACTUAL_STATUS}" -ne "${ERR_OPENBAO_TEMPORARY_INSTANCE}" ]; then
  fail "expected status ${ERR_OPENBAO_TEMPORARY_INSTANCE} from a rebuild whose declaration is refused, got ${ACTUAL_STATUS}"
fi
expect_output "The declaration was not applied: A login of the declaration lacks its certificateFile or its tokenLifetime."
INSTANCE_SCRATCH_DIRECTORY_PATH="$(instance_scratch_directory_path)"
expect_output "It stays in ${INSTANCE_SCRATCH_DIRECTORY_PATH}"
if [ -e "${INSTANCE_SCRATCH_DIRECTORY_PATH}/server.pid" ] && kill -0 "$(<"${INSTANCE_SCRATCH_DIRECTORY_PATH}/server.pid")" 2>/dev/null; then
  fail "the server of the instance outlived a rebuild whose declaration is refused"
fi
if [ "$(snapshot_digest)" != "${SNAPSHOT_DIGEST}" ]; then
  fail "a rebuild whose declaration is refused changed the snapshot"
fi
rm --recursive "${INSTANCE_SCRATCH_DIRECTORY_PATH}"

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
expect_output "  bao server -config=${INSTANCE_SCRATCH_DIRECTORY_PATH}/config.json"
expect_output "  export BAO_ADDR=${INSTANCE_ADDRESS}"
expect_output "  export BAO_CACERT=${INSTANCE_SCRATCH_DIRECTORY_PATH}/listener.pem"
expect_output "-client-key=${OPERATOR_KEY_FILE_PATH} name=operator-admin)"
expect_output "  bao operator raft snapshot save ${SNAPSHOT_FILE_PATH}"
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

# The snapshot program of the server, against a stand-in that answers its
# three calls as the files of its directory say: the failures are those that a
# real server does not make
SNAPSHOT_STAND_IN_DIRECTORY_PATH="${TEST_DIRECTORY_PATH}/stand-in-snapshot"
SAVED_SNAPSHOTS_DIRECTORY_PATH="${TEST_DIRECTORY_PATH}/saved-snapshots"
mkdir "${SNAPSHOT_STAND_IN_DIRECTORY_PATH}" "${SAVED_SNAPSHOTS_DIRECTORY_PATH}"
export SNAPSHOT_STAND_IN_DIRECTORY_PATH
cat >"${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/bao" <<'STAND_IN'
#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

case "${1}" in
"login")
  echo "stand-in-token"
  ;;
"list")
  cat "${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/listing"
  exit "$(<"${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/listing-status")"
  ;;
"operator")
  # operator raft snapshot save <file>
  cp "${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/snapshot" "${5}"
  ;;
*)
  echo "stand-in: unexpected call: ${*}" >&2
  exit 1
  ;;
esac
STAND_IN
chmod +x "${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/bao"
echo '{"mount": "lab", "logins": {"server-local": {"certificateFile": "/dev/null"}}}' >"${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/declaration.json"

# save_snapshot <expected status> <snapshots directory>
save_snapshot() {
  local actual_status=0
  PATH="${SNAPSHOT_STAND_IN_DIRECTORY_PATH}:${PATH}" "${SAVE_SNAPSHOT_FILE_PATH}" \
    "${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/declaration.json" /dev/null "${2}" >"${OUTPUT_FILE_PATH}" 2>&1 || actual_status="${?}"
  if [ "${actual_status}" -ne "${1}" ]; then
    cat "${OUTPUT_FILE_PATH}"
    fail "expected status ${1} from the snapshot program, got ${actual_status}"
  fi
}
# set_store_listing <status> <output>: what the store answers to the listing
set_store_listing() {
  echo "${1}" >"${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/listing-status"
  echo "${2}" >"${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/listing"
}
saved_snapshot_names() {
  find "${SAVED_SNAPSHOTS_DIRECTORY_PATH}" -mindepth 1 -maxdepth 1 ! -name '.*' -printf '%f\n' | LC_ALL=C sort
}
# The status of the snapshot program for a snapshot that it does not save
SNAPSHOT_PROGRAM_FAILURE_STATUS=3

echo "Case: the snapshot program refuses a directory that is not one, a store that does not answer whether it holds the canary, and an empty snapshot, and names a snapshot for what the store answers"
echo "snapshot" >"${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/snapshot"
set_store_listing 0 '["canary"]'
save_snapshot "${SNAPSHOT_PROGRAM_FAILURE_STATUS}" "${SAVED_SNAPSHOTS_DIRECTORY_PATH}/missing"
expect_output "Not a directory, given by its absolute path: ${SAVED_SNAPSHOTS_DIRECTORY_PATH}/missing"
(cd "${TEST_DIRECTORY_PATH}" && save_snapshot "${SNAPSHOT_PROGRAM_FAILURE_STATUS}" "saved-snapshots")
expect_output "Not a directory, given by its absolute path: saved-snapshots"
set_store_listing 1 ''
save_snapshot "${SNAPSHOT_PROGRAM_FAILURE_STATUS}" "${SAVED_SNAPSHOTS_DIRECTORY_PATH}"
expect_output "The store does not answer whether it holds provisioning/canary."
# The status of an empty listing, with an answer that is not one
set_store_listing 2 '{"errors": ["permission denied"]}'
save_snapshot "${SNAPSHOT_PROGRAM_FAILURE_STATUS}" "${SAVED_SNAPSHOTS_DIRECTORY_PATH}"
expect_output "The store does not answer whether it holds provisioning/canary."
set_store_listing 2 '{}'
: >"${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/snapshot"
save_snapshot "${SNAPSHOT_PROGRAM_FAILURE_STATUS}" "${SAVED_SNAPSHOTS_DIRECTORY_PATH}"
expect_output "The snapshot is empty:"
if [ -n "$(saved_snapshot_names)" ]; then
  fail "the snapshot program saved a snapshot that it refused: $(saved_snapshot_names)"
fi
echo "snapshot" >"${SNAPSHOT_STAND_IN_DIRECTORY_PATH}/snapshot"
save_snapshot 0 "${SAVED_SNAPSHOTS_DIRECTORY_PATH}"
if [[ ! "$(saved_snapshot_names)" =~ ^store-[0-9]{8}T[0-9]{6}Z\.without-canary\.snap$ ]]; then
  fail "expected one snapshot of a store without the canary, got: $(saved_snapshot_names)"
fi
if [ -n "$(find "${SAVED_SNAPSHOTS_DIRECTORY_PATH}" -mindepth 1 -name '.*')" ]; then
  fail "a run that saved a snapshot left the file of the run that failed"
fi
set_store_listing 0 '["canary", "other"]'
save_snapshot 0 "${SAVED_SNAPSHOTS_DIRECTORY_PATH}"
if [[ ! "$(saved_snapshot_names | head --lines=1)" =~ ^store-[0-9]{8}T[0-9]{6}Z\.snap$ ]] || [ "$(saved_snapshot_names | wc --lines)" -ne 2 ]; then
  fail "expected a second snapshot, of a store with the canary, got: $(saved_snapshot_names)"
fi

# The fetch reads the snapshots of the server over SSH: the stand-in runs the
# command here, against a directory of the test, or fails as SSH does when it
# does not reach the node
SSH_STAND_IN_DIRECTORY_PATH="${TEST_DIRECTORY_PATH}/stand-in-ssh"
SERVER_SNAPSHOTS_DIRECTORY_PATH="${TEST_DIRECTORY_PATH}/server-snapshots"
mkdir "${SSH_STAND_IN_DIRECTORY_PATH}" "${SERVER_SNAPSHOTS_DIRECTORY_PATH}"
export SSH_STAND_IN_DIRECTORY_PATH
cat >"${SSH_STAND_IN_DIRECTORY_PATH}/ssh" <<'STAND_IN'
#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

printf '%s\n' "${*:1:${#}-1}" >"${SSH_STAND_IN_DIRECTORY_PATH}/arguments"
if [ -e "${SSH_STAND_IN_DIRECTORY_PATH}/out-of-reach" ]; then
  echo "ssh: connect to host node.fixture port 22: No route to host" >&2
  exit 255
fi
exec bash -c "${@: -1}"
STAND_IN
chmod +x "${SSH_STAND_IN_DIRECTORY_PATH}/ssh"

# fetch_snapshot <expected status>: runs the mode against the stand-in, with
# no input to answer a question from
fetch_snapshot() {
  PATH="${SSH_STAND_IN_DIRECTORY_PATH}:${PATH}" \
    OPENBAO_SNAPSHOTS_SSH_DESTINATION="root@node.fixture" \
    OPENBAO_SNAPSHOTS_DIRECTORY_PATH="${SERVER_SNAPSHOTS_DIRECTORY_PATH}" \
    expect_status "${1}" fetch-snapshot </dev/null
}

# server_snapshot_name <seconds after the snapshot of the recovery material>
# [<kind suffix>]: the name that the server gives a snapshot saved then
server_snapshot_name() {
  date --utc --date="@$((RECOVERY_SNAPSHOT_TIME + ${1}))" "+store-%Y%m%dT%H%M%SZ${2:-}.snap"
}

expect_unchanged_snapshot() {
  if [ "$(snapshot_digest)" != "${RECOVERY_SNAPSHOT_DIGEST}" ] || [ "$(stat --format=%Y "${SNAPSHOT_FILE_PATH}")" != "${RECOVERY_SNAPSHOT_TIME}" ]; then
    fail "${1}"
  fi
  if [ -e "${SNAPSHOT_FILE_PATH}.new" ]; then
    fail "a fetch left a file beside the snapshot of the recovery material"
  fi
}

RECOVERY_SNAPSHOT_TIME="$(stat --format=%Y "${SNAPSHOT_FILE_PATH}")"
RECOVERY_SNAPSHOT_DIGEST="$(snapshot_digest)"

echo "Case: a fetch from a node out of reach has a status of its own, logs in with no question, and keeps the snapshot"
touch "${SSH_STAND_IN_DIRECTORY_PATH}/out-of-reach"
fetch_snapshot "${ERR_OPENBAO_SNAPSHOT_SOURCE_OUT_OF_REACH}"
expect_output "SSH did not reach root@node.fixture"
expect_output "No route to host"
if [ "$(<"${SSH_STAND_IN_DIRECTORY_PATH}/arguments")" != "-T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 root@node.fixture" ]; then
  fail "the fetch calls ssh with: $(<"${SSH_STAND_IN_DIRECTORY_PATH}/arguments")"
fi
expect_unchanged_snapshot "a fetch from a node out of reach changed the snapshot"
rm "${SSH_STAND_IN_DIRECTORY_PATH}/out-of-reach"

echo "Case: a fetch from a node without a snapshot of the server is refused, whatever other file the node holds, and so are a command of the node that fails, a name with a time that is not one or that is to come, an empty snapshot, and a destination and a directory that a remote shell would read as more"
fetch_snapshot "${ERR_OPENBAO_SNAPSHOT_REFUSED}"
expect_output "No snapshot of the server in ${SERVER_SNAPSHOTS_DIRECTORY_PATH} on root@node.fixture"
# Files that are not the server's, which sort after its names: they stay for
# the cases below, which fetch the snapshots beside them
cp "${FIXTURE_DIRECTORY_PATH}/without-canary.snap" "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/store-latest.snap"
echo "notes" >"${SERVER_SNAPSHOTS_DIRECTORY_PATH}/the-notes-of-the-operator"
fetch_snapshot "${ERR_OPENBAO_SNAPSHOT_REFUSED}"
expect_output "No snapshot of the server in ${SERVER_SNAPSHOTS_DIRECTORY_PATH} on root@node.fixture"
OPENBAO_SNAPSHOTS_DIRECTORY_PATH="${SERVER_SNAPSHOTS_DIRECTORY_PATH}/missing" PATH="${SSH_STAND_IN_DIRECTORY_PATH}:${PATH}" \
  OPENBAO_SNAPSHOTS_SSH_DESTINATION="root@node.fixture" expect_status "${ERR_OPENBAO_SNAPSHOT_REFUSED}" fetch-snapshot </dev/null
expect_output "The command on root@node.fixture failed with status 1:"
expect_output "No such file or directory"
cp "${FIXTURE_DIRECTORY_PATH}/store.snap" "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/store-20261340T000000Z.snap"
fetch_snapshot "${ERR_OPENBAO_SNAPSHOT_REFUSED}"
expect_output "Not a time, in the name of a snapshot of the server: store-20261340T000000Z.snap"
rm "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/store-20261340T000000Z.snap"
: >"${SERVER_SNAPSHOTS_DIRECTORY_PATH}/$(server_snapshot_name 30)"
fetch_snapshot "${ERR_OPENBAO_SNAPSHOT_REFUSED}"
expect_output "The snapshot $(server_snapshot_name 30) of the server is empty."
rm "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/$(server_snapshot_name 30)"
cp "${FIXTURE_DIRECTORY_PATH}/store.snap" "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/$(server_snapshot_name 86400)"
fetch_snapshot "${ERR_OPENBAO_SNAPSHOT_REFUSED}"
expect_output "The newest snapshot of the server, $(server_snapshot_name 86400), is dated after now"
rm "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/$(server_snapshot_name 86400)"
rm "${SSH_STAND_IN_DIRECTORY_PATH}/arguments"
OPENBAO_SNAPSHOTS_DIRECTORY_PATH="/tmp; touch ${TEST_DIRECTORY_PATH}/injected" PATH="${SSH_STAND_IN_DIRECTORY_PATH}:${PATH}" \
  expect_status "${ERR_ARGUMENT_EVAL}" fetch-snapshot </dev/null
OPENBAO_SNAPSHOTS_SSH_DESTINATION="-oProxyCommand=true" PATH="${SSH_STAND_IN_DIRECTORY_PATH}:${PATH}" \
  expect_status "${ERR_ARGUMENT_EVAL}" fetch-snapshot </dev/null
if [ -e "${SSH_STAND_IN_DIRECTORY_PATH}/arguments" ] || [ -e "${TEST_DIRECTORY_PATH}/injected" ]; then
  fail "a fetch called ssh with a destination or a directory that is refused"
fi
expect_unchanged_snapshot "a fetch that was refused changed the snapshot"

echo "Case: a fetch leaves in place a snapshot that is newer than the newest of the server"
cp "${FIXTURE_DIRECTORY_PATH}/without-canary.snap" "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/$(server_snapshot_name -60)"
fetch_snapshot 0
expect_output "is newer than the newest of the server, $(server_snapshot_name -60): it stays in place."
expect_unchanged_snapshot "a fetch replaced a snapshot with an older one"

echo "Case: a fetch refuses the newest snapshot of the server when it lacks the canary, whatever older one holds it"
cp "${FIXTURE_DIRECTORY_PATH}/store.snap" "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/$(server_snapshot_name 60)"
cp "${FIXTURE_DIRECTORY_PATH}/without-canary.snap" "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/$(server_snapshot_name 120 .without-canary)"
fetch_snapshot "${ERR_OPENBAO_SNAPSHOT_REFUSED}"
expect_output "Restoring the snapshot $(server_snapshot_name 120 .without-canary) of the server into a temporary instance."
expect_output "The snapshot does not hold provisioning/canary"
expect_unchanged_snapshot "a fetch replaced a snapshot with one that lacks the canary"

echo "Case: a fetch refuses a snapshot saved under a seal key that the instance does not declare"
rm "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/$(server_snapshot_name 120 .without-canary)"
mv "${OLDER_SEAL_KEY_FILE_PATH}" "${TEST_DIRECTORY_PATH}/seal.key"
openssl rand -out "${OLDER_SEAL_KEY_FILE_PATH}" 32
fetch_snapshot "${ERR_OPENBAO_SNAPSHOT_REFUSED}"
expect_output "The snapshot does not restore into an instance that declares the seal key ${OLDER_SEAL_KEY_IDENTIFIER}:"
mv "${TEST_DIRECTORY_PATH}/seal.key" "${OLDER_SEAL_KEY_FILE_PATH}"
expect_unchanged_snapshot "a fetch replaced a snapshot with one that no declared seal key opens"

echo "Case: a fetch whose instance refuses the operator fails as an instance does, and keeps the snapshot"
touch "${STAND_IN_DIRECTORY_PATH}/refuse-logins"
PATH="${STAND_IN_DIRECTORY_PATH}:${SSH_STAND_IN_DIRECTORY_PATH}:${PATH}" \
  OPENBAO_SNAPSHOTS_SSH_DESTINATION="root@node.fixture" OPENBAO_SNAPSHOTS_DIRECTORY_PATH="${SERVER_SNAPSHOTS_DIRECTORY_PATH}" \
  expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" fetch-snapshot </dev/null
expect_output "The operator's certificate does not log in to the instance"
rm "${STAND_IN_DIRECTORY_PATH}/refuse-logins"
expect_unchanged_snapshot "a fetch whose instance refused the operator changed the snapshot"

echo "Case: a snapshot that passed and cannot take the place of the one of the recovery material fails the fetch, which keeps that one"
mkdir "${SNAPSHOT_FILE_PATH}.new"
fetch_snapshot "${ERR_OPENBAO_SNAPSHOT_REFUSED}"
expect_output "The snapshot $(server_snapshot_name 60) passed, and did not take the place of ${SNAPSHOT_FILE_PATH}."
rmdir "${SNAPSHOT_FILE_PATH}.new"
expect_unchanged_snapshot "a fetch that could not write the snapshot changed the one of the recovery material"

echo "Case: a termination signal during a fetch stops the script, and leaves no server, no scratch directory, and the snapshot as it was"
PATH="${SSH_STAND_IN_DIRECTORY_PATH}:${PATH}" \
  OPENBAO_SNAPSHOTS_SSH_DESTINATION="root@node.fixture" OPENBAO_SNAPSHOTS_DIRECTORY_PATH="${SERVER_SNAPSHOTS_DIRECTORY_PATH}" \
  launch_instance fetch-snapshot
INSTANCE_SERVER_PID=
for _ in {1..120}; do
  INSTANCE_SCRATCH_DIRECTORY_PATH="$(instance_scratch_directory_path)"
  if [ -n "${INSTANCE_SCRATCH_DIRECTORY_PATH}" ] && [ -s "${INSTANCE_SCRATCH_DIRECTORY_PATH}/server.pid" ]; then
    INSTANCE_SERVER_PID="$(<"${INSTANCE_SCRATCH_DIRECTORY_PATH}/server.pid")"
    break
  fi
  if ! kill -0 "${INSTANCE_PID}" 2>/dev/null; then
    break
  fi
  sleep 0.1
done
if [ -z "${INSTANCE_SERVER_PID}" ]; then
  fail "the fetch started no server to stop"
fi
kill -TERM "${INSTANCE_PID}"
# The status of a script that a termination signal ended
expect_instance_exit 143
expect_no_scratch_directory
expect_unchanged_snapshot "a fetch that a signal stopped changed the snapshot"

echo "Case: a fetch replaces the snapshot with the newest of the server once it restores and holds the canary, under the time of its save, and reports the set without a backup as the other modes do"
install --mode 600 "${FIXTURE_DIRECTORY_PATH}/without-canary.snap" "${SNAPSHOT_FILE_PATH}"
touch --date="@${RECOVERY_SNAPSHOT_TIME}" "${SNAPSHOT_FILE_PATH}"
mkdir "${CHECKOUT_PATH}/config/secrets-backup"
echo "first ${TEST_DIRECTORY_PATH}/repository" >"${CHECKOUT_PATH}/config/secrets-backup/destinations"
# A third snapshot, older and listed in whatever place the directory gives it
cp "${FIXTURE_DIRECTORY_PATH}/without-canary.snap" "${SERVER_SNAPSHOTS_DIRECTORY_PATH}/$(server_snapshot_name 30 .without-canary)"
fetch_snapshot 0
expect_output "The snapshot $(server_snapshot_name 60) of the server"
expect_output "restores and holds the canary: it is now ${SNAPSHOT_FILE_PATH}"
expect_output "No record of a verified backup of the current secret files at: first"
if ! cmp --silent "${SNAPSHOT_FILE_PATH}" "${FIXTURE_DIRECTORY_PATH}/store.snap"; then
  fail "a fetch did not replace the snapshot with the newest of the server"
fi
if [ "$(stat --format=%Y "${SNAPSHOT_FILE_PATH}")" != "$((RECOVERY_SNAPSHOT_TIME + 60))" ]; then
  fail "the fetched snapshot does not carry the time of its save"
fi
expect_mode 600 "${SNAPSHOT_FILE_PATH}"

echo "Case: a fetch of the snapshot that the recovery material holds starts no instance, and one that the backup starts leaves the report of the set to it"
SECRETS_BACKUP_IN_PROGRESS="true" fetch_snapshot 0
expect_output "The snapshot of the recovery material is the newest of the server, $(server_snapshot_name 60)"
if grep --fixed-strings "Restoring the snapshot" "${OUTPUT_FILE_PATH}" >/dev/null; then
  fail "a fetch restored a snapshot that the recovery material holds"
fi
if grep --fixed-strings "No record of a verified backup" "${OUTPUT_FILE_PATH}" >/dev/null; then
  fail "a fetch that the backup started reports a set without a backup"
fi
rm "${CHECKOUT_PATH}/config/secrets-backup/destinations"
rmdir "${CHECKOUT_PATH}/config/secrets-backup"
start_instance outage
expect_instance_secret canary fixture
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit 0
expect_no_scratch_directory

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

echo "Case: a first run is refused beside a snapshot, and starts nothing without the operator's yes"
expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" first-run <<<"yes"
expect_output "A snapshot exists: ${SNAPSHOT_FILE_PATH}"
rm "${SNAPSHOT_FILE_PATH}"
expect_status "${ERR_OPENBAO_TEMPORARY_INSTANCE}" first-run </dev/null
expect_output "A first run starts a new store"
expect_output "Not confirmed: the instance was not started."

echo "Case: a first run that stops before the supplied secret is written saves a snapshot, from which a rebuild keeps the generated secrets and names the supplied one"
launch_instance first-run
wait_for_instance_output "Press Enter here once they are written."
STOPPED_RUN_HEX="$(bao_as operator-provisioning "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value shared/hex)"
kill -TERM "${INSTANCE_PID}"
expect_instance_exit 0
expect_output "its snapshot is saved: ${SNAPSHOT_FILE_PATH}"
expect_no_scratch_directory
start_instance rebuild
expect_output "The store lacks these supplied secrets"
expect_output "${SUPPLIED_SECRET_PATH}"
expect_instance_secret canary canary
if [ "$(bao_as operator-provisioning "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value shared/hex)" != "${STOPPED_RUN_HEX}" ]; then
  fail "a rebuild replaced a generated secret of a first run that was stopped"
fi
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit 0
expect_no_scratch_directory
rm "${SNAPSHOT_FILE_PATH}"

echo "Case: a first run creates the canary and the generated secrets, and saves its first snapshot once the supplied secret is written"
launch_instance first-run
wait_for_instance_output "Press Enter here once they are written."
expect_output "Mount lab: created"
expect_output "provisioning/canary does not exist"
expect_output "Secret hosts/alpha/password: created"
expect_output "${SUPPLIED_SECRET_PATH}"
if [ -e "${SNAPSHOT_FILE_PATH}" ]; then
  fail "a first run saved a snapshot before the supplied secret was written"
fi
expect_instance_secret canary canary
FIRST_RUN_HEX="$(bao_as operator-provisioning "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value shared/hex)"
echo >&"${INSTANCE_INPUT_FD}"
wait_for_instance_output "Press Enter here once they are written." 2
if [ -e "${SNAPSHOT_FILE_PATH}" ]; then
  fail "a first run saved a snapshot while the supplied secret was missing"
fi
expect_output "as operator-admin, whose token lasts 15m, its value on the standard input"
expect_output "bao kv put -mount=lab <path> value=-"
bao_as operator-admin "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv put -mount=lab "${SUPPLIED_SECRET_PATH}" value=- <<<"supplied" >/dev/null
echo >&"${INSTANCE_INPUT_FD}"
wait_for_instance_output "Press Enter here to stop it"
expect_output "Every declared secret exists, and a snapshot is saved: ${SNAPSHOT_FILE_PATH}"
expect_mode 600 "${SNAPSHOT_FILE_PATH}"
SNAPSHOT_DIGEST="$(snapshot_digest)"
write_instance_secret written-in-a-first-run
TOKEN_OF_THE_FIRST_RUN="$(BAO_ADDR="${INSTANCE_ADDRESS}" BAO_CACERT="${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" \
  bao login -no-store -token-only -method=cert \
  -client-cert="${OPERATOR_CERTIFICATE_FILE_PATH}" -client-key="${OPERATOR_KEY_FILE_PATH}" name=operator-provisioning)"
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit 0
expect_output "its snapshot is saved: ${SNAPSHOT_FILE_PATH}"
expect_no_scratch_directory
if [ "$(snapshot_digest)" = "${SNAPSHOT_DIGEST}" ]; then
  fail "a first run left its first snapshot as it was"
fi

echo "Case: a rebuild from the snapshot of a first run keeps the secrets and a token issued before the save, and removes the policy and the login that are no longer declared"
write_fixture_declaration "{ }" '[ { path = "shared/added"; kind = "randomBytes"; bytes = 16; encoding = "hex"; } ]'
start_instance rebuild
expect_output "Policy host-alpha: removed"
expect_output "Login host-alpha: removed"
expect_output "Secret shared/added: created"
if grep --fixed-strings "The store lacks these supplied secrets" "${OUTPUT_FILE_PATH}" >/dev/null; then
  fail "a rebuild reports a supplied secret that the store holds"
fi
expect_instance_secret written-in-a-first-run written-in-a-first-run
expect_instance_secret ansible/all/supplied supplied
if [ "$(bao_as operator-provisioning "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value shared/hex)" != "${FIRST_RUN_HEX}" ]; then
  fail "a rebuild replaced a generated secret"
fi
if HOST_ANSWER="$(bao_with host-alpha "${HOST_CERTIFICATE_FILE_PATH}" "${HOST_KEY_FILE_PATH}" "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" token lookup 2>&1)"; then
  fail "a host that is no longer declared logs in: ${HOST_ANSWER}"
fi
if [ "$(BAO_ADDR="${INSTANCE_ADDRESS}" BAO_CACERT="${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" BAO_TOKEN="${TOKEN_OF_THE_FIRST_RUN}" \
  bao kv get -mount=lab -field=value provisioning/canary 2>&1)" != "canary" ]; then
  fail "a token issued before the save is not valid in the store that restored the snapshot"
fi

echo "Case: the program creates a generated secret again once the operator removed it with its versions, removes a password policy that is not declared, and never removes the operator's login, nor the policies of the operator and of the server"
bao_as operator-admin "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv metadata delete -mount=lab shared/hex >/dev/null
# The names that protect a policy protect no password policy
bao_with server-local "${INSTANCE_SCRATCH_DIRECTORY_PATH}/local.pem" "${INSTANCE_SCRATCH_DIRECTORY_PATH}/local-key.pem" "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" \
  write sys/policies/password/default policy='length = 20
rule "charset" { charset = "abcdefghij" }' >/dev/null
jq 'del(.policies["operator-admin"], .logins["operator-admin"], .policies["server-local"], .passwordPolicies["fixture"])' \
  "${INSTANCE_SCRATCH_DIRECTORY_PATH}/declaration.json" >"${TEST_DIRECTORY_PATH}/declaration-without-the-protected.json"
PROGRAM_OUTPUT="$(apply_declaration apply "${TEST_DIRECTORY_PATH}/declaration-without-the-protected.json" "${INSTANCE_SCRATCH_DIRECTORY_PATH}/local-key.pem" "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" 2>&1)" ||
  fail "the program fails on a declaration without the protected names: ${PROGRAM_OUTPUT}"
EXPECTED_PROGRAM_OUTPUT="Password policy default: removed
Password policy fixture: removed
Secret shared/hex: created"
if [ "${PROGRAM_OUTPUT}" != "${EXPECTED_PROGRAM_OUTPUT}" ]; then
  fail "the program reports: ${PROGRAM_OUTPUT}"
fi
SECOND_HEX="$(bao_as operator-provisioning "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value shared/hex)"
if [[ ! ${SECOND_HEX} =~ ^[0-9a-f]{32}$ ]] || [ "${SECOND_HEX}" = "${FIRST_RUN_HEX}" ]; then
  fail "the program did not generate a new value for a secret that was removed"
fi
if [ "$(bao_as operator-admin "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" kv get -mount=lab -field=value provisioning/canary)" != "canary" ]; then
  fail "the operator lost its login or its policy"
fi
PROGRAM_OUTPUT="$(apply_declaration apply "${INSTANCE_SCRATCH_DIRECTORY_PATH}/declaration.json" "${INSTANCE_SCRATCH_DIRECTORY_PATH}/local-key.pem" "${INSTANCE_LISTENER_CERTIFICATE_FILE_PATH}" 2>&1)" ||
  fail "the server lost its login or its policy: ${PROGRAM_OUTPUT}"
if [ -n "${PROGRAM_OUTPUT}" ]; then
  fail "a pass of the program on a store that follows the declaration reports: ${PROGRAM_OUTPUT}"
fi
echo >&"${INSTANCE_INPUT_FD}"
expect_instance_exit 0
expect_no_scratch_directory
write_fixture_declaration "${WITH_THE_HOST}" "[ ]"

echo "Case: a missing mode and an unknown mode are usage errors, and the usage text names the modes"
expect_status "${ERR_ARGUMENT_EVAL}"
expect_status "${ERR_ARGUMENT_EVAL}" unknown-mode
expect_output "Usage: ${SCRIPT_TO_TEST_PATH} <mode>"
expect_status 0 --help
for MODE_NAME in recovery-material first-run rebuild outage fetch-snapshot; do
  expect_output "  ${MODE_NAME}"
done

echo "All the cases passed"
