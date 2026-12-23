#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# shellcheck disable=SC1091,SC1094
. ./scripts/common.sh

usage() {
  cat <<EOF_USAGE
Usage: scripts/format.sh [<path>...]

Formats the given paths in place, or the whole checkout when none is given.
Run it from the root of the checkout. The formatters come from the container
image that scripts/lint.sh and the Lint CI workflow run, except nix fmt, the
formatter of the flake in config/nix, which runs on the host.

A directory goes through every formatter, each of which takes the files it
handles. A file goes through the formatters of its extension, and a file with
another extension is named and skipped.

Formatters, in the order of the run:
  textlint --fix: *.md, *.txt
    Skipped when the paths hold no file that it handles
  markdownlint --fix: *.md
    With config/lint/.markdown-lint.yaml, outside docs/ and
    super-linter-output/
  prettier --write: *.md, *.json, *.js, *.mjs, *.cjs, *.yaml, *.yml, *.html,
    *.css
    Outside docs/ and super-linter-output/
  shfmt --write: *.sh, *.bash
  terraform fmt -recursive: *.tf, *.tfvars
  nix fmt: *.nix
    For a directory, only when it holds config/nix or lies in it

Fixers that no formatter above covers, which
LINTER_CONTAINER_FIX_MODE=true scripts/lint.sh applies:
  ${FORMAT_SCRIPT_DELEGATED_FIXERS[*]}

Container image:
  LINTER_CONTAINER_IMAGE_VERSION
    Version of the image (default: the one that the Lint workflow pins)

Exit status:
  0: every formatter that ran succeeded
  Any other: the exit status of the first formatter that fails, which ends
    the run. markdownlint is the exception: when it fails, the run goes on
    and markdownlint runs again at the end, for the verdict on what Prettier
    did not fix
EOF_USAGE
}

case "${1:-}" in
-h | --help)
  usage
  exit 0
  ;;
esac

if [ "$#" -gt 0 ]; then
  PATHS_TO_FORMAT=("$@")
else
  PATHS_TO_FORMAT=(.)
fi

LINTER_CONTAINER_IMAGE="$(get_super_linter_container_image)"

echo "Running formatter container image: ${LINTER_CONTAINER_IMAGE}"

MARKDOWNLINT_TARGETS=()
NIX_TARGETS=()
PRETTIER_TARGETS=()
SHFMT_TARGETS=()
TERRAFORM_TARGETS=()
TEXTLINT_TARGETS=()

for PATH_TO_FORMAT in "${PATHS_TO_FORMAT[@]}"; do
  if [ -d "${PATH_TO_FORMAT}" ]; then
    MARKDOWNLINT_TARGETS+=("${PATH_TO_FORMAT}")
    PRETTIER_TARGETS+=("${PATH_TO_FORMAT}")
    SHFMT_TARGETS+=("${PATH_TO_FORMAT}")
    TERRAFORM_TARGETS+=("${PATH_TO_FORMAT}")
    TEXTLINT_TARGETS+=("${PATH_TO_FORMAT}")
    # The formatter of the flake refuses a path outside the flake, so a
    # directory that holds the flake stands for the flake, and a directory
    # elsewhere has no Nix file to format.
    DIRECTORY_TO_FORMAT="$(realpath "${PATH_TO_FORMAT}")"
    if [[ "${DIRECTORY_TO_FORMAT}/" == "${NIX_CONFIG_DIR_PATH}/"* ]]; then
      NIX_TARGETS+=("${DIRECTORY_TO_FORMAT}")
    elif [[ "${NIX_CONFIG_DIR_PATH}/" == "${DIRECTORY_TO_FORMAT}/"* ]]; then
      NIX_TARGETS+=("${NIX_CONFIG_DIR_PATH}")
    fi
  else
    case "${PATH_TO_FORMAT}" in
    *.md)
      MARKDOWNLINT_TARGETS+=("${PATH_TO_FORMAT}")
      PRETTIER_TARGETS+=("${PATH_TO_FORMAT}")
      TEXTLINT_TARGETS+=("${PATH_TO_FORMAT}")
      ;;
    *.txt)
      TEXTLINT_TARGETS+=("${PATH_TO_FORMAT}")
      ;;
    *.sh | *.bash)
      SHFMT_TARGETS+=("${PATH_TO_FORMAT}")
      ;;
    *.tf | *.tfvars)
      TERRAFORM_TARGETS+=("${PATH_TO_FORMAT}")
      ;;
    *.nix)
      NIX_TARGETS+=("$(realpath "${PATH_TO_FORMAT}")")
      ;;
    *.json | *.js | *.mjs | *.cjs | *.yaml | *.yml | *.html | *.css)
      PRETTIER_TARGETS+=("${PATH_TO_FORMAT}")
      ;;
    *)
      echo "Warning: no formatter configured for ${PATH_TO_FORMAT}. Skipping it."
      ;;
    esac
  fi
