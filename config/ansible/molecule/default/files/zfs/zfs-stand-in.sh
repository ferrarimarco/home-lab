#!/usr/bin/env bash
# Stand-in for zfs and zpool on the Molecule instances, which have no ZFS. It
# keeps the datasets as directories and their local properties as files, and
# answers the commands the lab's roles run with what OpenZFS 2.4.4 prints for
# them. Any other command fails, so a role that changes what it runs fails its
# test. Properties are not inherited here, and the permissions of a dataset
# are printed without those of its parents. The snapshots and the bookmarks of
# a dataset are the lines of two files that a test writes, a name and a GUID
# each, oldest first; a test that lets an account create bookmarks gives it
# the bookmarks file, as a delegation would. An interrupted receive is a file.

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

# Mounting takes root on Linux, whatever is delegated, and discarding a receive
# takes the destroy permission, which the account does not have
require_root() {
  if [[ "$(id -u)" -ne 0 ]]; then
    echo "cannot ${1} '${2}': permission denied" >&2
    exit 1
  fi
}

# Print the snapshots of a dataset, its bookmarks, or both
print_points() {
  local dataset="${1}"
  local point_type
  shift
  require_dataset "${dataset}"
  for point_type in "${@}"; do
    if [[ -f "${STATE_DIRECTORY_PATH}/${dataset}/.${point_type}" ]]; then
      cat "${STATE_DIRECTORY_PATH}/${dataset}/.${point_type}"
    fi
  done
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
    mounted) value=yes ;;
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
"zfs allow -u "*)
  # Adds to what the user has, on the dataset and its descendents
  if [[ "${#}" -ne 5 ]]; then
    unsupported
  fi
  require_dataset "${5}"
  permissions_file_path="${STATE_DIRECTORY_PATH}/${5}/.permissions-${3}"
  touch "${permissions_file_path}"
  permissions="$(tr ',' '\n' <<<"${4}" | LC_ALL=C sort --unique - "${permissions_file_path}")"
  echo "${permissions}" >"${permissions_file_path}"
  ;;
"zfs unallow -u "*)
  if [[ "${#}" -ne 4 ]]; then
    unsupported
  fi
  require_dataset "${4}"
  # An empty file is a user without permissions
  : >"${STATE_DIRECTORY_PATH}/${4}/.permissions-${3}"
  ;;
"zfs allow "*)
  if [[ "${#}" -ne 2 ]]; then
    unsupported
  fi
  require_dataset "${2}"
  header=""
  for permissions_file_path in "${STATE_DIRECTORY_PATH}/${2}/.permissions-"*; do
    if [[ ! -s "${permissions_file_path}" ]]; then
      continue
    fi
    if [[ -z "${header}" ]]; then
      # Dashes fill the header up to 70 columns
      header="---- Permissions on ${2} "
      while [[ "${#header}" -lt 70 ]]; do
        header+="-"
      done
      printf '%s\nLocal+Descendent permissions:\n' "${header}"
    fi
    permissions="$(paste --serial --delimiters=, "${permissions_file_path}")"
    printf '\tuser %s %s\n' "${permissions_file_path##*/.permissions-}" "${permissions}"
  done
  ;;
"zfs get -H -o value mountpoint "* | "zfs get -H -o value mounted "*)
  if [[ "${#}" -ne 6 ]]; then
    unsupported
  fi
  require_dataset "${6}"
  property_value "${6}" "${5}"
  ;;
"zfs list -H -o name,guid -t snapshot -s creation -d 1 "*)
  if [[ "${#}" -ne 11 ]]; then
    unsupported
  fi
  print_points "${11}" snapshots
  ;;
"zfs list -H -o name,guid -t snapshot,bookmark -d 1 "*)
  if [[ "${#}" -ne 9 ]]; then
    unsupported
  fi
  print_points "${9}" snapshots bookmarks
  ;;
"zfs bookmark "*)
  if [[ "${#}" -ne 3 || "${3}" != "${2/@/#}" ]]; then
    unsupported
  fi
  dataset="${2%%@*}"
  require_dataset "${dataset}"
  guid="$(awk -F '\t' -v name="${2}" '$1 == name { print $2 }' "${STATE_DIRECTORY_PATH}/${dataset}/.snapshots")"
  if [[ -z "${guid}" ]]; then
    echo "cannot create bookmark '${3}': snapshot does not exist" >&2
    exit 1
  fi
  printf '%s\t%s\n' "${3}" "${guid}" >>"${STATE_DIRECTORY_PATH}/${dataset}/.bookmarks"
  ;;
"zfs mount "*)
  if [[ "${#}" -ne 2 ]]; then
    unsupported
  fi
  require_dataset "${2}"
  require_root mount "${2}"
  properties_file_path="${STATE_DIRECTORY_PATH}/${2}/.properties"
  touch "${properties_file_path}"
  sed -i '/^mounted=/d' "${properties_file_path}"
  echo "mounted=yes" >>"${properties_file_path}"
  ;;
"zfs receive -A "*)
  if [[ "${#}" -ne 3 ]]; then
    unsupported
  fi
  require_dataset "${3}"
  require_root receive "${3}"
  if [[ ! -e "${STATE_DIRECTORY_PATH}/${3}/.interrupted-receive" ]]; then
    echo "'${3}' does not have any resumable receive state to abort" >&2
    exit 1
  fi
  rm "${STATE_DIRECTORY_PATH}/${3}/.interrupted-receive"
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
