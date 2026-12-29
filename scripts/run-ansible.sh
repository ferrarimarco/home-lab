#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

usage() {
  cat <<'EOF_USAGE'
Usage: scripts/run-ansible.sh [<command>]

Runs Ansible in a container that mounts config/ansible at /etc/ansible, and
config/nix/certificates read-only at /etc/home-lab-certificates, for the hosts
that verify the secrets store against its certificate. Run it from the root of
the checkout.

Without a command, runs a playbook against the inventory, after listing on the
standard error the uncommitted changes under config/ansible, docker/ansible,
and config/nix/certificates, which the run reads. The run mounts
config/openbao/seal-keys of the main checkout read-only, for the playbook that
delivers the seal keys of the secrets store to their node:
  ANSIBLE_PLAYBOOK_FILE_NAME
    Playbook under config/ansible/playbooks (default: main.yaml)
  ADDITIONAL_ANSIBLE_FLAGS
    Flags for ansible-playbook, such as "--check --diff", "--limit <host>",
    "--tags <tag>"

With a command (one quoted string), runs it in the container.

Vault files, with no command and no SSH agent:
  ANSIBLE_EDIT_VAULT_FILE=true
    Edit a vault file
  ANSIBLE_VIEW_VAULT_FILE=true
    Print a decrypted vault file
  ANSIBLE_LIST_VAULT_FILE_KEYS=true
    Print the names of the vault_* variables of a vault file, never their
    values
  ANSIBLE_VAULT_FILE_PATH
    Vault file, relative to config/ansible
    (default: inventory/group_vars/all/vault.yaml)

Molecule tests, with a Molecule command such as "molecule test":
  ANSIBLE_TEST_DISTRO
    Container image of the test instances (required)
  ANSIBLE_TEST_PLAYBOOK_NAME
    Playbook to test, without its extension (required)
  ANSIBLE_TEST_TAGS
    Value of --tags for a scoped run (default: all)

Container image:
  ANSIBLE_CONTAINER_IMAGE_ID
    Image to run instead of the one built here
  ANSIBLE_CONTAINER_IMAGE_SKIP_BUILD
    Set to true to skip the build
EOF_USAGE
}

case "${1:-}" in
-h | --help)
  usage
  exit 0
  ;;
esac

# Doesn't follow symlinks, but it's likely expected for most users
SCRIPT_BASENAME="$(basename "${0}")"
SCRIPT_DIRECTORY_PATH="$(dirname "${0}")"
CURRENT_WORKING_DIRECTORY="$(pwd)"

echo "This script (name: ${SCRIPT_BASENAME}, directory path: ${SCRIPT_DIRECTORY_PATH}) has been invoked with: ${0} $*"
echo "Current working directory: ${CURRENT_WORKING_DIRECTORY}"

# shellcheck source=/dev/null
. "${SCRIPT_DIRECTORY_PATH}/common.sh"

if [ "${ANSIBLE_LIST_VAULT_FILE_KEYS:-"false"}" = "true" ] && [ "${ANSIBLE_EDIT_VAULT_FILE:-"false"}" = "true" ]; then
  echo "ANSIBLE_LIST_VAULT_FILE_KEYS and ANSIBLE_EDIT_VAULT_FILE select two modes: set one of them" >&2
  exit "${ERR_ARGUMENT_EVAL}"
fi

# A Molecule command needs both test variables: the image of the test instances
# also selects the build target that holds Molecule, so without it the
# container has no molecule to run.
if [[ "${1:-}" == molecule* || -n "${ANSIBLE_TEST_DISTRO:-}" ]] && [[ -z "${ANSIBLE_TEST_DISTRO:-}" || -z "${ANSIBLE_TEST_PLAYBOOK_NAME:-}" ]]; then
  echo "A Molecule command needs ANSIBLE_TEST_DISTRO and ANSIBLE_TEST_PLAYBOOK_NAME: ${SCRIPT_BASENAME} --help describes them" >&2
  exit "${ERR_ARGUMENT_EVAL}"
fi

