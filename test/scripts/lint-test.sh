#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# Checks what scripts/lint.sh does before the linter starts, in a fixture
# checkout where Docker is a stand-in. A request for the usage text starts no
# run. The results of an earlier run: a run
# that stops before the linter starts leaves none behind, even when only the
# container can remove them, and a run that another run refuses, or a linter
# shell, leaves them where they are. The files that the linters do not read: a
# run names the new ones, staged or not, renamed ones included, and no changed
# one. The entries of the files that leave findings out: a run stops on one
# that names a missing file, unless Git ignores that file or the entry is a
# pattern. The commands of the NixOS tests: a run stops on one that pipes into
# a grep that exits at the first match, and on a test file it cannot read. The
# triggers of the workflows: a run stops on a push trigger that starts for
# another branch than the default one, on path filters that differ between
# pushes and pull requests, on a style that the check does not read, and on a
# workflow it cannot read. The Git metadata of the checkout: the linter
# container gets it read-only, which the arguments of the one run that reaches
# the container show. No fixture run starts a linter, so the functions that
# read what ansible-lint wrote and that decide the exit status of a run are
# called here, on outputs written with the lines of a real run.

SCRIPT_FULL_DIRECTORY_PATH="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
REPOSITORY_ROOT_PATH="$(readlink -f "${SCRIPT_FULL_DIRECTORY_PATH}/../..")"

TEST_DIRECTORY_PATH="$(mktemp --directory)"
clean_up() {
  chmod --recursive u+w "${TEST_DIRECTORY_PATH}"
  rm -fr "${TEST_DIRECTORY_PATH}"
}
trap clean_up EXIT

CHECKOUT_PATH="${TEST_DIRECTORY_PATH}/checkout"
STAND_INS_PATH="${TEST_DIRECTORY_PATH}/bin"
OUTPUT_FILE_PATH="${TEST_DIRECTORY_PATH}/output"

mkdir --parents \
  "${CHECKOUT_PATH}/.github/workflows" \
  "${CHECKOUT_PATH}/config/lint" \
  "${CHECKOUT_PATH}/scripts" \
  "${CHECKOUT_PATH}/test/scripts" \
  "${STAND_INS_PATH}"
cp "${REPOSITORY_ROOT_PATH}/.github/workflows/lint.yaml" "${CHECKOUT_PATH}/.github/workflows/"
cp "${REPOSITORY_ROOT_PATH}/config/lint/"*.env "${CHECKOUT_PATH}/config/lint/"
cp "${REPOSITORY_ROOT_PATH}/scripts/common.sh" "${REPOSITORY_ROOT_PATH}/scripts/lint.sh" "${CHECKOUT_PATH}/scripts/"
# What the cases need Git to ignore: the results of a lint run, and a secret
# file that exists in the main checkout only
printf '%s\n' "super-linter-output" "super-linter.log" "secrets.y*ml" >"${CHECKOUT_PATH}/.gitignore"
git init --quiet "${CHECKOUT_PATH}"

# The run stops here, before the linter container starts, unless the case asks
# for the check to pass
# shellcheck disable=SC2016 # The stand-in expands the variable, not this script
printf '#!/usr/bin/env sh\necho "The documentation shape check (stand-in)"\nexit "${TEST_DOCS_SHAPE_EXIT_STATUS:-1}"\n' >"${CHECKOUT_PATH}/test/scripts/docs-shape-test.sh"

# Answers the query for the running container, removes the results as the
# container does (as root, whatever their permissions), writes the arguments of
# the linter run where a case asks for them, and fails any other call
cat >"${STAND_INS_PATH}/docker" <<'EOF'
#!/usr/bin/env sh
if [ "${1}" = "ps" ]; then
  echo "${TEST_RUNNING_CONTAINER_ID:-}"
  exit 0
