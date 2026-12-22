#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# Generates the key pairs of the secrets store that are missing: the listener's,
# and the one of the login server-local. Each certificate is self-signed and not
# an authority, with a P-256 key, valid ten years. The unit of the server runs
# it before the server starts.
#
# generate-key-pairs.sh <keys directory> <name of the server>

ERR_USAGE=2
ERR_HALF_A_KEY_PAIR=3

if [ "${#}" -ne 2 ]; then
  echo "Usage: ${0} <keys directory> <name of the server>" >&2
  exit "${ERR_USAGE}"
fi

KEYS_DIRECTORY_PATH="${1}"
SERVER_NAME="${2}"

umask 077

# generate_key_pair <file name> <subject> <usage> [<subject alternative
# names>]: a certificate is registered or committed, so a new half would not
# match the one that exists
generate_key_pair() {
  local key_file_path="${KEYS_DIRECTORY_PATH}/${1}-key.pem"
  local certificate_file_path="${KEYS_DIRECTORY_PATH}/${1}.pem"

  if [ -s "${key_file_path}" ] && [ -s "${certificate_file_path}" ]; then
    echo "Key pair ${1}: in place"
    return 0
  fi
  if [ -s "${key_file_path}" ] || [ -s "${certificate_file_path}" ]; then
    echo "Half of the key pair ${1} is missing in ${KEYS_DIRECTORY_PATH}. Restore it, or remove the other half: the pair is then generated again, and its certificate takes the place of the old one where that one is registered or committed." >&2
    exit "${ERR_HALF_A_KEY_PAIR}"
  fi

  local -a names_option=()
  if [ -n "${4:-}" ]; then
    names_option=(-addext "subjectAltName=${4}")
  fi
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc \
    -days 3650 \
    -subj "/CN=${2}" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=${3}" \
    "${names_option[@]}" \
    -keyout "${key_file_path}" \
    -out "${certificate_file_path}"
  echo "Key pair ${1}: generated"
}

generate_key_pair "listener" "${SERVER_NAME}" "serverAuth" "DNS:${SERVER_NAME},DNS:localhost"
generate_key_pair "local" "${SERVER_NAME}-local" "clientAuth"