# A playbook run reads the working tree, the uncommitted changes of every
# session included: name them, so that an apply does not carry them unnoticed.
# The check is a notice, since the script cannot tell whose changes they are.
if [ -z "${1:-}" ] && [ -z "${ANSIBLE_TEST_DISTRO:-}" ] && [ "${ANSIBLE_EDIT_VAULT_FILE:-"false"}" != "true" ] && [ "${ANSIBLE_VIEW_VAULT_FILE:-"false"}" != "true" ] && [ "${ANSIBLE_LIST_VAULT_FILE_KEYS:-"false"}" != "true" ]; then
  ANSIBLE_UNCOMMITTED_CHANGES="$(git status --porcelain -- config/ansible docker/ansible config/nix/certificates)" || ANSIBLE_UNCOMMITTED_CHANGES=""
  if [ -n "${ANSIBLE_UNCOMMITTED_CHANGES}" ]; then
    echo "This run reads uncommitted changes. If another session made them, run from a worktree at the reviewed commit instead:" >&2
    echo "${ANSIBLE_UNCOMMITTED_CHANGES}" >&2
  fi
fi

# A vault edit changes the secret files
trap warn_about_secrets_without_backup EXIT

ANSIBLE_CONTAINER_IMAGE_CONTEXT_PATH="${CURRENT_WORKING_DIRECTORY}/docker/ansible"
echo "ANSIBLE_CONTAINER_IMAGE_CONTEXT_PATH: ${ANSIBLE_CONTAINER_IMAGE_CONTEXT_PATH}"

ANSIBLE_PIP_REQUIREMENTS_FILE_PATH="${ANSIBLE_CONTAINER_IMAGE_CONTEXT_PATH}/requirements.txt"
echo "ANSIBLE_PIP_REQUIREMENTS_FILE_PATH: ${ANSIBLE_PIP_REQUIREMENTS_FILE_PATH}"

ANSIBLE_DIRECTORY="${CURRENT_WORKING_DIRECTORY}/config/ansible"
echo "ANSIBLE_DIRECTORY: ${ANSIBLE_DIRECTORY}"

ANSIBLE_VAULT_ID="${ANSIBLE_VAULT_ID:-"home_lab_vault"}"
echo "ANSIBLE_VAULT_ID: ${ANSIBLE_VAULT_ID}"

ANSIBLE_VAULT_DECRYPT_MODE="${ANSIBLE_VAULT_DECRYPT_MODE:-"prompt"}"
echo "ANSIBLE_VAULT_DECRYPT_MODE: ${ANSIBLE_VAULT_DECRYPT_MODE}"

ANSIBLE_VAULT_PASSWORD_FILE_NAME="${ANSIBLE_VAULT_ID}_password_file"
echo "ANSIBLE_VAULT_PASSWORD_FILE_NAME: ${ANSIBLE_VAULT_PASSWORD_FILE_NAME}"

ANSIBLE_VAULT_PASSWORD_FILE_PATH="${ANSIBLE_DIRECTORY}/${ANSIBLE_VAULT_PASSWORD_FILE_NAME}"
echo "ANSIBLE_VAULT_PASSWORD_FILE_PATH: ${ANSIBLE_VAULT_PASSWORD_FILE_PATH}"

echo "Loading Ansible version from ${ANSIBLE_PIP_REQUIREMENTS_FILE_PATH}"
ANSIBLE_CONTAINER_IMAGE_TAG="$(grep <"${ANSIBLE_PIP_REQUIREMENTS_FILE_PATH}" "ansible" | awk -F '==' '{print $2}')"
echo "Ansible container image tag to run: ${ANSIBLE_CONTAINER_IMAGE_TAG}"
ANSIBLE_CONTAINER_IMAGE_SKIP_BUILD="${ANSIBLE_CONTAINER_IMAGE_SKIP_BUILD:-"false"}"
echo "Skip building the Ansible container image: ${ANSIBLE_CONTAINER_IMAGE_SKIP_BUILD}"
ANSIBLE_CONTAINER_IMAGE_BUILD_TARGET="${ANSIBLE_CONTAINER_IMAGE_BUILD_TARGET:-"ansible"}"
echo "Ansible container image build target: ${ANSIBLE_CONTAINER_IMAGE_BUILD_TARGET}"

if [ -n "${ANSIBLE_TEST_DISTRO:-}" ] && [ "${ANSIBLE_CONTAINER_IMAGE_BUILD_TARGET:-}" = "ansible" ]; then
  ANSIBLE_CONTAINER_IMAGE_BUILD_TARGET="molecule"
  echo "Set Ansible container image build target to ${ANSIBLE_CONTAINER_IMAGE_BUILD_TARGET}"
fi

