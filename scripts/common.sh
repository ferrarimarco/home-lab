#!/usr/bin/env bash

set -o nounset
set -o pipefail

# shellcheck disable=SC2034
ERR_ARGUMENT_EVAL=2
# shellcheck disable=SC2034
ERR_ANSIBLE_MISSING_PASSWORD_FILE=3
# shellcheck disable=SC2034
ERR_ANSIBLE_TEST_MISSING_PLAYBOOK=4
ERR_MISSING_GITHUB_TOKEN_FILE=5
# shellcheck disable=SC2034
ERR_MISSING_RUNTIME_DEPENDENCY=6
# shellcheck disable=SC2034
ERR_FORMAT_SCRIPT_FIXER_COVERAGE=7
ERR_CONTAINER_ALREADY_RUNNING=8
# shellcheck disable=SC2034
ERR_ANSIBLE_TEST_INSTANCES_OF_ANOTHER_CHECKOUT=9
# shellcheck disable=SC2034
ERR_SECRETS_BACKUP_FAILED=10
# shellcheck disable=SC2034
ERR_OPENBAO_RECOVERY_MATERIAL=11
# shellcheck disable=SC2034
ERR_OPENBAO_TEMPORARY_INSTANCE=12
# shellcheck disable=SC2034
ERR_GIT_WORKTREE=13
# shellcheck disable=SC2034
ERR_LINT_IGNORE_FILE_ENTRY=14
# shellcheck disable=SC2034
ERR_ANSIBLE_LINT_OUTPUT=15
# shellcheck disable=SC2034
ERR_NIX_TEST_PIPE_CONSUMER=16
# shellcheck disable=SC2034
ERR_WORKFLOW_TRIGGERS=17
# shellcheck disable=SC2034
ERR_OPENBAO_SNAPSHOT_SOURCE_OUT_OF_REACH=18
# shellcheck disable=SC2034
ERR_OPENBAO_SNAPSHOT_REFUSED=19
# shellcheck disable=SC2034
ERR_SECRETS_BACKUP_SNAPSHOT_NOT_FRESH=20

COMMON_FILE_PATH="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
REPOSITORY_ROOT_PATH="$(dirname "$(readlink -f "${COMMON_FILE_PATH}")")"
TERRAFORM_DIR_PATH="${REPOSITORY_ROOT_PATH}/config/terraform"
TERRAFORM_ENVIRONMENTS_DIR_PATH="${TERRAFORM_DIR_PATH}/environments"
# shellcheck disable=SC2034
TERRAFORM_LOCAL_BACKEND_DIRECTORY_PATH="${TERRAFORM_ENVIRONMENTS_DIR_PATH}/backend/local"
# shellcheck disable=SC2034
TERRAFORM_LOCAL_BACKEND_CONFIG_DIR_PATH="${TERRAFORM_ENVIRONMENTS_DIR_PATH}/backend-config/local"

# shellcheck disable=SC2034
NIX_CONFIG_DIR_PATH="${REPOSITORY_ROOT_PATH}/config/nix"

# The configuration of scripts/backup-secrets.sh, ignored by Git as the secret
# files are
SECRETS_BACKUP_CONFIG_DIRECTORY_PATH="${REPOSITORY_ROOT_PATH}/config/secrets-backup"
# One destination per line: a name, then the restic repository
SECRETS_BACKUP_DESTINATIONS_FILE_PATH="${SECRETS_BACKUP_CONFIG_DIRECTORY_PATH}/destinations"

# What rebuilds the secrets store, ignored by Git as the secret files are, and
# written by scripts/run-openbao.sh
# shellcheck disable=SC2034
OPENBAO_RECOVERY_DIRECTORY_PATH="${REPOSITORY_ROOT_PATH}/config/openbao"
# shellcheck disable=SC2034
OPENBAO_OPERATOR_KEY_FILE_PATH="${OPENBAO_RECOVERY_DIRECTORY_PATH}/operator-key.pem"
# The newest snapshot of the store; its modification time is its age
# shellcheck disable=SC2034
OPENBAO_SNAPSHOT_FILE_PATH="${OPENBAO_RECOVERY_DIRECTORY_PATH}/store.snap"

