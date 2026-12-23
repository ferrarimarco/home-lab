#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# shellcheck source=/dev/null
. "./scripts/common.sh"

# renovate: datasource=docker packageName=squidfunk/mkdocs-material versioning=docker
MKDOCS_CONTAINER_IMAGE_VERSION="9.6.14"
MKDOCS_CONTAINER_IMAGE="squidfunk/mkdocs-material:${MKDOCS_CONTAINER_IMAGE_VERSION}"

usage() {
  cat <<EOF_USAGE
Usage: scripts/run-mkdocs.sh <subcommand> <site> <source directory>
  <destination directory>

Runs Material for MkDocs in a container (${MKDOCS_CONTAINER_IMAGE}).
Run it from the root of the checkout. Every subcommand takes the four
arguments.

Subcommands:
  build
    Write the site to the destination directory, in strict mode
  serve
    Serve a preview on port 8000 of the machine, in strict mode, until it
    is interrupted

Arguments:
  <site>
    A directory of config/mkdocs, whose mkdocs.yaml is the configuration
  <source directory>
    The pages
  <destination directory>
    The built site. It must lie in a Git repository

When the container exits, whatever its status, sudo gives the files of the
current directory back to the current user, unless that user is root: the
container writes as root.

After a container that succeeds:
  - When every tracked file with changes in the repository of the
    destination is one of the files below, git checkout restores the
    destination, so that the build publishes nothing:
$(printf '      %s\n' "${MKDOCS_IGNORE_IF_ONLY_CHANGED_FILES[@]}")
  - The last 50 commits of that repository print as a graph

Exit status:
  ${ERR_ARGUMENT_EVAL}: not four arguments, an unknown subcommand, or a site without its
    mkdocs.yaml
  ${ERR_CONTAINER_ALREADY_RUNNING}: a build or a preview is in progress in this checkout, or, for serve,
    a container publishes port 8000
  Any other: the exit status of the first command that fails, the
    container included, which ends the run, or 0
EOF_USAGE
}

# The arguments are checked before the first Docker command
case "${1:-}" in
-h | --help)
  usage
  exit 0
  ;;
esac

if [[ "$#" -ne 4 ]]; then
  echo "Expected four arguments (a subcommand, a site, a source directory, and a destination directory), got $#" >&2
  usage >&2
  exit "${ERR_ARGUMENT_EVAL}"
fi

case "${1}" in
build | serve) ;;
*)
  echo "Not a subcommand: ${1}" >&2
  usage >&2
  exit "${ERR_ARGUMENT_EVAL}"
  ;;
esac

SCRIPT_DIRECTORY_PATH=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
echo "Script directory path: ${SCRIPT_DIRECTORY_PATH}"

echo "Running mkdocs: ${MKDOCS_CONTAINER_IMAGE}"

SUBCOMMAND="${1}"
echo "Subcommand: ${SUBCOMMAND}"
shift 1

MKDOCS_CONFIG_FILE_DIRECTORY_NAME="${1}"
echo "Mkdocs config file directory name: ${MKDOCS_CONFIG_FILE_DIRECTORY_NAME}"
shift 1

MKDOCS_SOURCE_DIRECTORY_PATH="${1}"
echo "Mkdocs source directory path: ${MKDOCS_SOURCE_DIRECTORY_PATH}"
shift 1

MKDOCS_DESTINATION_DIRECTORY_PATH="${1}"
echo "Mkdocs destination directory path: ${MKDOCS_DESTINATION_DIRECTORY_PATH}"

RUN_CONTAINER_COMMAND=(
  docker run
  --rm
)

if [ -t 0 ]; then
  RUN_CONTAINER_COMMAND+=(
    --interactive
    --tty
  )
fi

if ! MKDOCS_CONFIG_FILE_PATH="$(readlink -f "${SCRIPT_DIRECTORY_PATH}/..")/config/mkdocs/${MKDOCS_CONFIG_FILE_DIRECTORY_NAME}/mkdocs.yaml"; then
  echo "Error while initializing MKDOCS_CONFIG_FILE_PATH"
