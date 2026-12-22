#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# Checks what scripts/lint.sh does before the linter starts, in a fixture
# checkout where Docker is a stand-in. The results of an earlier run: a run
# that stops before the linter starts leaves none behind, even when only the
# container can remove them, and a run that another run refuses, or a linter
# shell, leaves them where they are. The files that the linters do not read: a
# run names the new ones, staged or not, renamed ones included, and no changed
# one. The entries of the files that leave findings out: a run stops on one
# that names a missing file, unless Git ignores that file or the entry is a
# pattern.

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

# The run stops here, before the linter container starts
printf '#!/usr/bin/env sh\necho "The documentation shape check failed (stand-in)"\nexit 1\n' >"${CHECKOUT_PATH}/test/scripts/docs-shape-test.sh"

# Answers the query for the running container, removes the results as the
# container does (as root, whatever their permissions), and fails any other call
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

echo "All the lint script cases passed"