SUPER_LINTER_FIX_MODE_ENV_FILE_PATH="${REPOSITORY_ROOT_PATH}/config/lint/super-linter-fix-mode.env"

# Super-linter fixers that scripts/format.sh runs directly
FORMAT_SCRIPT_COVERED_FIXERS=(
  JAVASCRIPT_PRETTIER
  JSON_PRETTIER
  MARKDOWN
  MARKDOWN_PRETTIER
  NATURAL_LANGUAGE
  SHELL_SHFMT
  TERRAFORM_FMT
  YAML_PRETTIER
)

# Super-linter fixers that scripts/format.sh knowingly delegates to
# super-linter fix mode (LINTER_CONTAINER_FIX_MODE=true scripts/lint.sh)
FORMAT_SCRIPT_DELEGATED_FIXERS=(
  ANSIBLE
  EDITORCONFIG
  ENV
  JAVASCRIPT_ES
  JSON
  PYTHON_BLACK
  PYTHON_ISORT
  PYTHON_RUFF
)

get_super_linter_container_image() {
  local LINT_CI_JOB_PATH="${REPOSITORY_ROOT_PATH}/.github/workflows/lint.yaml"
  local DEFAULT_LINTER_CONTAINER_IMAGE_VERSION
  DEFAULT_LINTER_CONTAINER_IMAGE_VERSION="$(grep <"${LINT_CI_JOB_PATH}" "super-linter/super-linter" | awk -F '@' '{print $2}' | head --lines=1)"
  echo "ghcr.io/super-linter/super-linter:${LINTER_CONTAINER_IMAGE_VERSION:-${DEFAULT_LINTER_CONTAINER_IMAGE_VERSION}}"
}

check_format_script_fixer_coverage() {
  local -a UNACCOUNTED_FIXERS=()
  local FIXER
  local ACCOUNTED_FIXER
  local IS_ACCOUNTED

  while IFS= read -r FIXER; do
    IS_ACCOUNTED="false"
    for ACCOUNTED_FIXER in "${FORMAT_SCRIPT_COVERED_FIXERS[@]}" "${FORMAT_SCRIPT_DELEGATED_FIXERS[@]}"; do
      if [[ "${FIXER}" == "${ACCOUNTED_FIXER}" ]]; then
        IS_ACCOUNTED="true"
        break
      fi
    done
    if [[ "${IS_ACCOUNTED}" == "false" ]]; then
      UNACCOUNTED_FIXERS+=("${FIXER}")
    fi
  done < <(sed -n 's/^FIX_\([A-Z0-9_]*\)=true$/\1/p' "${SUPER_LINTER_FIX_MODE_ENV_FILE_PATH}")

  if [[ "${#UNACCOUNTED_FIXERS[@]}" -gt 0 ]]; then
    echo "Error: the following fixers are enabled in ${SUPER_LINTER_FIX_MODE_ENV_FILE_PATH} but scripts/format.sh doesn't account for them: ${UNACCOUNTED_FIXERS[*]}"
    echo "Either implement them in scripts/format.sh (FORMAT_SCRIPT_COVERED_FIXERS), or explicitly delegate them to super-linter fix mode (FORMAT_SCRIPT_DELEGATED_FIXERS). Both lists are in scripts/common.sh."
    return 1
  fi
}

