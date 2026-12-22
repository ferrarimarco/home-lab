#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail
shopt -s inherit_errexit

# Applies the declaration of the secrets store (declaration.nix, as JSON) as the
# login server-local. The unit of the server runs it, and scripts/run-openbao.sh
# does for the temporary instance. BAO_ADDR and BAO_CACERT name the store.
#
# apply-declaration.sh apply <declaration file> <key file of server-local>
#   writes the mount, the policies, the password policies, and the logins, and
#   removes those that are not declared. Once provisioning/canary exists, it
#   registers the host logins and creates the generated secrets that are
#   missing.
# apply-declaration.sh missing-supplied <declaration file> <key file>
#   prints the paths of the supplied secrets that are missing, and exits with
#   status 3 when there is one.

ERR_USAGE=2
ERR_MISSING_SUPPLIED_SECRETS=3
ERR_DECLARATION=4

# The policies and the logins that are never removed, whatever the declaration
# says: without them nothing logs in
PROTECTED_NAMES=("operator-admin" "server-local")
# The policies that OpenBao defines
BUILT_IN_POLICY_NAMES=("default" "root")

MODE="${1:-}"
DECLARATION_FILE_PATH="${2:-}"
LOCAL_KEY_FILE_PATH="${3:-}"

if [ "${#}" -ne 3 ] || { [ "${MODE}" != "apply" ] && [ "${MODE}" != "missing-supplied" ]; }; then
  echo "Usage: ${0} <apply|missing-supplied> <declaration file> <key file of server-local>" >&2
  exit "${ERR_USAGE}"
fi

# declared <jq argument>...: reads the declaration
declared() {
  jq --raw-output "$@" "${DECLARATION_FILE_PATH}"
}

# is_among <name> <name>...: whether the first name is one of the others
is_among() {
  local name="${1}"
  shift
  local other_name
  for other_name in "$@"; do
    if [ "${name}" = "${other_name}" ]; then
      return 0
    fi
  done
  return 1
}

# list_names <API path>: one name per line. OpenBao answers a listing that
# holds nothing with status 2 and an empty object.
list_names() {
  local listing
  local list_status=0
  listing="$(bao list -format=json "${1}")" || list_status="${?}"
  if [ "${list_status}" -eq 0 ]; then
    jq --raw-output '.[]' <<<"${listing}"
  elif [ "${list_status}" -ne 2 ] || [ "$(jq --compact-output '.' <<<"${listing}")" != "{}" ]; then
    echo "Cannot list ${1}" >&2
    return 1
  fi
}

# secret_exists <path under the mount>: a secret whose versions are deleted
# still exists, and only its removal with its versions frees the path
secret_exists() {
  local names
  names="$(list_names "${MOUNT}/metadata/$(dirname "${1}")")" || exit
  grep --line-regexp --fixed-strings -- "$(basename "${1}")" <<<"${names}" >/dev/null
}

ensure_mount() {
  local mount_answer
  if mount_answer="$(bao read -format=json "sys/mounts/${MOUNT}" 2>/dev/null)"; then
    if [ "$(jq --raw-output '.data | "\(.type) \(.options.version)"' <<<"${mount_answer}")" != "kv 2" ]; then
      echo "The mount ${MOUNT} is not a versioned key-value mount." >&2
      exit 1
    fi
    return 0
  fi
  mount_answer="$(bao read -format=json "sys/mounts/${MOUNT}" 2>&1 >/dev/null)" || true
  if [[ ${mount_answer} != *"No secret engine mount at ${MOUNT}/"* ]]; then
    echo "Cannot read the mount ${MOUNT}: ${mount_answer}" >&2
    exit 1
  fi

  bao write "sys/mounts/${MOUNT}" type=kv options=version=2 >/dev/null
  # A new versioned mount refuses requests while it prepares its storage
  for _ in {1..40}; do
    if list_names "${MOUNT}/metadata" >/dev/null 2>&1; then
      echo "Mount ${MOUNT}: created"
      return 0
    fi
    sleep 0.5
  done
  echo "The new mount ${MOUNT} does not answer." >&2
  exit 1
}

# apply_policies <key of the declaration> <API path>: writes the policies of
# one kind
apply_policies() {
  local policy_names
  # shellcheck disable=SC2016 # The jq program is not a shell expansion
  policy_names="$(declared --arg kind "${1}" '.[$kind] | keys[]')"
  local policy_name
  while IFS= read -r policy_name; do
    if [ -n "${policy_name}" ]; then
      # shellcheck disable=SC2016 # The jq program is not a shell expansion
      declared --arg kind "${1}" --arg name "${policy_name}" '.[$kind][$name]' |
        bao write "${2}/${policy_name}" policy=- >/dev/null
    fi
  done <<<"${policy_names}"
}

# remove_undeclared <what> <API path> <jq filter of the declared names>:
# removes what the store holds beyond the declaration
remove_undeclared() {
  local registered_names
  registered_names="$(list_names "${2}")"
  local declared_names
  declared_names="$(declared "${3}")"
  local -a declared_name_list
  readarray -t declared_name_list <<<"${declared_names}"

  local what="${1}"
  local api_path="${2}"
  shift 3

  local registered_name
  while IFS= read -r registered_name; do
    if [ -n "${registered_name}" ] &&
      ! is_among "${registered_name}" "${declared_name_list[@]}" "$@"; then
      bao delete "${api_path}/${registered_name}" >/dev/null
      echo "${what} ${registered_name}: removed"
    fi
  done <<<"${registered_names}"
}

