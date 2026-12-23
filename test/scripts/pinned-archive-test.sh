#!/usr/bin/env sh

# Check a downloaded archive against the hash that pins it. A bot bumps the
# version of such an archive and leaves the hash behind, so the failure states
# the hash of the archive and the variable that holds the pin.

set -o errexit
set -o nounset

SCRIPT_BASENAME="$(basename "${0}")"

usage() {
  echo "Usage: ${SCRIPT_BASENAME} <archive> <pinned sha256> <variable> <variable file> <release notes URL>"
  echo "Compares the sha256 of a downloaded archive with the one that pins it, and on a"
  echo "difference prints the hash of the archive and the variable to set, as an error"
  echo "annotation of GitHub Actions on the file that holds the variable."
  echo "A CI job runs it after downloading an archive pinned by hash."
  echo "  <archive>            path of the downloaded archive"
  echo "  <pinned sha256>      the hash that the variable holds"
  echo "  <variable>           name of the variable that pins the hash"
  echo "  <variable file>      path of the file that sets the variable, from the root of the repository"
  echo "  <release notes URL>  what to read before accepting a new hash"
}

case "${1:-}" in
-h | --help)
  usage
  exit 0
  ;;
esac

if [ "$#" -ne 5 ]; then
  usage >&2
  exit 2
fi

ARCHIVE_PATH="${1}"
PINNED_SHA256="${2}"
VARIABLE_NAME="${3}"
VARIABLE_FILE_PATH="${4}"
RELEASE_NOTES_URL="${5}"

# A value that the job could not read from the file (a quoted or renamed
# variable) is no pin: comparing it would advise setting the variable again
if ! printf '%s\n' "${PINNED_SHA256}" | grep -E '^[0-9a-f]{64}$' >/dev/null; then
  echo "::error file=${VARIABLE_FILE_PATH}::The value read for ${VARIABLE_NAME} is not a sha256 of 64 hexadecimal characters: \"${PINNED_SHA256}\". Check how the job reads the variable from the file."
  exit 1
fi

# Captured on its own, so that a missing archive ends the script with the
# message of sha256sum
ARCHIVE_SHA256="$(sha256sum -- "${ARCHIVE_PATH}")"
ARCHIVE_SHA256="${ARCHIVE_SHA256%% *}"

if [ "${ARCHIVE_SHA256}" != "${PINNED_SHA256}" ]; then
  echo "::error file=${VARIABLE_FILE_PATH}::${VARIABLE_NAME} pins the sha256 \"${PINNED_SHA256}\", and the downloaded archive has \"${ARCHIVE_SHA256}\". After a bump of the version, read the release notes (${RELEASE_NOTES_URL}), then set the variable to the hash of the archive. Without a bump, the published archive changed: find out why before changing the pin."
  exit 1
fi

echo "The archive has the sha256 that ${VARIABLE_NAME} pins: ${ARCHIVE_SHA256}"