fi
if [ "${1}" = "run" ] && [ "${2}" = "--entrypoint" ] && [ "${3}" = "rm" ]; then
  chmod -R u+w super-linter-output
  rm -fr super-linter.log super-linter-output
  exit 0
fi
if [ "${1}" = "run" ] && [ -n "${TEST_LINTER_ARGUMENTS_FILE_PATH:-}" ]; then
  printf '%s\n' "$@" >"${TEST_LINTER_ARGUMENTS_FILE_PATH}"
  exit 0
fi
echo "Unexpected call: docker $*" >&2
exit 99
EOF
chmod +x "${CHECKOUT_PATH}/test/scripts/docs-shape-test.sh" "${STAND_INS_PATH}/docker"

# shellcheck source=/dev/null
. "${REPOSITORY_ROOT_PATH}/scripts/common.sh"

write_earlier_results() {
  mkdir --parents "${CHECKOUT_PATH}/super-linter-output"
  echo "earlier run" >"${CHECKOUT_PATH}/super-linter-output/super-linter-summary.md"
  echo "earlier run" >"${CHECKOUT_PATH}/super-linter.log"
}

# Arguments: the expected exit status, the container that docker reports, and
# whether the run opens a linter shell
run_lint() {
  local EXPECTED_EXIT_STATUS="${1}"
  local RUNNING_CONTAINER_ID="${2}"
  local OPEN_SHELL="${3:-"false"}"
  local EXIT_STATUS=0

  (cd "${CHECKOUT_PATH}" && PATH="${STAND_INS_PATH}:${PATH}" TEST_RUNNING_CONTAINER_ID="${RUNNING_CONTAINER_ID}" LINTER_CONTAINER_OPEN_SHELL="${OPEN_SHELL}" scripts/lint.sh) >"${OUTPUT_FILE_PATH}" 2>&1 || EXIT_STATUS="${?}"
  if [ "${EXIT_STATUS}" -ne "${EXPECTED_EXIT_STATUS}" ]; then
    echo "Expected the exit status ${EXPECTED_EXIT_STATUS}, got ${EXIT_STATUS}:" >&2
    cat "${OUTPUT_FILE_PATH}" >&2
    exit 1
  fi
}

exit_if_earlier_results_remain() {
  local RESULT_PATH
  for RESULT_PATH in super-linter.log super-linter-output; do
    if [ -e "${CHECKOUT_PATH}/${RESULT_PATH}" ]; then
      echo "The results of the earlier run are still there: ${RESULT_PATH}" >&2
      exit 1
    fi
  done
}

# Argument: the run that should have left the results alone
exit_if_earlier_results_are_gone() {
  local RESULT_PATH
  for RESULT_PATH in super-linter.log super-linter-output/super-linter-summary.md; do
    if [ ! -e "${CHECKOUT_PATH}/${RESULT_PATH}" ]; then
      echo "${1} removed the results of the earlier run: ${RESULT_PATH}" >&2
      exit 1
    fi
  done
}

echo "A request for the usage text prints it and starts no run"
write_earlier_results
(cd "${CHECKOUT_PATH}" && PATH="${STAND_INS_PATH}:${PATH}" scripts/lint.sh --help) >"${OUTPUT_FILE_PATH}" 2>&1
if ! grep --fixed-strings -- "Usage: scripts/lint.sh" "${OUTPUT_FILE_PATH}" >/dev/null || grep --fixed-strings -- "Running lint checks" "${OUTPUT_FILE_PATH}" >/dev/null; then
  echo "Expected the usage text and no run:" >&2
  cat "${OUTPUT_FILE_PATH}" >&2
  exit 1
fi
exit_if_earlier_results_are_gone "A request for the usage text"

echo "A run that stops before the linter starts leaves no earlier results"
write_earlier_results
run_lint 1 ""
exit_if_earlier_results_remain

echo "A run removes the earlier results that only the container can remove"
write_earlier_results
chmod a-w "${CHECKOUT_PATH}/super-linter-output"
run_lint 1 ""
exit_if_earlier_results_remain

