#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# Checks what scripts/lint.sh does to the results of an earlier run, in a
# fixture checkout where Docker is a stand-in: a run that stops before the
# linter starts leaves none behind, and a run that another run refuses leaves
# them to that run.

SCRIPT_FULL_DIRECTORY_PATH="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
REPOSITORY_ROOT_PATH="$(readlink -f "${SCRIPT_FULL_DIRECTORY_PATH}/../..")"

TEST_DIRECTORY_PATH="$(mktemp --directory)"
clean_up() {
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

# Answers the query for the running container, and fails any other call
cat >"${STAND_INS_PATH}/docker" <<'EOF'
#!/usr/bin/env sh
if [ "${1}" = "ps" ]; then
  echo "${TEST_RUNNING_CONTAINER_ID:-}"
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

# Arguments: the expected exit status, then the container that docker reports
run_lint() {
  local EXPECTED_EXIT_STATUS="${1}"
  local RUNNING_CONTAINER_ID="${2}"
  local EXIT_STATUS=0

  write_earlier_results
  (cd "${CHECKOUT_PATH}" && PATH="${STAND_INS_PATH}:${PATH}" TEST_RUNNING_CONTAINER_ID="${RUNNING_CONTAINER_ID}" scripts/lint.sh) >"${OUTPUT_FILE_PATH}" 2>&1 || EXIT_STATUS="${?}"
  if [ "${EXIT_STATUS}" -ne "${EXPECTED_EXIT_STATUS}" ]; then
    echo "Expected the exit status ${EXPECTED_EXIT_STATUS}, got ${EXIT_STATUS}:" >&2
    cat "${OUTPUT_FILE_PATH}" >&2
    exit 1
  fi
}

echo "A run that stops before the linter starts leaves no earlier results"
run_lint 1 ""
for RESULT_PATH in super-linter.log super-linter-output; do
  if [ -e "${CHECKOUT_PATH}/${RESULT_PATH}" ]; then
    echo "The results of the earlier run are still there: ${RESULT_PATH}" >&2
    exit 1
  fi
done

echo "A run that another run refuses leaves that run's results alone"
run_lint "${ERR_CONTAINER_ALREADY_RUNNING}" "0123456789ab"
for RESULT_PATH in super-linter.log super-linter-output/super-linter-summary.md; do
  if [ ! -e "${CHECKOUT_PATH}/${RESULT_PATH}" ]; then
    echo "The refused run removed the results of the run in progress: ${RESULT_PATH}" >&2
    exit 1
  fi
done

echo "All the lint script cases passed"
