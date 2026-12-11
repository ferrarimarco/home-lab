#!/usr/bin/env bash
# Stand-in for zfs and zpool on the Molecule instances, which have no ZFS. It
# keeps the datasets as directories and their local properties as files, and
# answers the commands the lab's roles run with what OpenZFS 2.4.4 prints for
# them. Any other command fails, so a role that changes what it runs fails its
# test. Properties are not inherited here.

set -o errexit
set -o nounset
set -o pipefail
shopt -s inherit_errexit

STATE_DIRECTORY_PATH=/var/lib/zfs-stand-in
COMMAND_LINE="$(basename "${0}") ${*}"

unsupported() {
  echo "zfs stand-in: unsupported command: ${COMMAND_LINE}" >&2
  exit 2
}

require_dataset() {
  if [[ ! -d "${STATE_DIRECTORY_PATH}/${1}" ]]; then
    echo "cannot open '${1}': dataset does not exist" >&2
    exit 1
  fi
}

# Print the value of a property of a dataset: the recorded one, or the default
property_value() {
  local dataset="${1}"
  local property="${2}"
  local properties_file_path="${STATE_DIRECTORY_PATH}/${dataset}/.properties"
  local value=""
  if [[ -f "${properties_file_path}" ]]; then
    value="$(sed -n "s/^${property}=//p" "${properties_file_path}")"
  fi
  if [[ -z "${value}" ]]; then
    case "${property}" in
    canmount) value=on ;;
    readonly) value=off ;;
    mountpoint) value="/${dataset}" ;;
    *) unsupported ;;
    esac
  fi
  echo "${value}"
}

case "${COMMAND_LINE}" in
"zpool list -H -o name")
  find "${STATE_DIRECTORY_PATH}" -mindepth 1 -maxdepth 1 -type d -printf '%P\n' | LC_ALL=C sort
  ;;
"zfs list -H -o name -t filesystem")
  find "${STATE_DIRECTORY_PATH}" -mindepth 1 -type d -printf '%P\n' | LC_ALL=C sort
  ;;
"zfs create -p "*)
  shift 2
  properties=""
  while [[ "${1:-}" == "-o" ]]; do
    properties+="${2}"$'\n'
    shift 2
  done
  if [[ "${#}" -ne 1 ]]; then
    unsupported
  fi
  # An existing dataset is left as it is, its properties included
  if [[ ! -d "${STATE_DIRECTORY_PATH}/${1}" ]]; then
    mkdir -p "${STATE_DIRECTORY_PATH}/${1}"
    printf '%s' "${properties}" >"${STATE_DIRECTORY_PATH}/${1}/.properties"
  fi
  ;;
"zfs get -H -o value mountpoint "*)
  if [[ "${#}" -ne 6 ]]; then
    unsupported
  fi
  require_dataset "${6}"
  property_value "${6}" mountpoint
  ;;
"zfs get -H -o property,value "*)
  if [[ "${#}" -ne 6 ]]; then
    unsupported
  fi
  require_dataset "${6}"
  IFS=',' read -r -a properties <<<"${5}"
  for property in "${properties[@]}"; do
    value="$(property_value "${6}" "${property}")"
    printf '%s\t%s\n' "${property}" "${value}"
  done
  ;;
*)
  unsupported
  ;;
esac