echo "A run that another run refuses leaves that run's results alone"
write_earlier_results
run_lint "${ERR_CONTAINER_ALREADY_RUNNING}" "0123456789ab"
exit_if_earlier_results_are_gone "The refused run"

echo "A linter shell leaves the earlier results alone"
run_lint 1 "" "true"
exit_if_earlier_results_are_gone "The linter shell"

echo "A run gives the linter container the Git metadata of the checkout read-only"
# The stand-in of the linter passes and leaves no output of ansible-lint
LINTER_ARGUMENTS_FILE_PATH="${TEST_DIRECTORY_PATH}/linter-arguments"
TEST_DOCS_SHAPE_EXIT_STATUS=0 TEST_LINTER_ARGUMENTS_FILE_PATH="${LINTER_ARGUMENTS_FILE_PATH}" run_lint "${ERR_ANSIBLE_LINT_OUTPUT}" ""
if ! grep --line-regexp --fixed-strings -- "${CHECKOUT_PATH}/.git:/tmp/lint/.git:ro" "${LINTER_ARGUMENTS_FILE_PATH}" >/dev/null; then
  echo "The linter container can write the Git metadata of the checkout:" >&2
  cat "${OUTPUT_FILE_PATH}" "${LINTER_ARGUMENTS_FILE_PATH}" >&2
  exit 1
fi

commit_fixture_checkout() {
  git -C "${CHECKOUT_PATH}" add --all
  git -C "${CHECKOUT_PATH}" -c user.name="Test" -c user.email="test@example.com" -c commit.gpgsign=false commit --quiet --no-verify --message "Fixture"
}

NEW_FILES_NOTICE="they do not read these new files"

echo "A run on a checkout without new files names none"
commit_fixture_checkout
echo "# A changed file" >>"${CHECKOUT_PATH}/.github/workflows/lint.yaml"
run_lint 1 ""
if grep --fixed-strings "${NEW_FILES_NOTICE}" "${OUTPUT_FILE_PATH}" >/dev/null; then
  echo "The run named new files in a checkout that has none:" >&2
  cat "${OUTPUT_FILE_PATH}" >&2
  exit 1
fi

echo "A run names the new files, staged or not, and no changed one"
echo "untracked" >"${CHECKOUT_PATH}/new-untracked.md"
echo "staged" >"${CHECKOUT_PATH}/new-staged.md"
git -C "${CHECKOUT_PATH}" add new-staged.md
# A file that Git knows without its content, and a committed file under a new
# name: the linters read neither
echo "intent to add" >"${CHECKOUT_PATH}/new-intent-to-add.md"
git -C "${CHECKOUT_PATH}" add --intent-to-add new-intent-to-add.md
git -C "${CHECKOUT_PATH}" mv config/lint/super-linter.env config/lint/super-linter-renamed.env
run_lint 1 ""
git -C "${CHECKOUT_PATH}" mv config/lint/super-linter-renamed.env config/lint/super-linter.env
for EXPECTED_LINE in "  new-staged.md" "  new-untracked.md" "  new-intent-to-add.md" "  config/lint/super-linter-renamed.env"; do
  if ! grep --line-regexp --fixed-strings -- "${EXPECTED_LINE}" "${OUTPUT_FILE_PATH}" >/dev/null; then
    echo "The run did not name a new file (${EXPECTED_LINE}):" >&2
    cat "${OUTPUT_FILE_PATH}" >&2
    exit 1
  fi
done
if grep --line-regexp --fixed-strings -- "  .github/workflows/lint.yaml" "${OUTPUT_FILE_PATH}" >/dev/null; then
  echo "The run named a changed file, which the linters read:" >&2
  cat "${OUTPUT_FILE_PATH}" >&2
  exit 1
fi

