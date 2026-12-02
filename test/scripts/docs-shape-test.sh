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
  echo "Usage: ${SCRIPT_BASENAME} [status-tables] [index-statuses] [todo-items] [word-count]"
  echo "Runs the named checks, or all of them when none is named, then prints the word change."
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

# The index states the overall status of each specification, which follows from
# the rows of its status table: all implemented, all missing, or partial.
check_index_statuses() {
  echo "Checking that each status in the specs index follows from its specification's status table"
  # shellcheck disable=SC2016 # The awk program is not a shell expansion
  awk -F '|' -v index_path="${TODO_LIST_PATH}" '
    function trim(s) {
      gsub(/^[ *]+|[ *]+$/, "", s)
      return s
    }
    FNR == 1 {
      in_index = 0
      in_table = 0
      spec = FILENAME
      sub(/.*\//, "", spec)
      path[spec] = FILENAME
    }
    FILENAME == index_path {
      if (/^## Specifications Directory Index/) { in_index = 1; next }
      if (/^## /) in_index = 0
      if (in_index && match($2, /\]\(\.\/[^)]+\)/)) {
        target = substr($2, RSTART + 4, RLENGTH - 5)
        index_status[target] = trim($(NF - 1))
        index_line[target] = FNR
      }
      next
    }
    /^## Implementation Status/ { in_table = 1; has_table[spec] = 1; next }
    /^## / { in_table = 0 }
    in_table && /^\|/ {
      status = trim($3)
      if (status == "Status" || status ~ /^:?-+:?$/) next
      rows[spec]++
      if (status == "Fully Implemented") full[spec]++
      else if (status == "Missing") missing[spec]++
      else if (status != "Partially Implemented") {
        printf "%s:%d: unknown status \"%s\"\n", FILENAME, FNR, status
        failures++
      }
    }
    END {
      for (target in index_status) {
        if (!(target in has_table)) {
          printf "%s:%d: %s has no status table\n", index_path, index_line[target], target
          failures++
        }
      }
      for (spec in has_table) {
        if (!(spec in index_status)) {
          printf "%s: status table without a row in the index\n", path[spec]
          failures++
          continue
        }
        expected = "Partially Implemented"
        if (full[spec] == rows[spec]) expected = "Fully Implemented"
        if (missing[spec] == rows[spec]) expected = "Missing"
        if (index_status[spec] != expected) {
          printf "%s:%d: %s is \"%s\" in the index, \"%s\" by its status table\n", index_path, index_line[spec], spec, index_status[spec], expected
          failures++
        }
      }
      exit failures > 0
    }
  ' "${SPECIFICATIONS_PATH}"/*.md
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
  set -- status-tables index-statuses todo-items
fi

FAILURES=0
for CHECK in "$@"; do
  case "${CHECK}" in
  status-tables) check_status_tables || FAILURES=1 ;;
  index-statuses) check_index_statuses || FAILURES=1 ;;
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
