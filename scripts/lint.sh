#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# shellcheck disable=SC1091,SC1094
. ./scripts/common.sh

echo "Running lint checks"

LINTER_CONTAINER_IMAGE="$(get_super_linter_container_image)"

echo "Running linter container image: ${LINTER_CONTAINER_IMAGE}"

# A Git worktree holds only the working files: the repository metadata lives in
# the main repository, and the container needs it at the same absolute path.
# Ref: https://github.com/super-linter/super-linter/blob/main/docs/run-linter-locally.md
GIT_COMMON_DIR="$(git rev-parse --path-format=absolute --git-common-dir)"
GIT_WORKTREE_VOLUMES=()
if [ "${GIT_COMMON_DIR}" != "$(pwd)/.git" ]; then
  echo "Running from a Git worktree. Mounting the main repository metadata: ${GIT_COMMON_DIR}"
  GIT_WORKTREE_VOLUMES+=(--volume "${GIT_COMMON_DIR}:${GIT_COMMON_DIR}:ro")
fi

if [ "${LINTER_CONTAINER_LINT_COMMIT_MESSAGE:-}" == "true" ]; then
  echo "Validating the commit message from the standard input"

  # - Attach the standard input without a terminal to read the commit message.
  # - Mount the repository as read-only because the check only needs the
  #   commitlint configuration file.
  # - Don't set the container name to run this check while a lint run is in
  #   progress.
  COMMITLINT_COMMAND=(
    docker run
    --entrypoint commitlint
    --interactive
    --rm
    --volume "$(pwd)":/tmp/lint:ro
    ${GIT_WORKTREE_VOLUMES[@]+"${GIT_WORKTREE_VOLUMES[@]}"}
    --workdir /tmp/lint
    "${LINTER_CONTAINER_IMAGE}"
  )

  # Fail on warnings if the lint run does, to match its verdict
  if grep --quiet --line-regexp "ENABLE_COMMITLINT_STRICT_MODE=true" "config/lint/super-linter.env"; then
    COMMITLINT_COMMAND+=(--strict)
  fi

  echo "Commitlint command: ${COMMITLINT_COMMAND[*]}"
  "${COMMITLINT_COMMAND[@]}"
  exit 0
fi

LINTER_CONTAINER_NAME="$(get_checkout_container_name "super-linter")"
exit_if_container_is_running "${LINTER_CONTAINER_NAME}" "lint run or linter shell"

# The results of an earlier run would read as this run's verdict when this run
# stops before the linter writes its own. A run in progress owns the files, so
# they go only once no other run holds the container. An interrupted run
# leaves them owned by root, as the linter container wrote them, so the
# container removes what this user cannot. A linter shell writes no results and
# leaves the earlier ones to read.
if [ "${LINTER_CONTAINER_OPEN_SHELL:-}" != "true" ] && ! rm -fr -- super-linter.log super-linter-output; then
  echo "Removing the results of the earlier run through the linter container"
  docker run \
    --entrypoint rm \
    --rm \
    --volume "$(pwd)":/tmp/lint \
    "${LINTER_CONTAINER_IMAGE}" \
    -fr -- /tmp/lint/super-linter.log /tmp/lint/super-linter-output
fi

check_format_script_fixer_coverage || exit "${ERR_FORMAT_SCRIPT_FIXER_COVERAGE}"

# The shape of the documentation sources is this repository's own rule, which
# no linter in the container knows
test/scripts/docs-shape-test.sh

SUPER_LINTER_COMMAND=(
  docker run
)

if [ -t 0 ]; then
  SUPER_LINTER_COMMAND+=(
    --interactive
    --tty
  )
fi

if [ "${LINTER_CONTAINER_OPEN_SHELL:-}" == "true" ]; then
  SUPER_LINTER_COMMAND+=(
    --entrypoint "/bin/bash"
  )
fi

if [ "${LINTER_CONTAINER_FIX_MODE:-}" == "true" ]; then
  SUPER_LINTER_COMMAND+=(
    --env-file "config/lint/super-linter-fix-mode.env"
  )
fi

SUPER_LINTER_COMMAND+=(
  --env LOG_LEVEL="${LOG_LEVEL:-"INFO"}"
  --env MULTI_STATUS="false"
  --env RUN_LOCAL="true"
  --env-file "config/lint/super-linter.env"
  --name "${LINTER_CONTAINER_NAME}"
  --rm
  --volume "$(pwd)":/tmp/lint
  ${GIT_WORKTREE_VOLUMES[@]+"${GIT_WORKTREE_VOLUMES[@]}"}
  --volume /etc/localtime:/etc/localtime:ro
  --workdir /tmp/lint
  "${LINTER_CONTAINER_IMAGE}"
  "$@"
)

echo "Super-linter command: ${SUPER_LINTER_COMMAND[*]}"
SUPER_LINTER_EXIT_CODE=0
"${SUPER_LINTER_COMMAND[@]}" || SUPER_LINTER_EXIT_CODE="${?}"

# The linter container runs as root, and super-linter doesn't support running
# as another user, so the files it writes into the checkout are root-owned and
# a disposable checkout (a Git worktree) can't be removed by the host user.
# Reset their ownership through a second container run, whatever the lint
# verdict was.
LINTER_OUTPUT_PATHS=()
for LINTER_OUTPUT_PATH in super-linter.log super-linter-output; do
  if [ -e "${LINTER_OUTPUT_PATH}" ]; then
    LINTER_OUTPUT_PATHS+=("/tmp/lint/${LINTER_OUTPUT_PATH}")
  fi
done

if [ "${#LINTER_OUTPUT_PATHS[@]}" -gt 0 ]; then
  echo "Resetting the ownership of the linter output to $(id -u):$(id -g): ${LINTER_OUTPUT_PATHS[*]}"
  docker run \
    --entrypoint chown \
    --rm \
    --volume "$(pwd)":/tmp/lint \
    "${LINTER_CONTAINER_IMAGE}" \
    --recursive "$(id -u):$(id -g)" "${LINTER_OUTPUT_PATHS[@]}"
fi

exit "${SUPER_LINTER_EXIT_CODE}"