# Arguments: the file that the Trivy entry names, and the file that the Checkov
# entry names
write_lint_ignore_files() {
  printf 'misconfigurations:\n  - id: DS-0002\n    paths:\n      - %s\n' "${1}" >"${CHECKOUT_PATH}/config/lint/.trivyignore.yaml"
  printf '{\n    "failed_checks": [\n        {\n            "file": "/%s",\n            "findings": []\n        }\n    ]\n}\n' "${2}" >"${CHECKOUT_PATH}/config/lint/.checkov.baseline"
}

# Argument: the entry that the run should have reported
exit_unless_entry_is_reported() {
  if ! grep --fixed-strings -- "names a file that does not exist: ${1}." "${OUTPUT_FILE_PATH}" >/dev/null; then
    echo "The run did not report the entry ${1}:" >&2
    cat "${OUTPUT_FILE_PATH}" >&2
    exit 1
  fi
}

echo "A run goes on when the entries name files that exist, or that Git ignores"
write_lint_ignore_files "scripts/lint.sh" "config/secrets.yaml"
run_lint 1 ""

echo "A run goes on when an entry that matches no file is a pattern"
write_lint_ignore_files "scripts/missing-*.sh" "scripts/lint.sh"
run_lint 1 ""

echo "A run stops on a Trivy entry that names a missing file"
write_lint_ignore_files "scripts/missing-for-trivy.sh" "scripts/lint.sh"
run_lint "${ERR_LINT_IGNORE_FILE_ENTRY}" ""
exit_unless_entry_is_reported "scripts/missing-for-trivy.sh"

echo "A run stops on a Checkov entry that names a missing file"
write_lint_ignore_files "scripts/lint.sh" "scripts/missing-for-checkov.sh"
run_lint "${ERR_LINT_IGNORE_FILE_ENTRY}" ""
exit_unless_entry_is_reported "scripts/missing-for-checkov.sh"

# Entries that name a file that exists, so that a run gets past them
write_lint_ignore_files "scripts/lint.sh" "scripts/lint.sh"
mkdir -p "${CHECKOUT_PATH}/config/nix/tests" "${CHECKOUT_PATH}/config/nix/hosts/example"

echo "A run goes on when the test commands read the whole stream"
# A comment may name the option, and a pattern may hold its letters
printf '%s\n' "# no \`grep -q\`" "machine.succeed(\"journalctl | grep 'ready' > /dev/null\")" "machine.succeed(\"journalctl | grep --line-regexp 'almost-q ready' > /dev/null\")" >"${CHECKOUT_PATH}/config/nix/tests/make-test.nix"
printf '%s\n' "machine.succeed(\"systemctl is-active example\")" >"${CHECKOUT_PATH}/config/nix/hosts/example/test-override.nix"
run_lint 1 ""

echo "A run stops on a test command that pipes into a quiet grep, however it is written"
for QUIET_GREP in "grep -q 'ready'" "grep -E -q 'ready'" "grep 'ready' -q" "grep --silent 'ready'" "egrep -q 'ready'" "/run/current-system/sw/bin/grep -q 'ready'"; do
  printf '%s\n' "machine.succeed(\"journalctl | ${QUIET_GREP}\")" >"${CHECKOUT_PATH}/config/nix/tests/make-test.nix"
  run_lint "${ERR_NIX_TEST_PIPE_CONSUMER}" ""
  if ! grep --fixed-strings -- "config/nix/tests/make-test.nix:1:" "${OUTPUT_FILE_PATH}" >/dev/null; then
    echo "The run did not name the line of the command (${QUIET_GREP}):" >&2
    cat "${OUTPUT_FILE_PATH}" >&2
    exit 1
  fi
done
printf '%s\n' "machine.succeed(\"journalctl | grep 'ready' > /dev/null\")" >"${CHECKOUT_PATH}/config/nix/tests/make-test.nix"