# Every Molecule command works on the same instances and the same record of
# them, whatever the checkout, and a test starts by destroying the instances:
# the container that runs a command has a fixed name, so one runs at a time.
# The check on that name is not atomic, and the record of the checkout is
# written before the container starts: a lock that this script holds until it
# exits decides between two commands that start together, before the second
# builds or writes anything.
ANSIBLE_TEST_CONTAINER_NAME="home-lab-molecule"
ANSIBLE_TEST_MOLECULE_STATE_DIRECTORY="${XDG_CACHE_HOME:-"${HOME}/.cache"}/home-lab/molecule"
if [ -n "${ANSIBLE_TEST_DISTRO:-}" ]; then
  exit_if_container_is_running "${ANSIBLE_TEST_CONTAINER_NAME}" "Molecule run"
  mkdir -p "${ANSIBLE_TEST_MOLECULE_STATE_DIRECTORY}"
  ANSIBLE_TEST_MOLECULE_LOCK_FILE_PATH="${ANSIBLE_TEST_MOLECULE_STATE_DIRECTORY}/lock"
  exec 9>"${ANSIBLE_TEST_MOLECULE_LOCK_FILE_PATH}"
  if ! flock --nonblock 9; then
    echo "Another Molecule run is in progress (lock: ${ANSIBLE_TEST_MOLECULE_LOCK_FILE_PATH}). If another session started it, wait for it to finish and run this script again."
    exit "${ERR_CONTAINER_ALREADY_RUNNING}"
  fi
fi

# A build target other than the default carries its name as a tag suffix, so a
# test run and a playbook run never rebuild each other's image: a playbook run
# replaced the test image under a concurrent Molecule run, which then found no
# molecule binary (2026-10-22).
ANSIBLE_CONTAINER_IMAGE_DEFAULT_ID="ferrarimarco/ansible:${ANSIBLE_CONTAINER_IMAGE_TAG}"
if [ "${ANSIBLE_CONTAINER_IMAGE_BUILD_TARGET}" != "ansible" ]; then
  ANSIBLE_CONTAINER_IMAGE_DEFAULT_ID="${ANSIBLE_CONTAINER_IMAGE_DEFAULT_ID}-${ANSIBLE_CONTAINER_IMAGE_BUILD_TARGET}"
fi
ANSIBLE_CONTAINER_IMAGE_ID="${ANSIBLE_CONTAINER_IMAGE_ID:-"${ANSIBLE_CONTAINER_IMAGE_DEFAULT_ID}"}"
echo "Ansible container image id: ${ANSIBLE_CONTAINER_IMAGE_ID}"

if [ "${ANSIBLE_CONTAINER_IMAGE_SKIP_BUILD}" = "true" ]; then
  echo "Skip building the Ansible container image. Using the existing ${ANSIBLE_CONTAINER_IMAGE_ID} container image"
else
  echo "Building Ansible container image (${ANSIBLE_CONTAINER_IMAGE_ID}) from ${ANSIBLE_CONTAINER_IMAGE_CONTEXT_PATH}"
  docker build \
    --build-context=ansible-configuration="${ANSIBLE_DIRECTORY}" \
    --tag "${ANSIBLE_CONTAINER_IMAGE_ID}" \
    --target "${ANSIBLE_CONTAINER_IMAGE_BUILD_TARGET:-"ansible"}" \
    "${ANSIBLE_CONTAINER_IMAGE_CONTEXT_PATH}"
fi

COMMAND_TO_RUN="docker run"
# The key listing filters the output, which ansible-vault would hand to a
# pager on a terminal
if [ -t 0 ] && [ "${ANSIBLE_LIST_VAULT_FILE_KEYS:-"false"}" != "true" ]; then
  COMMAND_TO_RUN="${COMMAND_TO_RUN} -it"
fi

