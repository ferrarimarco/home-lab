#!/usr/bin/env sh

# Render the Telegram message template of the monitoring backend for every
# case under test/alertmanager-templates and compare each result with its
# expected text, with the Alertmanager release the backend runs, read from the
# single pin the dependency updates helper Dockerfile holds.

set -o errexit
set -o nounset

SCRIPT_BASENAME="$(basename "${0}")"
SCRIPT_DIRECTORY_PATH="$(dirname "${0}")"
SCRIPT_FULL_DIRECTORY_PATH="$(readlink -f "${SCRIPT_DIRECTORY_PATH}")"

echo "This script (name: ${SCRIPT_BASENAME}, directory path: ${SCRIPT_DIRECTORY_PATH}, full directory path: ${SCRIPT_FULL_DIRECTORY_PATH}) has been invoked with: ${0} $*"

REPOSITORY_ROOT_PATH="$(readlink -f "${SCRIPT_FULL_DIRECTORY_PATH}/../..")"
echo "Repository root path: ${REPOSITORY_ROOT_PATH}"

DEPENDENCY_UPDATES_HELPER_DOCKERFILE_PATH="${REPOSITORY_ROOT_PATH}/config/ansible/files/dependency-updates-helper/Dockerfile"
TEMPLATE_FILE_PATH="config/ansible/roles/ferrarimarco_home_lab_node/files/config/monitoring-backend/alertmanager-telegram.tmpl"
CASES_DIRECTORY_PATH="test/alertmanager-templates"
# The receiver names this template in its message setting
MESSAGE_TEMPLATE_TEXT='{{ template "telegram.home_lab.message" . }}'
# The alerts of the cases start on a summer day, when this zone is one hour
# ahead of the UTC times the cases hold: the expected texts prove the conversion
CASES_TIME_ZONE="Europe/London"
# Set to true to write the renderings as the expected texts, after a change to
# the template or to a case: review them with git diff before committing
UPDATE_EXPECTED_FILES="${UPDATE_EXPECTED_FILES:-false}"

# The Ansible role reads the same FROM line (image reference in the second
# field, stage name in the fourth) to render the compose files.
ALERTMANAGER_CONTAINER_IMAGE_ID="$(awk '$1 == "FROM" && $4 == "alertmanager" { print $2 }' "${DEPENDENCY_UPDATES_HELPER_DOCKERFILE_PATH}")"
if [ -z "${ALERTMANAGER_CONTAINER_IMAGE_ID}" ]; then
  echo "Cannot find the alertmanager stage in ${DEPENDENCY_UPDATES_HELPER_DOCKERFILE_PATH}" >&2
  exit 1
fi
echo "Alertmanager container image: ${ALERTMANAGER_CONTAINER_IMAGE_ID}"

cd "${REPOSITORY_ROOT_PATH}"

CONTAINER_WORKSPACE_PATH="/workspace"

RENDERED_WORK_PATH="$(mktemp -d)"
# shellcheck disable=SC2064 # Once the path is set, we don't expect it to change
trap "rm -fr '${RENDERED_WORK_PATH}'" EXIT

# The message is rendered as HTML, the parse mode of the Telegram receiver.
render_message() {
  docker run \
    --entrypoint amtool \
    --env "TZ=${CASES_TIME_ZONE}" \
    --rm \
    --volume "${REPOSITORY_ROOT_PATH}:${CONTAINER_WORKSPACE_PATH}:ro" \
    --workdir "${CONTAINER_WORKSPACE_PATH}" \
    "${ALERTMANAGER_CONTAINER_IMAGE_ID}" \
    template render \
    --template.glob="${TEMPLATE_FILE_PATH}" \
    --template.text="${MESSAGE_TEMPLATE_TEXT}" \
    --template.type=html \
    --template.data="${1}"
}

FAILED_CASES=""
for CASE_DATA_FILE_PATH in "${CASES_DIRECTORY_PATH}"/*.json; do
  CASE_NAME="$(basename "${CASE_DATA_FILE_PATH}" .json)"
  EXPECTED_FILE_PATH="${CASES_DIRECTORY_PATH}/${CASE_NAME}.expected"
  RENDERED_FILE_PATH="${RENDERED_WORK_PATH}/${CASE_NAME}"
  echo "Rendering the case: ${CASE_NAME}"
  if ! render_message "${CASE_DATA_FILE_PATH}" >"${RENDERED_FILE_PATH}"; then
    echo "Cannot render ${CASE_DATA_FILE_PATH}" >&2
    FAILED_CASES="${FAILED_CASES} ${CASE_NAME}"
  elif [ "${UPDATE_EXPECTED_FILES}" = "true" ]; then
    cp "${RENDERED_FILE_PATH}" "${EXPECTED_FILE_PATH}"
  elif ! cmp -s "${EXPECTED_FILE_PATH}" "${RENDERED_FILE_PATH}"; then
    echo "The rendering of ${CASE_DATA_FILE_PATH} differs from ${EXPECTED_FILE_PATH}:" >&2
    diff -u "${EXPECTED_FILE_PATH}" "${RENDERED_FILE_PATH}" >&2 || true
    FAILED_CASES="${FAILED_CASES} ${CASE_NAME}"
  fi
done

if [ -n "${FAILED_CASES}" ]; then
  echo "Failed cases:${FAILED_CASES}" >&2
  exit 1
fi
if [ "${UPDATE_EXPECTED_FILES}" = "true" ]; then
  echo "Wrote the expected text of every case"
else
  echo "Every case renders its expected text"
fi
