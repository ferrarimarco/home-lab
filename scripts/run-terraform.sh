#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# shellcheck source=/dev/null
. "./scripts/common.sh"

declare -a TERRAFORM_SERVICES
readarray -t TERRAFORM_SERVICES < <(find "${TERRAFORM_DIR_PATH}" -maxdepth 1 -name '[0-9]*' -type d | LC_ALL=C sort 2>&1)

usage() {
  cat <<EOF_USAGE
Usage: scripts/run-terraform.sh [output <service> [<output name>]]

Without arguments, runs terraform init and terraform apply for each service
of config/terraform, in the order of their names. Run it from the root of
the main checkout, inside the operations Nix shell, which provides terraform.

Services:
$(printf '  %s\n' "${TERRAFORM_SERVICES[@]##*/}")

Modes:
  output <service> [<output name>]
    Print the outputs of a service, or one of them, as JSON, without an
    init or an apply

Files of the main checkout, which Git ignores and a Git worktree lacks:
  config/terraform/environments/backend/local/<service>/
    The state and the Terraform data directory of the service
  config/terraform/environments/*-secrets.tfvars*
    Secret variables. Without proxmox-root-secrets.tfvars, the run skips
    the services that need the root credentials

When a run without arguments exits in a checkout that lists backup
destinations, the report of a failing scripts/backup-secrets.sh status goes
to the standard error. It does not change the exit status.

Exit status:
  ${ERR_ARGUMENT_EVAL}: a mode that is not one, or an output mode without a service or with
    one that does not exist
  ${ERR_GIT_WORKTREE}: the checkout is a Git worktree
  Any other: the exit status of the first terraform command that fails,
    which ends the run, or 0
EOF_USAGE
}

# Any other argument would start an apply
case "${1:-}" in
-h | --help)
  usage
  exit 0
  ;;
"" | output) ;;
*)
  echo "Not a mode: ${1}" >&2
  usage >&2
  exit "${ERR_ARGUMENT_EVAL}"
  ;;
esac

# The state of each service and the secret variable files are in the main
# checkout, and Git ignores them: a Git worktree, which has a .git file and not
# a directory, has none, so a run there would start from an empty state.
if [[ ! -d "${REPOSITORY_ROOT_PATH}/.git" ]]; then
  echo "Run from the main checkout: ${REPOSITORY_ROOT_PATH} is a Git worktree, which holds neither the Terraform state nor the secret variable files." >&2
  exit "${ERR_GIT_WORKTREE}"
fi

# An apply changes the state, which is one of the secret files. The output mode
# changes nothing, and its callers read what it prints.
if [[ "${1:-}" != "output" ]]; then
  trap warn_about_secrets_without_backup EXIT
fi

declare -a TERRAFORM_COMMAND
declare -a TERRAFORM_INIT_COMMAND

mkdir --parents "${TERRAFORM_LOCAL_BACKEND_CONFIG_DIR_PATH}"
for tf_service in "${TERRAFORM_SERVICES[@]}"; do
  tf_service_name="$(basename "${tf_service}")"

  TERRAFORM_COMMAND=(
    terraform
    -chdir="${tf_service}"
  )

  TERRAFORM_SERVICE_LOCAL_BACKEND_DIRECTORY_PATH="${TERRAFORM_LOCAL_BACKEND_DIRECTORY_PATH}/${tf_service_name}"
  mkdir --parents "${TERRAFORM_SERVICE_LOCAL_BACKEND_DIRECTORY_PATH}"

  TERRAFORM_LOCAL_BACKEND_STATE_FILE_PATH="${TERRAFORM_SERVICE_LOCAL_BACKEND_DIRECTORY_PATH}/terraform.tfstate"
  export TF_DATA_DIR="${TERRAFORM_SERVICE_LOCAL_BACKEND_DIRECTORY_PATH}/.terraform"

  TERRAFORM_INIT_COMMAND=(
    "${TERRAFORM_COMMAND[@]}"
    init
  )

  TERRAFORM_APPLY_COMMAND=(
    "${TERRAFORM_COMMAND[@]}"
    apply
  )

  TERRAFORM_OUTPUT_COMMAND=(
    "${TERRAFORM_COMMAND[@]}"
    output
    -json
  )

  # Don't emit any output before having the chance of checking if we need to emit JSON output
  if [[ "${1:-}" == "output" ]]; then
    if [[ "${2:-}" == "${tf_service_name}" ]]; then
      if [[ -n "${3:-}" ]]; then
        TERRAFORM_OUTPUT_COMMAND+=(
          "${3}"
        )
      fi
      "${TERRAFORM_OUTPUT_COMMAND[@]}"
      exit 0
    else
      continue
    fi
  fi

  break_line
  echo "Running ${tf_service_name} Terraform service"

  if [[ "${tf_service_name}" == "000-initialization" ]] &&
    [[ ! -f "${TERRAFORM_LOCAL_BACKEND_STATE_FILE_PATH}" ]]; then
    echo "Initializing local backend on the first run: ${TERRAFORM_INIT_COMMAND[*]}"
    "${TERRAFORM_INIT_COMMAND[@]}"
    "${TERRAFORM_APPLY_COMMAND[@]}"
  fi

  TERRAFORM_FIRST_INIT_DATA_DIR_PATH="${tf_service}/.terraform"
  if [[ -e "${TERRAFORM_FIRST_INIT_DATA_DIR_PATH}" ]]; then
    # Move the terraform data dir to the local backend directory so we can make
    # terraform service fully environment-agnostic
    mv -v "${TERRAFORM_FIRST_INIT_DATA_DIR_PATH}" "${TERRAFORM_SERVICE_LOCAL_BACKEND_DIRECTORY_PATH}/"
  fi

  TERRAFORM_LOCAL_BACKEND_CONFIGURATION_PATH="${TERRAFORM_LOCAL_BACKEND_CONFIG_DIR_PATH}/${tf_service_name}.local.tfbackend"
  # Run the command again and migrate state after configuring the final local backend path
  TERRAFORM_INIT_COMMAND+=(
    -backend-config="${TERRAFORM_LOCAL_BACKEND_CONFIGURATION_PATH}"
    -migrate-state
    -force-copy
  )
  "${TERRAFORM_INIT_COMMAND[@]}"

  case "${tf_service_name}" in
  "000-initialization")
    "${TERRAFORM_APPLY_COMMAND[@]}" \
      -var-file="${TERRAFORM_ENVIRONMENTS_DIR_PATH}/proxmox.tfvars"
    ;;
  "200-proxmox-iac-automation-init" | "220-proxmox-workloads")
    # Both services need the root credentials: 200 provisions the IaC
    # automation principals, and 220's container bind mounts are only allowed
    # for root@pam with password authentication (API tokens get an HTTP 403).
    # 220 does not load the generated API token secrets at all: it and the
    # root credentials file define the same variable, and Terraform takes the
    # last definition of a variable, so the tokens would be superseded anyway.
    TERRAFORM_ROOT_CREDENTIALS_FILE_PATH="${TERRAFORM_ENVIRONMENTS_DIR_PATH}/proxmox-root-secrets.tfvars"
    if [[ ! -f "${TERRAFORM_ROOT_CREDENTIALS_FILE_PATH}" ]]; then
      echo "Skip ${tf_service} because root credentials file (${TERRAFORM_ROOT_CREDENTIALS_FILE_PATH}) is not available"
      continue
    fi
    "${TERRAFORM_APPLY_COMMAND[@]}" \
      -var-file="${TERRAFORM_ENVIRONMENTS_DIR_PATH}/proxmox.tfvars" \
      -var-file="${TERRAFORM_ROOT_CREDENTIALS_FILE_PATH}"
    ;;
  "210-proxmox-storage")
    "${TERRAFORM_APPLY_COMMAND[@]}" \
      -var-file="${TERRAFORM_ENVIRONMENTS_DIR_PATH}/proxmox.tfvars" \
      -var-file="${TERRAFORM_ENVIRONMENTS_DIR_PATH}/proxmox-secrets.tfvars.json"
    ;;
  *)
    "${TERRAFORM_APPLY_COMMAND[@]}"
    ;;
  esac
done

# The output mode exits at the service it names
if [[ "${1:-}" == "output" ]]; then
  echo "The output mode needs the name of a service, one of: ${TERRAFORM_SERVICES[*]##*/}" >&2
  exit "${ERR_ARGUMENT_EVAL}"
fi