if [ -n "${ANSIBLE_TEST_DISTRO:-}" ]; then
  ANSIBLE_TEST_SCENARIO_DIRECTORY_PATH="config/ansible/molecule/default"
  ANSIBLE_TEST_PLAYBOOK_PATH="../../playbooks/${ANSIBLE_TEST_PLAYBOOK_NAME}.yaml"
  ANSIBLE_TEST_PLAYBOOK_FULL_PATH="${ANSIBLE_TEST_SCENARIO_DIRECTORY_PATH}/${ANSIBLE_TEST_PLAYBOOK_PATH}"
  if [ ! -f "${ANSIBLE_TEST_PLAYBOOK_FULL_PATH}" ]; then
    echo "The playbook file does not exist: ${ANSIBLE_TEST_PLAYBOOK_FULL_PATH}"
    exit "${ERR_ANSIBLE_TEST_MISSING_PLAYBOOK}"
  fi

  # The scenario directory can hold playbooks named after the playbook under
  # test, which replace the scenario's own for that playbook: a prepare
  # playbook, when it needs more on the instances than a fresh host has (the
  # playbooks a host got before it, a stand-in for a device); a converge
  # playbook, which imports it with the extra variables it requires; a verify
  # playbook.
  if [ -f "${ANSIBLE_TEST_SCENARIO_DIRECTORY_PATH}/converge-${ANSIBLE_TEST_PLAYBOOK_NAME}.yml" ]; then
    ANSIBLE_TEST_PLAYBOOK_PATH="converge-${ANSIBLE_TEST_PLAYBOOK_NAME}.yml"
  fi
  ANSIBLE_TEST_PREPARE_PLAYBOOK_NAME="prepare.yml"
  if [ -f "${ANSIBLE_TEST_SCENARIO_DIRECTORY_PATH}/prepare-${ANSIBLE_TEST_PLAYBOOK_NAME}.yml" ]; then
    ANSIBLE_TEST_PREPARE_PLAYBOOK_NAME="prepare-${ANSIBLE_TEST_PLAYBOOK_NAME}.yml"
  fi
  ANSIBLE_TEST_VERIFY_PLAYBOOK_NAME="verify.yml"
  if [ -f "${ANSIBLE_TEST_SCENARIO_DIRECTORY_PATH}/verify-${ANSIBLE_TEST_PLAYBOOK_NAME}.yml" ]; then
    ANSIBLE_TEST_VERIFY_PLAYBOOK_NAME="verify-${ANSIBLE_TEST_PLAYBOOK_NAME}.yml"
  fi
  echo "ANSIBLE_TEST_PLAYBOOK_PATH: ${ANSIBLE_TEST_PLAYBOOK_PATH}"
  echo "ANSIBLE_TEST_PREPARE_PLAYBOOK_NAME: ${ANSIBLE_TEST_PREPARE_PLAYBOOK_NAME}"
  echo "ANSIBLE_TEST_VERIFY_PLAYBOOK_NAME: ${ANSIBLE_TEST_VERIFY_PLAYBOOK_NAME}"

  # Molecule records what it did to the instances (created, prepared,
  # converged) in its ephemeral directory, which would end with this
  # container: on the host, an invocation continues from the previous one
  # (converge, then idempotence or login). Molecule prunes the directory, so
  # the path is fixed and holds nothing else.
  ANSIBLE_TEST_MOLECULE_EPHEMERAL_DIRECTORY="${ANSIBLE_TEST_MOLECULE_STATE_DIRECTORY}/ephemeral"
  echo "ANSIBLE_TEST_MOLECULE_EPHEMERAL_DIRECTORY: ${ANSIBLE_TEST_MOLECULE_EPHEMERAL_DIRECTORY}"
  mkdir -p "${ANSIBLE_TEST_MOLECULE_EPHEMERAL_DIRECTORY}"
  MOLECULE_EPHEMERAL_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH="/var/lib/molecule"

  # The instances have the same names whatever the checkout, and so does the
  # record: a file beside it holds the checkout that last used them, and a
  # command from another checkout would run this one's playbooks on that one's
  # instances. Only the commands that start by destroying them go through,
  # and the ones that leave none behind clear the file.
  ANSIBLE_TEST_MOLECULE_CHECKOUT_FILE_PATH="${ANSIBLE_TEST_MOLECULE_STATE_DIRECTORY}/checkout"
  ANSIBLE_TEST_COMMAND_DESTROYS_INSTANCES_FIRST="false"
  ANSIBLE_TEST_COMMAND_LEAVES_NO_INSTANCES="false"
  case "${1:-}" in
  "molecule destroy"*)
    ANSIBLE_TEST_COMMAND_DESTROYS_INSTANCES_FIRST="true"
    ANSIBLE_TEST_COMMAND_LEAVES_NO_INSTANCES="true"
    ;;
  "molecule test"*"--destroy"*)
    # A test told when to destroy may keep the instances
    ANSIBLE_TEST_COMMAND_DESTROYS_INSTANCES_FIRST="true"
    ;;
  "molecule test"*)
    ANSIBLE_TEST_COMMAND_DESTROYS_INSTANCES_FIRST="true"
    ANSIBLE_TEST_COMMAND_LEAVES_NO_INSTANCES="true"
    ;;
  esac
  if [ -f "${ANSIBLE_TEST_MOLECULE_CHECKOUT_FILE_PATH}" ]; then
    ANSIBLE_TEST_MOLECULE_CHECKOUT_PATH="$(cat "${ANSIBLE_TEST_MOLECULE_CHECKOUT_FILE_PATH}")"
    if [ "${ANSIBLE_TEST_MOLECULE_CHECKOUT_PATH}" != "${CURRENT_WORKING_DIRECTORY}" ] && [ "${ANSIBLE_TEST_COMMAND_DESTROYS_INSTANCES_FIRST}" != "true" ]; then
      echo "The Molecule instances were last used from ${ANSIBLE_TEST_MOLECULE_CHECKOUT_PATH}, not from ${CURRENT_WORKING_DIRECTORY}. Run \"molecule destroy\" or a full \"molecule test\" first, from either checkout."
      exit "${ERR_ANSIBLE_TEST_INSTANCES_OF_ANOTHER_CHECKOUT}"
    fi
  fi
  echo "${CURRENT_WORKING_DIRECTORY}" >"${ANSIBLE_TEST_MOLECULE_CHECKOUT_FILE_PATH}"

  COMMAND_TO_RUN="${COMMAND_TO_RUN} --name ${ANSIBLE_TEST_CONTAINER_NAME}"
  COMMAND_TO_RUN="${COMMAND_TO_RUN} --env ANSIBLE_TEST_DISTRO=${ANSIBLE_TEST_DISTRO}"
  COMMAND_TO_RUN="${COMMAND_TO_RUN} --env ANSIBLE_TEST_PLAYBOOK_PATH=${ANSIBLE_TEST_PLAYBOOK_PATH}"
  COMMAND_TO_RUN="${COMMAND_TO_RUN} --env ANSIBLE_TEST_PREPARE_PLAYBOOK_NAME=${ANSIBLE_TEST_PREPARE_PLAYBOOK_NAME}"
  COMMAND_TO_RUN="${COMMAND_TO_RUN} --env ANSIBLE_TEST_VERIFY_PLAYBOOK_NAME=${ANSIBLE_TEST_VERIFY_PLAYBOOK_NAME}"
  COMMAND_TO_RUN="${COMMAND_TO_RUN} --env MOLECULE_EPHEMERAL_DIRECTORY=${MOLECULE_EPHEMERAL_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH}"
  COMMAND_TO_RUN="${COMMAND_TO_RUN} -v ${ANSIBLE_TEST_MOLECULE_EPHEMERAL_DIRECTORY}:${MOLECULE_EPHEMERAL_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH}"
  if [ -n "${ANSIBLE_TEST_TAGS:-}" ]; then
    COMMAND_TO_RUN="${COMMAND_TO_RUN} --env ANSIBLE_TEST_TAGS=${ANSIBLE_TEST_TAGS}"
  fi

  COMMAND_TO_RUN="${COMMAND_TO_RUN} -v /var/run/docker.sock:/var/run/docker.sock"