echo "A run stops on a test file that it cannot read"
chmod a-r "${CHECKOUT_PATH}/config/nix/tests/make-test.nix"
run_lint "${ERR_NIX_TEST_PIPE_CONSUMER}" ""
chmod u+r "${CHECKOUT_PATH}/config/nix/tests/make-test.nix"
if ! grep --fixed-strings -- "could not read the NixOS test files" "${OUTPUT_FILE_PATH}" >/dev/null; then
  echo "The run did not report the test file that it could not read:" >&2
  cat "${OUTPUT_FILE_PATH}" >&2
  exit 1
fi

echo "A run stops on such a command in the test of a host"
printf '%s\n' "machine.wait_until_succeeds(\"journalctl | grep --quiet 'ready'\")" >"${CHECKOUT_PATH}/config/nix/hosts/example/test-override.nix"
run_lint "${ERR_NIX_TEST_PIPE_CONSUMER}" ""
if ! grep --fixed-strings -- "config/nix/hosts/example/test-override.nix:1:" "${OUTPUT_FILE_PATH}" >/dev/null; then
  echo "The run did not name the line of the command:" >&2
  cat "${OUTPUT_FILE_PATH}" >&2
  exit 1
fi

# A host test that reads the whole stream, so that a run gets past it
printf '%s\n' "machine.succeed(\"systemctl is-active example\")" >"${CHECKOUT_PATH}/config/nix/hosts/example/test-override.nix"

WORKFLOW_FIXTURE_FILE_PATH="${CHECKOUT_PATH}/.github/workflows/example.yaml"
# The push trigger of a workflow that passes, up to its path filter
WORKFLOW_PUSH_TRIGGER_LINES=("on:" "  push:" "    branches:" "      - master")

# Arguments: the text that the report has to hold, then the lines of the
# workflow
exit_unless_workflow_is_reported() {
  local EXPECTED_TEXT="${1}"
  shift

  printf '%s\n' "$@" >"${WORKFLOW_FIXTURE_FILE_PATH}"
  run_lint "${ERR_WORKFLOW_TRIGGERS}" ""
  if ! grep --fixed-strings -- "${EXPECTED_TEXT}" "${OUTPUT_FILE_PATH}" >/dev/null; then
    echo "The run did not report the workflow (${EXPECTED_TEXT}):" >&2
    cat "${OUTPUT_FILE_PATH}" >&2
    exit 1
  fi
}

echo "A run goes on when both events filter the same paths, however they are quoted"
# The values of the other events and of the jobs are not read
printf '%s\n' "name: Example" "on: # A comment" "  push:" "    # A comment" "    branches:" "      - master" "    paths:" "      - \"scripts/**\"" "      # A comment" "      - \"!scripts/skip.sh\"" "  pull_request:" "    types: [opened, synchronize]" "    paths:" "      - scripts/** # A comment" "      - '!scripts/skip.sh'" "  workflow_dispatch: {}" "  schedule:" "    - cron: \"0 2 * * *\"" "  workflow_call:" "    inputs:" "      paths:" "        type: string" "jobs:" "  example:" "    steps:" "      - with:" "          paths: [other]" >"${WORKFLOW_FIXTURE_FILE_PATH}"
run_lint 1 ""

echo "A run goes on when the keys are quoted and a list follows the path filter"
# The items of the types are no paths, and an item may follow a tab
printf '%s\n' "'on':" "  \"push\":" "    \"branches\":" "      - master" "    'paths' :" $'      -\t"scripts/**"' "  pull_request:" "    \"paths\":" "      - \"scripts/**\"" "    types:" "      - opened" >"${WORKFLOW_FIXTURE_FILE_PATH}"
run_lint 1 ""

echo "A run goes on when an event has no value"
printf '%s\n' "\"on\":" "  push:" "    branches:" "      - master" "  pull_request: ~" >"${WORKFLOW_FIXTURE_FILE_PATH}"
run_lint 1 ""