# The files that tell Trivy and Checkov which findings to leave out name the
# file of each finding. Checkov matches a baseline entry by its resource and
# its check alone (read in its baseline.py at 3.3.19), so an entry whose file
# is gone still leaves out the same finding wherever it moved, under a name
# that no longer says where. Both scan the working tree, the files that Git
# ignores included, and those exist in the main checkout only, so an entry for
# one is left alone.
check_lint_ignore_file_entries() {
  local CHECKOUT_PATH="${1}"
  local TRIVY_IGNORE_FILE_PATH="config/lint/.trivyignore.yaml"
  local CHECKOV_BASELINE_FILE_PATH="config/lint/.checkov.baseline"
  local ENTRIES=""
  local IGNORE_FILE_PATH
  local ENTRY
  local RETURN_CODE=0

  # The items of each paths list
  if [[ -f "${CHECKOUT_PATH}/${TRIVY_IGNORE_FILE_PATH}" ]]; then
    ENTRIES+="$(awk -v ignore_file_path="${TRIVY_IGNORE_FILE_PATH}" '
      /^ *paths:/ { in_paths = 1; next }
      in_paths && /^ *- [^:]*$/ { sub(/^ *- /, ""); gsub(/"/, ""); print ignore_file_path "\t" $0; next }
      { in_paths = 0 }
    ' "${CHECKOUT_PATH}/${TRIVY_IGNORE_FILE_PATH}")"$'\n' || return
  fi

  # The file of each finding, as an absolute path from the root of the checkout
  if [[ -f "${CHECKOUT_PATH}/${CHECKOV_BASELINE_FILE_PATH}" ]]; then
    ENTRIES+="$(sed -n 's|^ *"file": "/\(.*\)",*$|'"${CHECKOV_BASELINE_FILE_PATH}"'\t\1|p' "${CHECKOUT_PATH}/${CHECKOV_BASELINE_FILE_PATH}")"$'\n' || return
  fi

  while IFS=$'\t' read -r IGNORE_FILE_PATH ENTRY; do
    if [[ -z "${ENTRY}" || "${ENTRY}" == *"*"* || -e "${CHECKOUT_PATH}/${ENTRY}" ]]; then
      continue
    fi
    if git -C "${CHECKOUT_PATH}" check-ignore --quiet -- "${ENTRY}"; then
      continue
    fi
    echo "Error: ${IGNORE_FILE_PATH} names a file that does not exist: ${ENTRY}. Name the file that holds the finding now, or remove the entry when the finding is gone."
    RETURN_CODE=1
  done <<<"${ENTRIES}"

  return "${RETURN_CODE}"
}

# Where super-linter saves what ansible-lint wrote to its standard error
# shellcheck disable=SC2034
ANSIBLE_LINT_OUTPUT_FILE_PATH="super-linter-output/super-linter/super-linter-parallel-stderr-ANSIBLE"

# The playbooks that ansible-lint cannot load, by design: it checks a playbook
# that another imports without the configured extra variables, and the restore
# playbook, which two Molecule playbooks import, has no default for its hosts.
# It is linted under its own name.
ANSIBLE_LINT_EXPECTED_LOAD_FAILURES=(
  "../../playbooks/restore-workloads.yaml"
)

# ansible-lint passes when it cannot load a playbook, and when it takes another
# directory as the project because its configuration file was not found: a
# passing run can have linted less than it seems, so its output has to name
# the project and no playbook beyond the expected ones.
check_ansible_lint_output() {
  local OUTPUT_FILE_PATH="${1}"
  local PLAYBOOKS
  local PLAYBOOK
  local EXPECTED_PLAYBOOK
  local IS_EXPECTED
  local RETURN_CODE=0

  if [[ ! -f "${OUTPUT_FILE_PATH}" ]]; then
    echo "Error: ansible-lint left no output in ${OUTPUT_FILE_PATH}: it did not run."
    return 1
  fi

  if ! grep -E 'Identified .*/config/ansible as project root' "${OUTPUT_FILE_PATH}" >/dev/null; then
    echo "Error: ansible-lint did not take config/ansible as the project root (${OUTPUT_FILE_PATH}): check ANSIBLE_DIRECTORY and ANSIBLE_CONFIG_FILE in config/lint/super-linter.env."
    RETURN_CODE=1
  fi

  PLAYBOOKS="$(sed -n 's/.*Failed to load \(.*\) playbook due to failing syntax check.*/\1/p' "${OUTPUT_FILE_PATH}" | LC_ALL=C sort --unique)" || return
  while IFS= read -r PLAYBOOK; do
    if [[ -z "${PLAYBOOK}" ]]; then
      continue
    fi
    IS_EXPECTED="false"
    for EXPECTED_PLAYBOOK in "${ANSIBLE_LINT_EXPECTED_LOAD_FAILURES[@]}"; do
      if [[ "${PLAYBOOK}" == "${EXPECTED_PLAYBOOK}" ]]; then
        IS_EXPECTED="true"
        break
      fi
    done
    if [[ "${IS_EXPECTED}" == "false" ]]; then
      echo "Error: ansible-lint could not load ${PLAYBOOK} and did not lint it (${OUTPUT_FILE_PATH}). Fix its syntax check, or add it to ANSIBLE_LINT_EXPECTED_LOAD_FAILURES in scripts/common.sh with the reason."
      RETURN_CODE=1
    fi
  done <<<"${PLAYBOOKS}"

  return "${RETURN_CODE}"
}

# What a lint run exits with: the status of the linters when they failed, and
# otherwise a failure when ansible-lint read less than a passing run seems to
# say. A linter shell runs no linter. Arguments: the exit status of the linter
# container, whether the run opened a linter shell, and the output of
# ansible-lint.
get_lint_run_exit_status() {
  local LINTER_EXIT_STATUS="${1}"
  local IS_LINTER_SHELL="${2}"
  local OUTPUT_FILE_PATH="${3}"

  if [[ "${IS_LINTER_SHELL}" != "true" ]] && ! check_ansible_lint_output "${OUTPUT_FILE_PATH}" && [[ "${LINTER_EXIT_STATUS}" -eq 0 ]]; then
    return "${ERR_ANSIBLE_LINT_OUTPUT}"
  fi

  return "${LINTER_EXIT_STATUS}"
}

# The NixOS test driver runs every command under pipefail: a grep that exits
# at the first match closes the pipe while the producer is still writing, and
# the producer's write error fails an assertion that matched. The files
# searched are those that hold test driver commands. The pattern reads one
# line: a grep after a pipe, by any of its names and paths, with a quiet
# option anywhere among its arguments.
check_nix_test_pipe_consumers() {
  local CHECKOUT_PATH="${1}"
  local QUIET_GREP_PATTERN='\|[[:space:]]*([^[:space:]|]*/)?[ef]?grep[[:space:]]([^|]*[[:space:]])?(-[A-Za-z]*q[A-Za-z]*|--quiet|--silent)([^A-Za-z0-9-]|$)'
  local -a TEST_DIRECTORY_PATHS=()
  local TEST_DIRECTORY_PATH
  local TEST_FILE_PATHS
  local -a TEST_FILE_PATH_LIST
  local MATCHES
  local RETURN_CODE=0

  # A checkout without the Nix configuration has no test to check
  for TEST_DIRECTORY_PATH in config/nix/tests config/nix/hosts; do
    if [[ -d "${CHECKOUT_PATH}/${TEST_DIRECTORY_PATH}" ]]; then
      TEST_DIRECTORY_PATHS+=("${TEST_DIRECTORY_PATH}")
    fi
  done
  if [[ "${#TEST_DIRECTORY_PATHS[@]}" -eq 0 ]]; then
    return 0
  fi

  # The list first, on its own: find returns the same status when the command
  # it runs selects no line and when it fails
  TEST_FILE_PATHS="$(cd "${CHECKOUT_PATH}" && find "${TEST_DIRECTORY_PATHS[@]}" -type f \( -path 'config/nix/tests/*.nix' -o -name 'test-override.nix' \))" || return
  if [[ -z "${TEST_FILE_PATHS}" ]]; then
    return 0
  fi
  readarray -t TEST_FILE_PATH_LIST <<<"${TEST_FILE_PATHS}"

  # grep returns 1 when it selects no line, and more when it fails
  MATCHES="$(cd "${CHECKOUT_PATH}" && grep -nHE -- "${QUIET_GREP_PATTERN}" "${TEST_FILE_PATH_LIST[@]}")" || RETURN_CODE="${?}"
  if [[ "${RETURN_CODE}" -gt 1 ]]; then
    echo "Error: could not read the NixOS test files to look for a grep that exits at the first match."
    return "${RETURN_CODE}"
  fi
  if [[ -n "${MATCHES}" ]]; then
    echo "Error: a test command pipes into a grep that exits at the first match, which fails the producer under the pipefail of the test driver. Read the whole stream instead (grep <pattern> > /dev/null):"
    echo "${MATCHES}"
    return 1
  fi
}

# A workflow tests a branch through its pull request and the default branch
# through a push: a push trigger that starts for another branch repeats the
# pull request run for the same commit, and a path that only the push trigger
# lists gets no run before the merge. A push trigger that names tags and no
# branch starts for no branch. The order of the paths counts, since a later
# pattern overrides an earlier one. The program reads the block style, and
# refuses the other ways to write the triggers and their filters (a value that
# is no list with an item on each line, an anchor, a merge key) instead of
# passing them unread.
check_workflow_triggers() {
  local CHECKOUT_PATH="${1}"
  local DEFAULT_BRANCH="master"
  local WORKFLOWS_DIRECTORY_PATH=".github/workflows"
  local WORKFLOW_FILE_PATHS
  local -a WORKFLOW_FILE_PATH_LIST
  local RETURN_CODE=0

  # A checkout without workflows has no trigger to check
  if [[ ! -d "${CHECKOUT_PATH}/${WORKFLOWS_DIRECTORY_PATH}" ]]; then
    return 0
  fi
  WORKFLOW_FILE_PATHS="$(cd "${CHECKOUT_PATH}" && find "${WORKFLOWS_DIRECTORY_PATH}" -type f \( -name '*.yaml' -o -name '*.yml' \) | LC_ALL=C sort)" || return
  if [[ -z "${WORKFLOW_FILE_PATHS}" ]]; then
    return 0
  fi
  readarray -t WORKFLOW_FILE_PATH_LIST <<<"${WORKFLOW_FILE_PATHS}"

  # awk returns 1 when a workflow breaks a rule, and more when it cannot read
  # a file
  # shellcheck disable=SC2016 # The awk program is not a shell expansion
  (cd "${CHECKOUT_PATH}" && awk -v default_branch="${DEFAULT_BRANCH}" '
    function refuse() {
      printf "Error: %s:%d: the check of the triggers reads the block style only. Write each event as a key of on, and each branches and paths filter as a list with an item on each line.\n", FILENAME, FNR
      is_refused = 1
      failures++
    }
    # The key that a line starts with, without its quotes
    function key_name(text) {
      sub(/[ \t]*:.*$/, "", text)
      gsub(/["\047]/, "", text)
      return text
    }
    function check_triggers() {
      # A push trigger that names tags and no branch starts for no branch
      if (!is_refused && ("push" in events) && (!has_tag_filter || has_branch_filter)) {
        if (branches["push"] != " " default_branch) {
          printf "Error: %s starts on pushes to other branches than %s (branches:%s). The pull request run tests a branch, and a push run there repeats it for the same commit. Give the push trigger a branches filter with %s alone.\n", workflow, default_branch, (branches["push"] == "" ? " none" : branches["push"]), default_branch
          failures++
        }
        if (("pull_request" in events) && paths["push"] != paths["pull_request"]) {
          printf "Error: %s filters other paths on pushes than on pull requests. The pull request run is the only test of a branch, so a path that only the push trigger lists gets no run before the merge. Give both events the same items in the same order:\n", workflow
          printf "  push:%s\n", (paths["push"] == "" ? " no path filter" : paths["push"])
          printf "  pull_request:%s\n", (paths["pull_request"] == "" ? " no path filter" : paths["pull_request"])
          failures++
        }
      }
      split("", events)
      split("", branches)
      split("", paths)
      has_branch_filter = 0
      has_tag_filter = 0
      is_refused = 0
    }
    FNR == 1 { check_triggers(); workflow = FILENAME; in_triggers = 0 }
    /^[ \t]*(#|$)/ { next }
    /^[^ \t]/ {
      # A list of events at the indentation of on
      if (in_triggers && $0 ~ /^-/) {
        refuse()
        next
      }
      in_triggers = ($0 ~ /:/ && key_name($0) == "on")
      event = ""
      event_indent = -1
      key = ""
      if (in_triggers && $0 !~ /^[^:]*:[ \t]*(#|$)/) refuse()
      next
    }
    !in_triggers { next }
    {
      indent = match($0, /[^ ]/) - 1
      line = substr($0, indent + 1)
      sub(/[ \t]+#.*$/, "", line)
      if (event_indent < 0) event_indent = indent
      if (indent == event_indent) {
        key = ""
        event = key_name(line)
        events[event] = 1
        # An event that is no key, or one of the two with a value on its line
        if (line !~ /^[^ \t:-][^ \t:]*[ \t]*:/ || ((event == "push" || event == "pull_request") && line !~ /:[ \t]*(null|~)?$/)) refuse()
      } else if (event != "push" && event != "pull_request") {
        next
      } else if (key != "" && line ~ /^-[ \t]/) {
        sub(/^-[ \t]+/, "", line)
        gsub(/^["\047]|["\047]$/, "", line)
        if (key == "branches") branches[event] = branches[event] " " line
        else paths[event] = paths[event] "\n    " key ": " line
      } else if (line ~ /^[^ \t:{[*&-][^:]*:/) {
        key = ""
        name = key_name(line)
        if (name == "branches" || name == "paths" || name == "paths-ignore") {
          key = name
          if (line !~ /:$/) refuse()
        }
        # A merge key brings filters that the program does not see
        if (name == "<<") refuse()
        if (event == "push" && (name == "branches" || name == "branches-ignore")) has_branch_filter = 1
        if (event == "push" && (name == "tags" || name == "tags-ignore")) has_tag_filter = 1
      } else if (key != "" || line ~ /^[{[*&]/) {
        # A value of a filter that is no item on a line of its own, or a value
        # of the event that is no key
        refuse()
      }
    }
    END { check_triggers(); if (failures > 0) exit 1 }
  ' "${WORKFLOW_FILE_PATH_LIST[@]}") || RETURN_CODE="${?}"
  if [[ "${RETURN_CODE}" -gt 1 ]]; then
    echo "Error: could not read the workflows to check their triggers."
  fi
  return "${RETURN_CODE}"
}

GITHUB_TOKEN_PATH="$(pwd)/.github-personal-access-token"

# shellcheck disable=SC2034
MKDOCS_IGNORE_IF_ONLY_CHANGED_FILES=(
  "docs/feed_rss_created.xml"
  "docs/feed_rss_updated.xml"
  "docs/sitemap.xml"
  "docs/sitemap.xml.gz"
)

_DOCKER_INTERACTIVE_TTY_OPTION=
if [ -t 0 ]; then
  _DOCKER_INTERACTIVE_TTY_OPTION="-it"
fi

break_line() {
  echo "--------------------------------"
}

is_command_available() {
  if command -v "${1}" >/dev/null 2>&1; then
    return 0
  else
    return 1
  fi
}

is_container_runtime_available() {
  if is_command_available "docker" && [ -e /var/run/docker.sock ]; then
    return 0
  else
    return 1
  fi
}

# The name of a container that allows one run at a time in this checkout, a Git
# worktree being a checkout of its own: the runs of one checkout share the
# files they write there, and the runs of two checkouts write none in common
# (the lint run of a worktree reads the Git metadata of the main repository).
# The hash tells apart two checkouts whose directories have the same name.
get_checkout_container_name() {
  local CONTAINER_BASE_NAME="${1}"
  local CHECKOUT_DIRECTORY_NAME
  local CHECKOUT_PATH_HASH

  CHECKOUT_DIRECTORY_NAME="$(basename "${REPOSITORY_ROOT_PATH}")"
  CHECKOUT_PATH_HASH="$(printf '%s' "${REPOSITORY_ROOT_PATH}" | sha256sum | cut -c 1-8)" || return

  echo "${CONTAINER_BASE_NAME}-${CHECKOUT_DIRECTORY_NAME//[^a-zA-Z0-9_-]/-}-${CHECKOUT_PATH_HASH}"
}

# A container with a set name allows one run at a time, and Docker's name
# conflict error suggests removing the container, which ends the run in
# progress: report the run in progress instead. The check is not atomic: two
# runs that start together still reach Docker's error.
exit_if_container_is_running() {
  local CONTAINER_NAME="${1}"
  local RUN_DESCRIPTION="${2}"

  if [ -n "$(docker ps --quiet --filter "name=^${CONTAINER_NAME}$")" ]; then
    echo "Another ${RUN_DESCRIPTION} is in progress (container: ${CONTAINER_NAME}). If another session started it, wait for it to finish and run this script again: removing the container ends that run. If you started it and it never finishes by itself (a preview, an open shell), stop it first."
    exit "${ERR_CONTAINER_ALREADY_RUNNING}"
  fi
}

# An EXIT trap for the scripts that may change the secret files: reports, on
# standard error, a set that scripts/backup-secrets.sh has not backed up. It
# says nothing in a checkout where that backup is not configured (a Git
# worktree, a fresh clone), and leaves the exit status of the script alone.
warn_about_secrets_without_backup() {
  # The backup sets the variable for the script that it starts, whose change
  # of the set it then backs up
  if [ "${SECRETS_BACKUP_IN_PROGRESS:-"false"}" = "true" ] || [ ! -f "${SECRETS_BACKUP_DESTINATIONS_FILE_PATH}" ]; then
    return 0
  fi

  local SECRETS_BACKUP_STATUS
  if ! SECRETS_BACKUP_STATUS="$("${REPOSITORY_ROOT_PATH}/scripts/backup-secrets.sh" status 2>&1)"; then
    # errexit applies inside a trap: a warning that cannot be written would
    # replace the exit status, and the signal of a closed pipe would end the
    # shell, so a subshell writes it
    (echo "${SECRETS_BACKUP_STATUS}" >&2) || true
  fi
}

activate_python_virtual_environment() {
  local VENV_PATH="${1}"

  if [ -z "${VIRTUAL_ENV-}" ]; then
    echo "Activating the virtual environment in ${VENV_PATH}"
    # shellcheck source=/dev/null
    . "${VENV_PATH}/bin/activate"
  else
    echo "You're already inside a Python virtual environment. Skipping the activation of ${VENV_PATH}"
  fi

  unset VENV_PATH
}

is_python_virtual_environment_up_to_date() {
  local PYTHON_VIRTUAL_ENVIRONMENT_CHECK_RETURN_CODE=0
  if [ ! -e "${1}" ]; then
    # The virtual environment doesn't exist, so it can't be up to date by definition
    PYTHON_VIRTUAL_ENVIRONMENT_CHECK_RETURN_CODE=1
  else
    activate_python_virtual_environment "${1}"
    if [ "$(pip list --outdated | wc -l)" -eq 0 ]; then
      echo "The Python virtual environment (${1}) is up to date."
    else
      echo "The Python virtual environment (${1}) is not up to date. Outdated packages:"
      pip list --outdated
      PYTHON_VIRTUAL_ENVIRONMENT_CHECK_RETURN_CODE=2
    fi
    deactivate
  fi

  return ${PYTHON_VIRTUAL_ENVIRONMENT_CHECK_RETURN_CODE}
}

create_and_activate_python_virtual_environment() {
  local PYTHON_VIRTUAL_ENVIRONMENT_PATH="${1}"
  local PIP_REQUIREMENTS_PATH="${2:-""}"
  local _FORCE_UPDATE_PYTHON_VIRTUAL_ENVIRONMENT="${3:-"false"}"

  if [ -e "${PYTHON_VIRTUAL_ENVIRONMENT_PATH}" ] && ! is_python_virtual_environment_up_to_date "${PYTHON_VIRTUAL_ENVIRONMENT_PATH}" && [ "${_FORCE_UPDATE_PYTHON_VIRTUAL_ENVIRONMENT}" = "true" ]; then
    echo "The ${PYTHON_VIRTUAL_ENVIRONMENT_PATH} virtual environment already exists but it's not up to date. Deleting it..."
    rm -rf "${PYTHON_VIRTUAL_ENVIRONMENT_PATH}"
  fi

  if [ ! -e "${PYTHON_VIRTUAL_ENVIRONMENT_PATH}" ]; then
    echo "Creating a virtual environment in ${PYTHON_VIRTUAL_ENVIRONMENT_PATH}"
    python3 -m venv "${PYTHON_VIRTUAL_ENVIRONMENT_PATH}" --upgrade-deps

    activate_python_virtual_environment "${PYTHON_VIRTUAL_ENVIRONMENT_PATH}"

    echo "Ensure wheel is installed and up to date"
    pip3 install --upgrade wheel

    if [ -n "${PIP_REQUIREMENTS_PATH}" ]; then
      if [ ! -r "${PIP_REQUIREMENTS_PATH}" ]; then
        echo "Error: ${PIP_REQUIREMENTS_PATH} doesn't exist"
        exit 1
      fi
      echo "Installing dependencies from requirements file: ${PIP_REQUIREMENTS_PATH}"
      pip3 install -r "${PIP_REQUIREMENTS_PATH}"
    fi
  else
    echo "The virtual environment already exists: ${PYTHON_VIRTUAL_ENVIRONMENT_PATH}"
    activate_python_virtual_environment "${PYTHON_VIRTUAL_ENVIRONMENT_PATH}"
  fi

  unset PIP_REQUIREMENTS_PATH
  unset PYTHON_VIRTUAL_ENVIRONMENT_PATH
  unset _FORCE_UPDATE_PYTHON_VIRTUAL_ENVIRONMENT
}

check_github_token_file() {
  if [ ! -f "${GITHUB_TOKEN_PATH}" ]; then
    echo "Error: ${GITHUB_TOKEN_PATH} doesn't exist, or is not a file."
    exit "${ERR_MISSING_GITHUB_TOKEN_FILE}"
  fi
}

check_if_uncommitted_files_only_include_files() {
  local GIT_REPOSITORY_PATH="${1}"
  shift

  local -a FILES_TO_CHECK=("$@")
  local -a CHANGED_FILES

  echo "Git repository path: ${GIT_REPOSITORY_PATH}"
  echo "FILES_TO_CHECK: ${FILES_TO_CHECK[*]}"

  if ! git -C "${GIT_REPOSITORY_PATH}" status; then
    return "${ERR_ARGUMENT_EVAL}"
  fi

  readarray -d '' -t CHANGED_FILES < <(git -C "${GIT_REPOSITORY_PATH}" diff-files -z --name-only)
  readarray -d '' -t SORTED_CHANGED_FILES < <(printf '%s\0' "${CHANGED_FILES[@]}" | sort -z)

  echo "Changed files (${#SORTED_CHANGED_FILES[@]}) in working directory: ${SORTED_CHANGED_FILES[*]}"

  readarray -d '' -t SORTED_FILES_TO_CHECK < <(printf '%s\0' "${FILES_TO_CHECK[@]}" | sort -z)

  local CHANGED_FILE_IN_FILES_TO_CHECK_ARRAY="false"

  for changed_file in "${SORTED_CHANGED_FILES[@]}"; do
    echo "Checking if ${changed_file} is in ${SORTED_FILES_TO_CHECK[*]}"
    CHANGED_FILE_IN_FILES_TO_CHECK_ARRAY="false"
    for file_to_check in "${SORTED_FILES_TO_CHECK[@]}"; do
      if [[ "${changed_file}" == "${file_to_check}" ]]; then
        CHANGED_FILE_IN_FILES_TO_CHECK_ARRAY="true"
        break
      fi
    done

    if [[ "${CHANGED_FILE_IN_FILES_TO_CHECK_ARRAY}" == "false" ]]; then
      echo "${changed_file} is not in the array of files to check"
      break
    else
      echo "${changed_file} is in the array of files to check"
    fi
  done

  if [[ "${CHANGED_FILE_IN_FILES_TO_CHECK_ARRAY}" == "true" ]]; then
    echo "Working directory changes only contain the files to check"
    return 0
  else
    echo "Working directory changes don't contain only the files to check"
    return 1
  fi
}

check_if_uncommitted_files_only_include_mkdocs_files_to_ignore() {
  local GIT_REPOSITORY_PATH="${1}"
  shift

  if check_if_uncommitted_files_only_include_files "${GIT_REPOSITORY_PATH}" "${MKDOCS_IGNORE_IF_ONLY_CHANGED_FILES[@]}"; then
    echo "Working directory only MkDocs contains files to ignore"
    return 0
  else
    echo "Working directory changes don't contain only MkDocs files to ignore"
    return 1
  fi
}

git_log_graph() {
  local GIT_REPOSITORY_PATH="${1}"
  local -i GIT_COMMITS_LIMIT_COUNT="${2:-0}"

  local -a GIT_LOG_COMMAND=(git --no-pager -C "${GIT_REPOSITORY_PATH}" log)
  GIT_LOG_COMMAND+=(--abbrev-commit)
  GIT_LOG_COMMAND+=(--all)
  GIT_LOG_COMMAND+=(--decorate)
  GIT_LOG_COMMAND+=(--format=oneline)
  GIT_LOG_COMMAND+=(--graph)

  if [[ "${GIT_COMMITS_LIMIT_COUNT}" -gt 0 ]]; then
    GIT_LOG_COMMAND+=(--max-count="${GIT_COMMITS_LIMIT_COUNT}")
  fi

  "${GIT_LOG_COMMAND[@]}"
}