else
  # The vault modes run ansible-vault only, which never opens an SSH
  # connection, so they do not need the agent socket.
  if [ "${ANSIBLE_EDIT_VAULT_FILE:-"false"}" != "true" ] && [ "${ANSIBLE_VIEW_VAULT_FILE:-"false"}" != "true" ] && [ "${ANSIBLE_LIST_VAULT_FILE_KEYS:-"false"}" != "true" ]; then
    SSH_AUTH_SOCKET_DESTINATION_PATH="/ssh-agent"
    COMMAND_TO_RUN="${COMMAND_TO_RUN} --env SSH_AUTH_SOCK=${SSH_AUTH_SOCKET_DESTINATION_PATH}"

    if [ -z "${SSH_AUTH_SOCK:-}" ]; then
      echo "SSH_AUTH_SOCK is not set. Ensure that the SSH agent is running, and that you added the private keys to connect to nodes to the agent."
      exit 1
    fi

    COMMAND_TO_RUN="${COMMAND_TO_RUN} -v ${SSH_AUTH_SOCK}:${SSH_AUTH_SOCKET_DESTINATION_PATH}"

    # The disks playbook delivers the seal keys of the secrets store to the
    # node that holds them. The recovery material is in the main checkout
    # alone, where a run from a Git worktree reads it too, and the container
    # gets its seal keys and no other part. A checkout without them mounts
    # nothing, and the playbook fails on a node that declares a key.
    if [ -z "${1:-}" ]; then
      ANSIBLE_MAIN_CHECKOUT_PATH="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
      ANSIBLE_SEAL_KEYS_DIRECTORY_PATH="${ANSIBLE_MAIN_CHECKOUT_PATH}${OPENBAO_RECOVERY_DIRECTORY_PATH#"${REPOSITORY_ROOT_PATH}"}/seal-keys"
      echo "ANSIBLE_SEAL_KEYS_DIRECTORY_PATH: ${ANSIBLE_SEAL_KEYS_DIRECTORY_PATH}"
      if [ -d "${ANSIBLE_SEAL_KEYS_DIRECTORY_PATH}" ]; then
        # The default of setup_disks_seal_keys_source_directory_path
        COMMAND_TO_RUN="${COMMAND_TO_RUN} -v ${ANSIBLE_SEAL_KEYS_DIRECTORY_PATH}:/etc/openbao-seal-keys:ro"
      fi
    fi
  fi

  if [ ! -f "${ANSIBLE_VAULT_PASSWORD_FILE_PATH}" ]; then
    echo "The Ansible vault password file does not exist: ${ANSIBLE_VAULT_PASSWORD_FILE_PATH}"
    exit "${ERR_ANSIBLE_MISSING_PASSWORD_FILE}"
  fi
