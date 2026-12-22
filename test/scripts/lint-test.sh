#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# Checks what scripts/lint.sh does to the results of an earlier run, in a
# fixture checkout where Docker is a stand-in: a run that stops before the
# linter starts leaves none behind, even when only the container can remove
# them, and a run that another run refuses, or a linter shell, leaves them
# where they are.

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

echo "All the lint script cases passed"