fi
echo "Mkdocs config file path: ${MKDOCS_CONFIG_FILE_PATH}"
if [[ ! -f "${MKDOCS_CONFIG_FILE_PATH}" ]]; then
  echo "Mkdocs config file (${MKDOCS_CONFIG_FILE_PATH}) doesn't exist or is not readable"
  exit "${ERR_ARGUMENT_EVAL}"
fi

MKDOCS_CONFIG_FILE_DESTINATION_PATH="/config/mkdocs.yaml"

MKDOCS_CONTAINER_NAME="$(get_checkout_container_name "mkdocs")"
exit_if_container_is_running "${MKDOCS_CONTAINER_NAME}" "documentation build or preview"

# The preview publishes a port, which one container holds on the machine,
# whatever its checkout: Docker's error for a taken port names no run
if [[ "${SUBCOMMAND}" == "serve" ]] && [[ -n "$(docker ps --quiet --filter "publish=8000")" ]]; then
  echo "Another documentation preview is in progress, or another container publishes port 8000. Wait for it to finish, or stop it, and run this script again."
  exit "${ERR_CONTAINER_ALREADY_RUNNING}"
fi

RUN_CONTAINER_COMMAND+=(
  --name "${MKDOCS_CONTAINER_NAME}"
)

# Only the preview serves the site: a build that published the port could not
# run beside the preview or the build of another checkout
if [[ "${SUBCOMMAND}" == "serve" ]]; then
  RUN_CONTAINER_COMMAND+=(
    --publish "8000:8000"
  )
fi

RUN_CONTAINER_COMMAND+=(
  -v "${MKDOCS_CONFIG_FILE_PATH}":"${MKDOCS_CONFIG_FILE_DESTINATION_PATH}"
  -v "${MKDOCS_SOURCE_DIRECTORY_PATH}":/docs
  -v "${MKDOCS_DESTINATION_DIRECTORY_PATH}":/dest
  -v /etc/localtime:/etc/localtime:ro
  "${MKDOCS_CONTAINER_IMAGE}"
)

DEFAULT_MKDOCS_ARGS=(
  --config-file "${MKDOCS_CONFIG_FILE_DESTINATION_PATH}"
)

if [[ "${SUBCOMMAND}" == "serve" ]]; then
  RUN_CONTAINER_COMMAND+=(
    "serve"
    "--dev-addr=0.0.0.0:8000"
    "--strict"
    "${DEFAULT_MKDOCS_ARGS[@]}"
  )
else
  RUN_CONTAINER_COMMAND+=(
    "build"
    "--strict"
    "${DEFAULT_MKDOCS_ARGS[@]}"
  )
fi

# The container writes the site as root. A failed build ends the script, so
# the ownership goes back to the current user on any exit.
restore_ownership() {
  if [[ "$(id -u)" -ne 0 ]]; then
    echo "Changing file ownership back to current user"
    sudo chown -R "$(id -u)":"$(id -g)" .
  fi
}
trap restore_ownership EXIT

echo "Run container command: ${RUN_CONTAINER_COMMAND[*]}"
"${RUN_CONTAINER_COMMAND[@]}"

# Check if changed files only include files that we can ignore, such as
# when only updating the sitemap
declare -i RET_CODE
# Disable errexit because we want to get the return code
set +o errexit
check_if_uncommitted_files_only_include_mkdocs_files_to_ignore "${MKDOCS_DESTINATION_DIRECTORY_PATH}"
RET_CODE=$?
set -o errexit

# The checkout below writes as the current user
restore_ownership
trap - EXIT

if [[ "${RET_CODE}" -eq 1 ]]; then
  echo "Working directory doesn't contain only files to ignore"
elif [[ "${RET_CODE}" -eq 0 ]]; then
  echo "Working directory only contains files to ignore. Checking them out from the Git repository to avoid unnecessary site publishing"
  git -C "${MKDOCS_DESTINATION_DIRECTORY_PATH}" checkout .
else
  echo "Error while checking changed files"
  exit 1
fi

git_log_graph "${MKDOCS_DESTINATION_DIRECTORY_PATH}" "50"