fi

ANSIBLE_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH="/etc/ansible"

COMMAND_TO_RUN="${COMMAND_TO_RUN} --rm"
COMMAND_TO_RUN="${COMMAND_TO_RUN} -v ${ANSIBLE_DIRECTORY}:${ANSIBLE_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH}"
# The default of monitoring_backend_secrets_store_listener_certificate_source_file_path
# is in this directory
COMMAND_TO_RUN="${COMMAND_TO_RUN} -v ${CURRENT_WORKING_DIRECTORY}/config/nix/certificates:/etc/home-lab-certificates:ro"
COMMAND_TO_RUN="${COMMAND_TO_RUN} --workdir=${ANSIBLE_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH}"
COMMAND_TO_RUN="${COMMAND_TO_RUN} ${ANSIBLE_CONTAINER_IMAGE_ID}"

ANSIBLE_VAULT_PASSWORD_FILE_DESTINATION_PATH="${ANSIBLE_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH}/${ANSIBLE_VAULT_PASSWORD_FILE_NAME}"
echo "ANSIBLE_VAULT_PASSWORD_FILE_DESTINATION_PATH: ${ANSIBLE_VAULT_PASSWORD_FILE_DESTINATION_PATH}"
ANSIBLE_VAULT_FULL_ID="${ANSIBLE_VAULT_ID}@${ANSIBLE_VAULT_PASSWORD_FILE_DESTINATION_PATH}"
echo "ANSIBLE_VAULT_FULL_ID: ${ANSIBLE_VAULT_FULL_ID}"

if [ -n "${1:-}" ]; then
  COMMAND_TO_RUN="${COMMAND_TO_RUN} ${1}"
elif [ "${ANSIBLE_EDIT_VAULT_FILE:-"false"}" = "true" ]; then
  ANSIBLE_VAULT_FILE_PATH="${ANSIBLE_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH}/${ANSIBLE_VAULT_FILE_PATH:-"inventory/group_vars/all/vault.yaml"}"
  ANSIBLE_COMMAND_EDIT_VAULT_FILE="ansible-vault edit --vault-id ${ANSIBLE_VAULT_FULL_ID} ${ANSIBLE_VAULT_FILE_PATH}"
  COMMAND_TO_RUN="${COMMAND_TO_RUN} ${ANSIBLE_COMMAND_EDIT_VAULT_FILE}"