done

run_formatter() {
  local FORMATTER_COMMAND="${1}"
  echo "Running: ${FORMATTER_COMMAND}"
  docker run \
    --entrypoint /bin/bash \
    --rm \
    --volume "$(pwd)":/tmp/lint \
    --workdir /tmp/lint \
    "${LINTER_CONTAINER_IMAGE}" \
    -c "${FORMATTER_COMMAND}"
}

quote_paths() {
  printf '%q ' "$@"
}

# Run the formatters that change the contents of text files before Prettier, so
# that Prettier formats their results. Otherwise, a fix that changes the length
# of a line leaves the file with formatting issues.

if [ "${#TEXTLINT_TARGETS[@]}" -gt 0 ]; then
  # textlint fails when none of its targets holds a file with one of the
  # extensions it handles, as a directory of YAML files or scripts does. When
  # the search itself fails (a Markdown or text file that does not exist, a
  # directory it cannot read), textlint runs and its error ends the run.
  if ! TEXTLINT_FIRST_FILE="$(find "${TEXTLINT_TARGETS[@]}" -type f -regextype posix-extended -regex '.*\.(txt|text|md|markdown|mdown|mkdn|mkd|mdwn|mkdown|ron)' -print -quit)" || [ -n "${TEXTLINT_FIRST_FILE}" ]; then
    run_formatter "textlint --config /action/lib/.automation/.textlintrc --fix $(quote_paths "${TEXTLINT_TARGETS[@]}")"
  else
    echo "Skipping textlint: no file it handles in ${TEXTLINT_TARGETS[*]}"
  fi
fi

MARKDOWNLINT_EXIT_CODE=0
if [ "${#MARKDOWNLINT_TARGETS[@]}" -gt 0 ]; then
  # markdownlint fails when issues that --fix cannot resolve remain, but some
  # of those (e.g. table pipe alignment, MD060) are fixed by Prettier, which
  # runs later. Don't stop here: remember the failure and re-run markdownlint
  # after the other formatters for the authoritative verdict.
  run_formatter "markdownlint --config config/lint/.markdown-lint.yaml --fix --ignore docs --ignore super-linter-output $(quote_paths "${MARKDOWNLINT_TARGETS[@]}")" || MARKDOWNLINT_EXIT_CODE="$?"
fi

if [ "${#PRETTIER_TARGETS[@]}" -gt 0 ]; then
  # Exclude the generated docs site output and the super-linter output
  # directory, matching the FILTER_REGEX_EXCLUDE and gitignore setup that
  # super-linter runs with.
  run_formatter "prettier --write $(quote_paths "${PRETTIER_TARGETS[@]}") '!docs/**' '!super-linter-output/**'"
fi

if [ "${#SHFMT_TARGETS[@]}" -gt 0 ]; then
  run_formatter "shfmt --write $(quote_paths "${SHFMT_TARGETS[@]}")"
fi

if [ "${#TERRAFORM_TARGETS[@]}" -gt 0 ]; then
  run_formatter "terraform fmt -recursive $(quote_paths "${TERRAFORM_TARGETS[@]}")"
fi

if [ "${#NIX_TARGETS[@]}" -gt 0 ]; then
  # Nix resolves the formatter from the flake of the working directory.
  echo "Running: nix fmt -- ${NIX_TARGETS[*]}"
  (cd "${NIX_CONFIG_DIR_PATH}" && nix fmt -- "${NIX_TARGETS[@]}")
fi

echo "The following super-linter fixers are not covered by this script: ${FORMAT_SCRIPT_DELEGATED_FIXERS[*]}"
echo "Run LINTER_CONTAINER_FIX_MODE=true scripts/lint.sh to apply them."

if [ "${MARKDOWNLINT_EXIT_CODE}" -ne 0 ]; then
  # Prettier may have resolved what markdownlint could not fix (e.g. table
  # alignment). Re-run markdownlint for the authoritative verdict: a failure
  # here means issues that need manual fixes remain, and errexit propagates
  # it as this script's exit status.
  echo "markdownlint reported issues before Prettier ran. Re-running markdownlint to verify whether they remain."
  run_formatter "markdownlint --config config/lint/.markdown-lint.yaml --fix --ignore docs --ignore super-linter-output $(quote_paths "${MARKDOWNLINT_TARGETS[@]}")"
fi
