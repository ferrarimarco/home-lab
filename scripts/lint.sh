#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# shellcheck disable=SC1091,SC1094
. ./scripts/common.sh

usage() {
  cat <<EOF_USAGE
Usage: scripts/lint.sh [<argument>...]

Runs super-linter in a container, with the image version and the configuration
of the Lint CI workflow, after the checks that no linter in the container
makes. Run it from the root of the checkout, which may be a Git worktree. The
arguments go to the command of the container, which reads the Git metadata of
the checkout and cannot write it.

The linters read the files of the last commit: a changed file as it stands in
the working tree, and never a new one. The run names the new files before and
after the linters. Commit them, lint, and amend.

Modes, without which the linters only report:
  LINTER_CONTAINER_FIX_MODE=true
    Let the fixers of config/lint/super-linter-fix-mode.env change the files
  LINTER_CONTAINER_OPEN_SHELL=true
    Open a shell in the linter container, which runs no linter and holds the
    checkout until it is closed
  LINTER_CONTAINER_LINT_COMMIT_MESSAGE=true
    Check a commit message from the standard input and nothing else, also
    while a lint run is in progress

Container image and log:
  LINTER_CONTAINER_IMAGE_VERSION
    Version of the image (default: the one that the Lint workflow pins)
  LOG_LEVEL
    Log level of super-linter (default: INFO)

Results, which the next run in the checkout replaces:
  super-linter-output/super-linter-summary.md
    A row for each linter, with its verdict
  super-linter-output/super-linter/
    What each linter wrote, in super-linter-parallel-stdout-<LINTER> and
    super-linter-parallel-stderr-<LINTER>

Exit status, in the order of the checks, the first failure ending the run:
  ${ERR_CONTAINER_ALREADY_RUNNING}: another lint run or linter shell is in progress in this checkout
  ${ERR_FORMAT_SCRIPT_FIXER_COVERAGE}: the fix mode enables a fixer that scripts/format.sh neither covers nor
    delegates
  ${ERR_LINT_IGNORE_FILE_ENTRY}: config/lint/.trivyignore.yaml or config/lint/.checkov.baseline names a
    file that does not exist, that Git does not ignore, and that is no
    pattern
  ${ERR_NIX_TEST_PIPE_CONSUMER}: a command of a NixOS test pipes into a grep that exits at the first
    match (-q, --quiet, --silent), or a test file cannot be read
  ${ERR_WORKFLOW_TRIGGERS}: a workflow starts on pushes to another branch than the default one,
    filters other paths on pushes than on pull requests, or writes its
    triggers in a style that the check does not read, or a workflow cannot
    be read
  1: test/scripts/docs-shape-test.sh fails
  ${ERR_ANSIBLE_LINT_OUTPUT}: the linters pass, and ansible-lint took another directory as the
    project or did not load a playbook
  Any other: the exit status of super-linter, or of commitlint for a commit
    message
EOF_USAGE
}

case "${1:-}" in
-h | --help)
  usage
  exit 0
  ;;
esac

echo "Running lint checks"

LINTER_CONTAINER_IMAGE="$(get_super_linter_container_image)"

echo "Running linter container image: ${LINTER_CONTAINER_IMAGE}"

# A Git worktree holds only the working files: the repository metadata lives in
# the main repository, and the container needs it at the same absolute path.
# Ref: https://github.com/super-linter/super-linter/blob/main/docs/run-linter-locally.md
# The container reads the metadata and cannot write it, in a worktree and in
# the main checkout alike: a pre-commit hook runs git status, which otherwise
# writes the index back as the root user of the container.
GIT_COMMON_DIR="$(git rev-parse --path-format=absolute --git-common-dir)"
GIT_METADATA_VOLUMES=()
if [ -d .git ]; then
  GIT_METADATA_VOLUMES+=(--volume "$(pwd)/.git:/tmp/lint/.git:ro")
fi
if [ "${GIT_COMMON_DIR}" != "$(pwd)/.git" ]; then
  echo "Running from a Git worktree. Mounting the main repository metadata: ${GIT_COMMON_DIR}"
  GIT_METADATA_VOLUMES+=(--volume "${GIT_COMMON_DIR}:${GIT_COMMON_DIR}:ro")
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
    ${GIT_METADATA_VOLUMES[@]+"${GIT_METADATA_VOLUMES[@]}"}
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

# Super-linter lists the files of the last commit (VALIDATE_ALL_CODEBASE with
# the default file listing, in config/lint/super-linter.env), so it reads a
# changed file as it stands and never a new one: a passing run says nothing
# about the files named here.
report_files_the_linters_do_not_read() {
  local COMMITTED_FILES=""
  local NEW_FILES

  # A checkout without a commit has no file that the linters read
  if git rev-parse --verify --quiet HEAD >/dev/null; then
    COMMITTED_FILES="$(git ls-tree -r --name-only HEAD)" || return
  fi

  # The untracked files and the files of the index, less the committed ones: a
  # comparison of the index with the last commit would report a renamed file
  # as a rename, and leave out a file that was added with its content unstaged
  NEW_FILES="$(
    {
      git ls-files --others --exclude-standard
      git ls-files
    } | LC_ALL=C sort --unique | LC_ALL=C comm -23 - <(LC_ALL=C sort <<<"${COMMITTED_FILES}")
  )" || return
  if [ -n "${NEW_FILES}" ]; then
    echo "The linters read the files of the last commit, so they do not read these new files. Commit them, run the lint again, and amend:"
    # shellcheck disable=SC2001 # The indentation applies to every line
    echo "${NEW_FILES}" | sed 's/^/  /'
  fi
}
report_files_the_linters_do_not_read

check_format_script_fixer_coverage || exit "${ERR_FORMAT_SCRIPT_FIXER_COVERAGE}"

check_lint_ignore_file_entries "$(pwd)" || exit "${ERR_LINT_IGNORE_FILE_ENTRY}"

check_nix_test_pipe_consumers "$(pwd)" || exit "${ERR_NIX_TEST_PIPE_CONSUMER}"

check_workflow_triggers "$(pwd)" || exit "${ERR_WORKFLOW_TRIGGERS}"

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
  ${GIT_METADATA_VOLUMES[@]+"${GIT_METADATA_VOLUMES[@]}"}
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

# Again, where the verdict is read
report_files_the_linters_do_not_read

LINT_RUN_EXIT_STATUS=0
get_lint_run_exit_status "${SUPER_LINTER_EXIT_CODE}" "${LINTER_CONTAINER_OPEN_SHELL:-}" "${ANSIBLE_LINT_OUTPUT_FILE_PATH}" || LINT_RUN_EXIT_STATUS="${?}"
exit "${LINT_RUN_EXIT_STATUS}"