echo "A run goes on when a push trigger names tags and no branch"
# A push of a tag is no test of a branch, whose paths it need not filter
printf '%s\n' "on:" "  push:" "    tags:" "      - \"v*\"" "  pull_request:" "    paths:" "      - \"scripts/**\"" >"${WORKFLOW_FIXTURE_FILE_PATH}"
run_lint 1 ""

echo "A run goes on when a workflow starts on one of the two events"
printf '%s\n' "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" "    paths:" "      - \"scripts/**\"" >"${WORKFLOW_FIXTURE_FILE_PATH}"
run_lint 1 ""
printf '%s\n' "on:" "  pull_request:" "    paths:" "      - \"scripts/**\"" >"${WORKFLOW_FIXTURE_FILE_PATH}"
run_lint 1 ""

WORKFLOW_PATHS_REPORT=".github/workflows/example.yaml filters other paths on pushes than on pull requests"

echo "A run stops on a pull request trigger that filters fewer paths"
exit_unless_workflow_is_reported "${WORKFLOW_PATHS_REPORT}" "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" "    paths:" "      - \"scripts/**\"" "      - \"test/scripts/**\"" "  pull_request:" "    paths:" "      - \"scripts/**\""

echo "A run stops on a path filter that one event alone carries"
exit_unless_workflow_is_reported "pull_request: no path filter" "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" "    paths:" "      - \"scripts/**\"" "  pull_request: null"
exit_unless_workflow_is_reported "push: no path filter" "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" "  pull_request:" "    paths:" "      - \"scripts/**\""

echo "A run stops on the same paths in another order, or left out instead of filtered"
exit_unless_workflow_is_reported "${WORKFLOW_PATHS_REPORT}" "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" "    paths:" "      - \"scripts/**\"" "      - \"!scripts/skip.sh\"" "  pull_request:" "    paths:" "      - \"!scripts/skip.sh\"" "      - \"scripts/**\""
exit_unless_workflow_is_reported "${WORKFLOW_PATHS_REPORT}" "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" "    paths:" "      - \"scripts/**\"" "  pull_request:" "    paths-ignore:" "      - \"scripts/**\""

echo "A run stops on a push trigger that names another branch, or none"
exit_unless_workflow_is_reported "(branches: master example)" "on:" "  push:" "    branches:" "      - master" "      - example" "  pull_request: null"
exit_unless_workflow_is_reported "(branches: none)" "on:" "  push:" "    paths:" "      - \"scripts/**\"" "  pull_request:" "    paths:" "      - \"scripts/**\""
exit_unless_workflow_is_reported "(branches: none)" "on:" "  push: null"
exit_unless_workflow_is_reported "(branches: none)" "on:" "  push:" "    branches-ignore:" "      - example" "    tags:" "      - \"v*\""

echo "A run stops on quoted keys as on plain ones"
exit_unless_workflow_is_reported "(branches: none)" "'on':" "  push:" "    paths:" "      - \"scripts/**\""
exit_unless_workflow_is_reported "${WORKFLOW_PATHS_REPORT}" "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" "    \"paths\":" "      - \"scripts/**\"" "  pull_request:" "    'paths':" "      - \"test/scripts/**\""

echo "A run stops on the workflow that it reads last"
printf '%s\n' "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" >"${WORKFLOW_FIXTURE_FILE_PATH}"
LAST_WORKFLOW_FIXTURE_FILE_PATH="${CHECKOUT_PATH}/.github/workflows/workflow-read-last.yaml"
printf '%s\n' "on:" "  push: null" >"${LAST_WORKFLOW_FIXTURE_FILE_PATH}"
run_lint "${ERR_WORKFLOW_TRIGGERS}" ""
rm "${LAST_WORKFLOW_FIXTURE_FILE_PATH}"
if ! grep --fixed-strings -- ".github/workflows/workflow-read-last.yaml starts on pushes to other branches" "${OUTPUT_FILE_PATH}" >/dev/null; then
  echo "The run did not report the workflow that it reads last:" >&2
  cat "${OUTPUT_FILE_PATH}" >&2
  exit 1
