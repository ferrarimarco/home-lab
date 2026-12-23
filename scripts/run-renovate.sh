#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# shellcheck disable=SC1091,SC1094
. ./scripts/common.sh

# renovate: datasource=docker packageName=renovate/renovate versioning=docker
DEFAULT_RENOVATE_CONTAINER_IMAGE_VERSION="39.31.3"

RENOVATE_CONTAINER_IMAGE="renovate/renovate:${RENOVATE_CONTAINER_IMAGE_VERSION:-${DEFAULT_RENOVATE_CONTAINER_IMAGE_VERSION}}"

usage() {
  cat <<EOF_USAGE
Usage: scripts/run-renovate.sh

Runs Renovate in a container (${RENOVATE_CONTAINER_IMAGE}) as a full dry run:
Renovate logs what it would do to branches and pull requests instead of
doing it. Run it from the root of the checkout. It takes no arguments.

The container gets one file of the checkout, the configuration that names
the platform and the repository: .github/renovate-global-config.js. No
other file of the checkout reaches Renovate, committed or not.

The run prints Renovate's debug log as JSON lines and writes it to
renovate.log.jsonl, a file of the current directory that Git ignores, in
place of the log of the previous run.

Variables:
  RENOVATE_CONTAINER_IMAGE_VERSION
    The tag of the renovate/renovate image, ${DEFAULT_RENOVATE_CONTAINER_IMAGE_VERSION} when unset or empty

Files that Git ignores and a Git worktree lacks:
  .github-personal-access-token
    A GitHub token, which the container gets as RENOVATE_TOKEN

Exit status:
  ${ERR_ARGUMENT_EVAL}: a first argument other than -h or --help
  ${ERR_MISSING_GITHUB_TOKEN_FILE}: .github-personal-access-token is missing or is not a file
  Any other: the exit status of a command that fails before the container
    starts, which ends the run; then that of tee when it fails to write
    the log, and that of docker run otherwise
EOF_USAGE
}

# The arguments are checked before the first Docker command
case "${1:-}" in
-h | --help)
  usage
  exit 0
  ;;
esac

if [[ "$#" -ne 0 ]]; then
  echo "Expected no arguments, got: $*" >&2
  usage >&2
  exit "${ERR_ARGUMENT_EVAL}"
fi

echo "Run renovate"

RENOVATE_COMMAND=(
  docker run
)

if [ -t 0 ]; then
  RENOVATE_COMMAND+=(
    --interactive
    --tty
  )
fi

check_github_token_file

RENOVATE_CONFIG_FILE="$(pwd)/.github/renovate-global-config.js"

RENOVATE_COMMAND+=(
  --env LOG_LEVEL="debug"
  --env LOG_FORMAT="json"
  --env RENOVATE_CONFIG_FILE="${RENOVATE_CONFIG_FILE}"
  --env RENOVATE_TOKEN="$(cat "${GITHUB_TOKEN_PATH}")"
  --rm
  --volume "${RENOVATE_CONFIG_FILE}":"${RENOVATE_CONFIG_FILE}"
  "${RENOVATE_CONTAINER_IMAGE}"
  renovate
  --dry-run="full"
)

"${RENOVATE_COMMAND[@]}" | tee renovate.log.jsonl
