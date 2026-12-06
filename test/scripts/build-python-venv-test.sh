#!/usr/bin/env sh

set -o errexit
set -o nounset

SCRIPT_BASENAME="$(basename "${0}")"
SCRIPT_DIRECTORY_PATH="$(dirname "${0}")"
SCRIPT_FULL_DIRECTORY_PATH="$(readlink -f "${SCRIPT_DIRECTORY_PATH}")"

echo "This script (name: ${SCRIPT_BASENAME}, directory path: ${SCRIPT_DIRECTORY_PATH}, full directory path: ${SCRIPT_FULL_DIRECTORY_PATH}) has been invoked with: ${0} $*"

TEST_DIRECTORY_PATH="$(mktemp -d)"
# shellcheck disable=SC2064 # Once the path is set, we don't expect it to change
trap "rm -fr '${TEST_DIRECTORY_PATH}'" EXIT

PYTHON_VENV_PATH="${TEST_DIRECTORY_PATH}/venv"
echo "PYTHON_VENV_PATH: ${PYTHON_VENV_PATH}"

# A home of its own, so that a pip cache the script writes is found below,
# and none of the caller's cache settings, which would keep pip from writing
# one whatever the script does
export HOME="${TEST_DIRECTORY_PATH}/home"
export XDG_CACHE_HOME="${HOME}/.cache"
unset PIP_NO_CACHE_DIR PIP_CACHE_DIR
mkdir "${HOME}"

SCRIPT_TO_TEST_PATH="${SCRIPT_FULL_DIRECTORY_PATH}/../../config/ansible/files/scripts/build-python-venv.sh"
SCRIPT_TO_TEST_PATH="$(readlink -f "${SCRIPT_TO_TEST_PATH}")"
echo "Script to test: ${SCRIPT_TO_TEST_PATH}"

# Optionally pass the pip requirements file to test as the first argument.
# Defaults to the monitoring-ont requirements file.
PIP_REQUIREMENTS_FILE_PATH_TO_TEST="${1:-"${SCRIPT_FULL_DIRECTORY_PATH}/../../config/ansible/roles/ferrarimarco_home_lab_node/files/config/monitoring-ont/requirements.txt"}"
PIP_REQUIREMENTS_FILE_PATH_TO_TEST="$(readlink -f "${PIP_REQUIREMENTS_FILE_PATH_TO_TEST}")"
echo "Pip requirements file path: ${PIP_REQUIREMENTS_FILE_PATH_TO_TEST}"

"${SCRIPT_TO_TEST_PATH}" \
  "${PYTHON_VENV_PATH}" \
  "${PIP_REQUIREMENTS_FILE_PATH_TO_TEST}"

echo "Running the script a second time to check if it doesn't rebuild the environment as expected"

"${SCRIPT_TO_TEST_PATH}" \
  "${PYTHON_VENV_PATH}" \
  "${PIP_REQUIREMENTS_FILE_PATH_TO_TEST}"

if [ -e "${XDG_CACHE_HOME}/pip" ]; then
  echo "The script wrote a pip cache: ${XDG_CACHE_HOME}/pip" >&2
  exit 1
fi
echo "The script wrote no pip cache"
