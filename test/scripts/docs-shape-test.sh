#!/usr/bin/env sh

# Check the shape that the documentation guide prescribes for the documentation
# sources, and print the word change of each changed source against the last
# commit, which a commit proposal for a documentation change states.

set -o errexit
set -o nounset

SCRIPT_BASENAME="$(basename "${0}")"
SCRIPT_DIRECTORY_PATH="$(dirname "${0}")"
SCRIPT_FULL_DIRECTORY_PATH="$(readlink -f "${SCRIPT_DIRECTORY_PATH}")"

echo "This script (name: ${SCRIPT_BASENAME}, directory path: ${SCRIPT_DIRECTORY_PATH}, full directory path: ${SCRIPT_FULL_DIRECTORY_PATH}) has been invoked with: ${0} $*"

REPOSITORY_ROOT_PATH="$(readlink -f "${SCRIPT_FULL_DIRECTORY_PATH}/../..")"
echo "Repository root path: ${REPOSITORY_ROOT_PATH}"

DOCS_SOURCES_PATH="websites-src/home-lab-docs"
SPECIFICATIONS_PATH="${DOCS_SOURCES_PATH}/architecture"
TODO_LIST_PATH="${SPECIFICATIONS_PATH}/README.md"
TODO_ITEM_MAX_LINES=10

usage() {
  echo "Usage: ${SCRIPT_BASENAME} [status-tables] [todo-items] [word-count]"
  echo "Runs the named checks, or both when none is named, then prints the word change."
  echo "word-count names no check: alone, it prints the word change only."
}

# A status table states what a component is and what is still pending: the
# record of a verified rollout is in the Git history, not in the row.
check_status_tables() {
  echo "Checking that no \"Fully Implemented\" status row carries a date"
  # shellcheck disable=SC2016 # The awk program is not a shell expansion
  find "${SPECIFICATIONS_PATH}" -name '*.md' -type f -exec awk -F '|' '
    FNR == 1 { in_table = 0 }
    /^## Implementation Status/ { in_table = 1; next }
    /^## / { in_table = 0 }
    in_table && /^\|/ && /Fully Implemented/ && /20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ {
      printf "%s:%d: dated row:%s\n", FILENAME, FNR, $2
      failures++
    }
    END { exit failures > 0 }
  ' {} +
}

# The limit applies to the text of each item and of each sub-item, sub-items
# not counted: a longer one carries narrative that belongs in the page that
# owns it. A line belongs to the innermost open item that it is indented under,
# so the text that follows a sub-list counts for the parent.
check_todo_items() {
  echo "Checking that no todo item exceeds ${TODO_ITEM_MAX_LINES} lines of its own text"
  awk -v max="${TODO_ITEM_MAX_LINES}" '
    function close_items(indent) {
      while (depth > 0 && marker[depth] >= indent) {
        if (lines[depth] > max) {
          printf "%s:%d: %d lines: %s\n", FILENAME, start[depth], lines[depth], title[depth]
          failures++
        }
        depth--
      }
    }
    /^## Specifications to write and TODOs/ { in_list = 1; next }
    /^### Ideas/ { close_items(0); in_list = 0 }
    !in_list { next }
    /^[[:space:]]*$/ { next }
    /^ *```/ { in_fence = !in_fence; if (depth > 0) lines[depth]++; next }
    in_fence { if (depth > 0) lines[depth]++; next }
    { match($0, /^ */); indent = RLENGTH }
    /^ *(-|[0-9]+\.) / {
      close_items(indent)
      depth++
      marker[depth] = indent
      start[depth] = FNR
      lines[depth] = 1
      title[depth] = $0
      next
    }
    {
      close_items(indent)
      if (depth > 0) lines[depth]++
    }
    END { close_items(0); exit failures > 0 }
  ' "${TODO_LIST_PATH}"
}

# The change is read from the working tree, as the site build reads it, so it
# includes the uncommitted edits of every session: the per-file lines tell them
# apart.
print_word_count() {
  WORD_CHANGES="$(
    {
      git -c core.quotePath=false diff --name-only HEAD -- "${DOCS_SOURCES_PATH}"
      git -c core.quotePath=false ls-files --others --exclude-standard -- "${DOCS_SOURCES_PATH}"
    } | grep '\.md$' | sort -u | while IFS= read -r SOURCE_PATH; do
      WORDS=0
      COMMITTED_WORDS=0
      if [ -f "${SOURCE_PATH}" ]; then
        WORDS="$(wc -w <"${SOURCE_PATH}" | tr -d ' ')"
      fi
      if git cat-file -e "HEAD:${SOURCE_PATH}" 2>/dev/null; then
        COMMITTED_WORDS="$(git show "HEAD:${SOURCE_PATH}" | wc -w | tr -d ' ')"
      fi
      echo "$((WORDS - COMMITTED_WORDS)) ${SOURCE_PATH}"
    done
  )"
  echo "Word change of the documentation sources against the last commit:"
  echo "${WORD_CHANGES}" | awk '
    NF { change = $1; sub(/^[^ ]+ /, ""); printf "  %+d %s\n", change, $0; total += change }
    END { printf "  %+d in total\n", total }
  '
}

cd "${REPOSITORY_ROOT_PATH}"

if [ "$#" -eq 0 ]; then
  set -- status-tables todo-items
fi

FAILURES=0
for CHECK in "$@"; do
  case "${CHECK}" in
  status-tables) check_status_tables || FAILURES=1 ;;
  todo-items) check_todo_items || FAILURES=1 ;;
  word-count) ;;
  *)
    usage >&2
    exit 2
    ;;
  esac
done

print_word_count

exit "${FAILURES}"