# apply_logins <key of the declaration>: registers the logins of one group,
# each with the policy of its name
apply_logins() {
  local logins
  # shellcheck disable=SC2016 # The jq program is not a shell expansion
  logins="$(declared --arg group "${1}" '.[$group] | to_entries[] | [.key, .value.certificateFile, .value.tokenLifetime] | @tsv')"
  local login_name
  local certificate_file_path
  local token_lifetime
  while IFS=$'\t' read -r login_name certificate_file_path token_lifetime; do
    if [ -n "${login_name}" ]; then
      bao write "auth/cert/certs/${login_name}" \
        "certificate=@${certificate_file_path}" \
        "token_policies=${login_name}" \
        "token_ttl=${token_lifetime}" \
        "token_max_ttl=${token_lifetime}" >/dev/null
    fi
  done <<<"${logins}"
}

# The value goes from OpenBao to OpenBao through pipes, and the check-and-set
# of 0 refuses a path that another writer took in between
create_generated_secrets() {
  # read joins the tabs around an empty field, so an absent one is a dash
  local generated_secrets
  generated_secrets="$(declared '.secrets[] | select(.kind != "supplied") | [.path, .kind, (.passwordPolicy // "-"), (.bytes // "-" | tostring), (.encoding // "-")] | @tsv')"
  local secret_path
  local kind
  local password_policy
  local bytes
  local encoding
  local value
  while IFS=$'\t' read -r secret_path kind password_policy bytes encoding; do
    if [ -z "${secret_path}" ] || secret_exists "${secret_path}"; then
      continue
    fi
    case "${kind}" in
    "password")
      value="$(bao read -format=json "sys/policies/password/${password_policy}/generate" |
        jq --exit-status --compact-output '{value: .data.password} | select(.value | type == "string" and length > 0)')"
      ;;
    "randomBytes")
      value="$(bao write -format=json "sys/tools/random/${bytes}" "format=${encoding}" |
        jq --exit-status --compact-output '{value: .data.random_bytes} | select(.value | type == "string" and length > 0)')"
      ;;
    *)
      echo "Not a kind of secret: ${kind}, of ${secret_path}" >&2
      exit 1
      ;;
    esac
    printf '%s' "${value}" | bao kv put -mount="${MOUNT}" -cas=0 "${secret_path}" - >/dev/null
    echo "Secret ${secret_path}: created"
  done <<<"${generated_secrets}"
}

apply_declaration() {
  ensure_mount
  apply_policies "policies" "sys/policies/acl"
  remove_undeclared "Policy" "sys/policies/acl" '.policies | keys[]' "${PROTECTED_NAMES[@]}" "${BUILT_IN_POLICY_NAMES[@]}"
  apply_policies "passwordPolicies" "sys/policies/password"
  remove_undeclared "Password policy" "sys/policies/password" '.passwordPolicies | keys[]'
  apply_logins "logins"
  remove_undeclared "Login" "auth/cert/certs" '.logins + .hostLogins | keys[]' "${PROTECTED_NAMES[@]}"

  # A storage is new only when the operator says so
  if ! secret_exists "provisioning/canary"; then
    echo "provisioning/canary does not exist: no host login is registered, and no secret is created."
    return 0
  fi
  apply_logins "hostLogins"
  create_generated_secrets
}

report_missing_supplied_secrets() {
  local supplied_secret_paths
  supplied_secret_paths="$(declared '.secrets[] | select(.kind == "supplied") | .path')"
  local is_one_missing="false"
  local secret_path
  while IFS= read -r secret_path; do
    if [ -n "${secret_path}" ] && ! secret_exists "${secret_path}"; then
      echo "${secret_path}"
      is_one_missing="true"
    fi
  done <<<"${supplied_secret_paths}"
  if [ "${is_one_missing}" = "true" ]; then
    exit "${ERR_MISSING_SUPPLIED_SECRETS}"
  fi
}

# OpenBao gives a login without a lifetime tokens of its default one
if ! declared --exit-status '[.logins[], .hostLogins[]] | all((.certificateFile | type == "string" and length > 0) and (.tokenLifetime | type == "string" and length > 0))' >/dev/null; then
  echo "A login of the declaration lacks its certificateFile or its tokenLifetime." >&2
  exit "${ERR_DECLARATION}"
fi

# Every path of the layout has a directory, which the listing of a secret's
# name reads
if ! declared --exit-status '[.secrets[].path] | all(test("^[^/]+/.+"))' >/dev/null; then
  echo "A secret of the declaration has a path without a directory." >&2
  exit "${ERR_DECLARATION}"
fi

MOUNT="$(declared '.mount')"

unset BAO_TOKEN VAULT_TOKEN
BAO_TOKEN="$(bao login -no-store -token-only -method=cert \
  -client-cert="$(declared '.logins["server-local"].certificateFile')" \
  -client-key="${LOCAL_KEY_FILE_PATH}" \
  name=server-local)"
export BAO_TOKEN

if [ "${MODE}" = "apply" ]; then
  apply_declaration
else
  report_missing_supplied_secrets
fi