fi

echo "A run stops on triggers in a style that the check does not read"
WORKFLOW_STYLE_REPORT=".github/workflows/example.yaml:1: the check of the triggers reads the block style only"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "on: push"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "on: [push, pull_request]"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "on: { push: { branches: [master] } }"
WORKFLOW_STYLE_REPORT=".github/workflows/example.yaml:2: the check of the triggers reads the block style only"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "on:" "  - push" "  - pull_request"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "on:" "- push" "- pull_request"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "on:" "  push: { branches: [master] }"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "on:" "  push: &push" "    branches:" "      - master" "  pull_request: *push"
WORKFLOW_STYLE_REPORT=".github/workflows/example.yaml:3: the check of the triggers reads the block style only"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "on:" "  push:" "    branches: [master]"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "on:" "  push:" "    paths: &paths" "      - \"scripts/**\"" "  pull_request:" "    paths: *paths"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "on:" "  push:" "    <<: *filters" "  pull_request:" "    <<: *filters"
WORKFLOW_STYLE_REPORT=".github/workflows/example.yaml:6: the check of the triggers reads the block style only"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" "    paths:" "      [\"scripts/**\"]"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" "  pull_request:" "    { paths: [\"scripts/**\"] }"
exit_unless_workflow_is_reported "${WORKFLOW_STYLE_REPORT}" "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" "  pull_request:" "    *filters"

echo "A run stops on a workflow that it cannot read"
printf '%s\n' "${WORKFLOW_PUSH_TRIGGER_LINES[@]}" >"${WORKFLOW_FIXTURE_FILE_PATH}"
chmod a-r "${WORKFLOW_FIXTURE_FILE_PATH}"
run_lint "${ERR_WORKFLOW_TRIGGERS}" ""
chmod u+r "${WORKFLOW_FIXTURE_FILE_PATH}"
if ! grep --fixed-strings -- "could not read the workflows" "${OUTPUT_FILE_PATH}" >/dev/null; then
  echo "The run did not report the workflow that it could not read:" >&2
  cat "${OUTPUT_FILE_PATH}" >&2
  exit 1
fi

ANSIBLE_LINT_TEST_OUTPUT_FILE_PATH="${TEST_DIRECTORY_PATH}/ansible-lint-output"
ANSIBLE_LINT_PROJECT_ROOT_LINE="INFO     Identified /tmp/lint/config/ansible as project root due config file /tmp/lint/config/ansible/.ansible-lint.yml."
ANSIBLE_LINT_EXPECTED_FAILURE_LINE="ERROR    Failed to load ${ANSIBLE_LINT_EXPECTED_LOAD_FAILURES[0]} playbook due to failing syntax check."

# Arguments: the expected return code, a text that the report has to hold (or
# an empty one), then the lines of the output, or none for a missing file
check_ansible_lint_output_case() {
  local EXPECTED_RETURN_CODE="${1}"
  local EXPECTED_TEXT="${2}"
  shift 2
  local RETURN_CODE=0

  rm -f "${ANSIBLE_LINT_TEST_OUTPUT_FILE_PATH}"
  if [ "${#}" -gt 0 ]; then
    printf '%s\n' "$@" >"${ANSIBLE_LINT_TEST_OUTPUT_FILE_PATH}"
  fi
  check_ansible_lint_output "${ANSIBLE_LINT_TEST_OUTPUT_FILE_PATH}" >"${OUTPUT_FILE_PATH}" 2>&1 || RETURN_CODE="${?}"
  if [ "${RETURN_CODE}" -ne "${EXPECTED_RETURN_CODE}" ] || { [ -n "${EXPECTED_TEXT}" ] && ! grep --fixed-strings -- "${EXPECTED_TEXT}" "${OUTPUT_FILE_PATH}" >/dev/null; }; then
    echo "Expected the return code ${EXPECTED_RETURN_CODE} and the text \"${EXPECTED_TEXT}\", got ${RETURN_CODE}:" >&2
    cat "${OUTPUT_FILE_PATH}" >&2
    exit 1
  fi
}

echo "An ansible-lint output with the project and the expected load failure passes"
check_ansible_lint_output_case 0 "" "${ANSIBLE_LINT_PROJECT_ROOT_LINE}" "${ANSIBLE_LINT_EXPECTED_FAILURE_LINE}" "${ANSIBLE_LINT_EXPECTED_FAILURE_LINE}"

echo "An ansible-lint output with another load failure is reported"
check_ansible_lint_output_case 1 "could not load playbooks/main.yaml" "${ANSIBLE_LINT_PROJECT_ROOT_LINE}" "${ANSIBLE_LINT_EXPECTED_FAILURE_LINE}" "ERROR    Failed to load playbooks/main.yaml playbook due to failing syntax check."

echo "An ansible-lint output with another project root is reported"
check_ansible_lint_output_case 1 "did not take config/ansible as the project root" "INFO     Identified /tmp/lint as project root due .git directory."

echo "A missing ansible-lint output is reported"
check_ansible_lint_output_case 1 "it did not run"

# Arguments: the expected status, the exit status of the linters, whether the
# run opened a linter shell, then the lines of the output, or none for a
# missing file
get_lint_run_exit_status_case() {
  local EXPECTED_EXIT_STATUS="${1}"
  local LINTER_EXIT_STATUS="${2}"
  local IS_LINTER_SHELL="${3}"
  shift 3
  local EXIT_STATUS=0

  rm -f "${ANSIBLE_LINT_TEST_OUTPUT_FILE_PATH}"
  if [ "${#}" -gt 0 ]; then
    printf '%s\n' "$@" >"${ANSIBLE_LINT_TEST_OUTPUT_FILE_PATH}"
  fi
  get_lint_run_exit_status "${LINTER_EXIT_STATUS}" "${IS_LINTER_SHELL}" "${ANSIBLE_LINT_TEST_OUTPUT_FILE_PATH}" >"${OUTPUT_FILE_PATH}" 2>&1 || EXIT_STATUS="${?}"
  if [ "${EXIT_STATUS}" -ne "${EXPECTED_EXIT_STATUS}" ]; then
    echo "Expected the exit status ${EXPECTED_EXIT_STATUS}, got ${EXIT_STATUS}:" >&2
    cat "${OUTPUT_FILE_PATH}" >&2
    exit 1
  fi
}
ANSIBLE_LINT_OTHER_FAILURE_LINE="ERROR    Failed to load playbooks/main.yaml playbook due to failing syntax check."

echo "A run that passes with the expected ansible-lint output passes"
get_lint_run_exit_status_case 0 0 "false" "${ANSIBLE_LINT_PROJECT_ROOT_LINE}" "${ANSIBLE_LINT_EXPECTED_FAILURE_LINE}"

echo "A run that passes while ansible-lint read less fails"
get_lint_run_exit_status_case "${ERR_ANSIBLE_LINT_OUTPUT}" 0 "false" "${ANSIBLE_LINT_PROJECT_ROOT_LINE}" "${ANSIBLE_LINT_OTHER_FAILURE_LINE}"

echo "A run that the linters fail keeps their status"
get_lint_run_exit_status_case 2 2 "false" "${ANSIBLE_LINT_PROJECT_ROOT_LINE}" "${ANSIBLE_LINT_OTHER_FAILURE_LINE}"
get_lint_run_exit_status_case 2 2 "false" "${ANSIBLE_LINT_PROJECT_ROOT_LINE}"

echo "A linter shell, which leaves no ansible-lint output, keeps its status"
get_lint_run_exit_status_case 0 0 "true"
get_lint_run_exit_status_case 130 130 "true"

echo "All the lint script cases passed"