elif [ "${ANSIBLE_VIEW_VAULT_FILE:-"false"}" = "true" ] || [ "${ANSIBLE_LIST_VAULT_FILE_KEYS:-"false"}" = "true" ]; then
  ANSIBLE_VAULT_FILE_PATH="${ANSIBLE_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH}/${ANSIBLE_VAULT_FILE_PATH:-"inventory/group_vars/all/vault.yaml"}"
  ANSIBLE_COMMAND_VIEW_VAULT_FILE="ansible-vault view --vault-id ${ANSIBLE_VAULT_FULL_ID} ${ANSIBLE_VAULT_FILE_PATH}"
  COMMAND_TO_RUN="${COMMAND_TO_RUN} ${ANSIBLE_COMMAND_VIEW_VAULT_FILE}"
else
  ANSIBLE_PLAYBOOK_FILE_NAME="${ANSIBLE_PLAYBOOK_FILE_NAME:-"main.yaml"}"
  ANSIBLE_PLAYBOOK_PATH="${ANSIBLE_PLAYBOOK_PATH:-"${ANSIBLE_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH}/playbooks/${ANSIBLE_PLAYBOOK_FILE_NAME}"}"
  ANSIBLE_INVENTORY_PATH="${ANSIBLE_INVENTORY_PATH:-"${ANSIBLE_DIRECTORY_INSIDE_CONTAINER_MOUNT_PATH}/inventory/hosts.yml"}"
  echo "ANSIBLE_PLAYBOOK_PATH: ${ANSIBLE_PLAYBOOK_PATH}"
  echo "ANSIBLE_INVENTORY_PATH: ${ANSIBLE_INVENTORY_PATH}"

  DEFAULT_ANSIBLE_COMMAND_TO_RUN="ansible-playbook"
  DEFAULT_ANSIBLE_COMMAND_TO_RUN="${DEFAULT_ANSIBLE_COMMAND_TO_RUN} --inventory ${ANSIBLE_INVENTORY_PATH}"
  DEFAULT_ANSIBLE_COMMAND_TO_RUN="${DEFAULT_ANSIBLE_COMMAND_TO_RUN} --vault-id ${ANSIBLE_VAULT_FULL_ID}"

  # --ask-pass: ask for password to connect to hosts
  # --connection paramiko: use paramiko to connect to the host (useful to connect to hosts using SSH and authenticating with a password)
  # --check: enable check mode (dry-run)
  # --diff: enable diff mode
  # --limit "host1": only run against host1. host1 must be in the inventory
  # --list-tags: list the defined Ansible tags
  # --tags: run tagged tasks. Example: --tags='tag1,tag2'. To run untagged tasks: --tags untagged
  #   When running tasks related to specific stacks, you need to also run untagged tasks.
  #   Example: --tags='monitoring,monitoring-backend,monitoring-nut' --tags untagged
  if [ -n "${ADDITIONAL_ANSIBLE_FLAGS:-""}" ]; then
    DEFAULT_ANSIBLE_COMMAND_TO_RUN="${DEFAULT_ANSIBLE_COMMAND_TO_RUN} ${ADDITIONAL_ANSIBLE_FLAGS:-""}"
  fi

  DEFAULT_ANSIBLE_COMMAND_TO_RUN="${DEFAULT_ANSIBLE_COMMAND_TO_RUN} ${ANSIBLE_PLAYBOOK_PATH}"

  COMMAND_TO_RUN="${COMMAND_TO_RUN} ${DEFAULT_ANSIBLE_COMMAND_TO_RUN}"
fi

echo "Running command: ${COMMAND_TO_RUN}"
COMMAND_RETURN_CODE=0
if [ -z "${1:-}" ] && [ "${ANSIBLE_LIST_VAULT_FILE_KEYS:-"false"}" = "true" ]; then
  # Every vaulted variable has the vault prefix. A line of a multi-line value
  # can start with it too, so a name counts only with the colon that ends a
  # key: only the names leave this script
  eval "${COMMAND_TO_RUN}" | sed -n 's/^\(vault[a-zA-Z_0-9-]*\):.*/\1/p' || COMMAND_RETURN_CODE=$?
else
  eval "${COMMAND_TO_RUN}" || COMMAND_RETURN_CODE=$?
fi

if [ "${ANSIBLE_TEST_COMMAND_LEAVES_NO_INSTANCES:-"false"}" = "true" ] && [ "${COMMAND_RETURN_CODE}" -eq 0 ]; then
  rm -f -- "${ANSIBLE_TEST_MOLECULE_CHECKOUT_FILE_PATH}"
fi

exit "${COMMAND_RETURN_CODE}"
