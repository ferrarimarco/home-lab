#!/usr/bin/env sh

# Check the shape that the development guides prescribe for the documentation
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
FOCUS_ITEMS_MAX=5
GUIDES_PATH="${DOCS_SOURCES_PATH}/guides"
GUIDE_LIMITS_PATH="test/docs-shape/guide-limits.txt"
GUIDE_CEILING_MAX_HEADROOM=150
SHELL_TOOLS_GUIDE_PATH="${GUIDES_PATH}/development/nix-dev-shells.md"
SHELL_DEFINITIONS_PATH="config/nix/shells"

usage() {
  echo "Usage: ${SCRIPT_BASENAME} [check ...]"
  echo "Runs the named checks, or all of them when none is named, then prints the word change."
  echo "Checks:"
  echo "  status-tables   no dated \"Fully Implemented\" status row"
  echo "  index-statuses  each status in the specs index follows from its specification's status table"
  echo "  todo-items      no todo item or sub-item over ${TODO_ITEM_MAX_LINES} lines of its own text"
  echo "  focus-items     the current focus holds one to ${FOCUS_ITEMS_MAX} items, each linking to its subsection"
  echo "  guide-limits    each guide within its word ceiling and at its recorded count of dated lines (${GUIDE_LIMITS_PATH})"
  echo "  shell-tools     the tool tables of the development shells guide match the package lists of the shells"
  echo "  word-count      names no check: alone, it prints the word change only"
}

# wc counts words by the locale, which differs between a workstation and a
# runner: the fields of awk under the C locale are the same everywhere.
count_words() {
  LC_ALL=C awk '{ words += NF } END { print words + 0 }'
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

# The focus list is what a session reads first: it is never empty, stays short,
# and each item points to the subsection that holds its work.
check_focus_items() {
  echo "Checking that the current focus holds one to ${FOCUS_ITEMS_MAX} items, each linking to its subsection"
  awk -v max="${FOCUS_ITEMS_MAX}" '
    function close_item() {
      if (item != "" && item !~ /\]\(#[^)]+\)/) {
        printf "%s:%d: focus item without a link to its subsection: %s\n", FILENAME, start, title
        failures++
      }
      item = ""
    }
    /^### Current focus/ { in_focus = 1; next }
    in_focus && /^#/ { close_item(); in_focus = 0 }
    !in_focus { next }
    /^- / { close_item(); items++; start = FNR; title = $0; item = $0; next }
    !NF { close_item(); next }
    item != "" { item = item " " $0 }
    END {
      close_item()
      if (items < 1 || items > max) {
        printf "%s: %d focus items, expected 1 to %d\n", FILENAME, items, max
        failures++
      }
      exit failures > 0
    }
  ' "${TODO_LIST_PATH}"
}

# A guide grows one reasonable paragraph at a time, so each one has a word
# ceiling that a change raises on purpose, and a recorded count of the lines
# that carry a date, which a page keeps only where the date is the fact. A
# ceiling far above its guide no longer limits it, so a trim lowers it.
check_guide_limits() {
  echo "Checking each guide against its word ceiling and its recorded count of dated lines in ${GUIDE_LIMITS_PATH}"
  find "${GUIDES_PATH}" -name '*.md' -type f | while IFS= read -r GUIDE_PATH; do
    DATED_LINES="$(grep -c '20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]' "${GUIDE_PATH}" || true)"
    echo "$(count_words <"${GUIDE_PATH}") ${DATED_LINES} ${GUIDE_PATH#"${GUIDES_PATH}/"}"
  done | awk -v limits_path="${GUIDE_LIMITS_PATH}" -v headroom="${GUIDE_CEILING_MAX_HEADROOM}" '
    FILENAME == limits_path {
      if ($0 ~ /^#/ || NF == 0) next
      ceiling[$3] = $1 + 0
      dated[$3] = $2 + 0
      next
    }
    {
      words = $1 + 0
      dated_lines = $2 + 0
      guide = $3
      measured[guide] = 1
      if (!(guide in ceiling)) {
        printf "%s: no row in %s: record its word ceiling and its count of dated lines\n", guide, limits_path
        failures++
        next
      }
      if (words > ceiling[guide]) {
        printf "%s: %d words, ceiling %d: move content to code or trim it, or raise the ceiling and state the raise in the commit proposal\n", guide, words, ceiling[guide]
        failures++
      } else if (ceiling[guide] - words > headroom) {
        printf "%s: ceiling %d is more than %d words above its %d words: lower it\n", guide, ceiling[guide], headroom, words
        failures++
      }
      if (dated_lines != dated[guide]) {
        printf "%s: %d dated lines, %d recorded: a date stays only where it is the fact, and the row records the count\n", guide, dated_lines, dated[guide]
        failures++
      }
    }
    END {
      for (guide in ceiling) {
        if (!(guide in measured)) {
          printf "%s: row without a guide in %s\n", guide, limits_path
          failures++
        }
      }
      exit failures > 0
    }
  ' "${GUIDE_LIMITS_PATH}" -
}

# The development shells guide documents each tool of a shell in a table, in
# the order of the sorted package list.
check_shell_tool_table() {
  SHELL_DEFINITION_PATH="${1}"
  SHELL_TOOLS_HEADING="${2}"
  awk -v definition_path="${SHELL_DEFINITION_PATH}" -v heading="${SHELL_TOOLS_HEADING}" '
    FILENAME == definition_path {
      if (/packages = with pkgs; \[/) { in_list = 1; next }
      if (in_list && $1 ~ /^\];?$/) in_list = 0
      if (in_list && NF && $1 !~ /^#/) packages[++package_count] = $1
      next
    }
    $0 == heading { in_section = 1; next }
    /^## / { in_section = 0 }
    in_section && /^\| `/ { split($0, cells, "`"); tools[++tool_count] = cells[2] }
    END {
      if (package_count == 0) {
        printf "%s: no package list found\n", definition_path
        failures++
      }
      for (i = 2; i <= package_count; i++) {
        if (packages[i] < packages[i - 1]) {
          printf "%s: %s follows %s: keep the package list sorted\n", definition_path, packages[i], packages[i - 1]
          failures++
        }
      }
      count = package_count > tool_count ? package_count : tool_count
      for (i = 1; i <= count; i++) {
        if (packages[i] != tools[i]) {
          printf "%s: row %d under \"%s\" is \"%s\", package %d of %s is \"%s\"\n", FILENAME, i, heading, tools[i], i, definition_path, packages[i]
          failures++
          break
        }
      }
      exit failures > 0
    }
  ' "${SHELL_DEFINITION_PATH}" "${SHELL_TOOLS_GUIDE_PATH}"
}

check_shell_tools() {
  echo "Checking that the tool tables of ${SHELL_TOOLS_GUIDE_PATH} match the package lists of the shells"
  SHELL_TOOLS_FAILURES=0
  check_shell_tool_table "${SHELL_DEFINITIONS_PATH}/shell.nix" "## Default shell tools" || SHELL_TOOLS_FAILURES=1
  check_shell_tool_table "${SHELL_DEFINITIONS_PATH}/shell-operations.nix" "## Operations shell tools" || SHELL_TOOLS_FAILURES=1
  return "${SHELL_TOOLS_FAILURES}"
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
        WORDS="$(count_words <"${SOURCE_PATH}")"
      fi
      if git cat-file -e "HEAD:${SOURCE_PATH}" 2>/dev/null; then
        COMMITTED_WORDS="$(git show "HEAD:${SOURCE_PATH}" | count_words)"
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
  set -- status-tables index-statuses todo-items focus-items guide-limits shell-tools
fi

# Every argument is read before a check runs, so that a request for the usage
# text or a misspelled name runs none.
for CHECK in "$@"; do
  case "${CHECK}" in
  status-tables | index-statuses | todo-items | focus-items | guide-limits | shell-tools | word-count) ;;
  -h | --help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    exit 2
    ;;
  esac
done

FAILURES=0
for CHECK in "$@"; do
  case "${CHECK}" in
  status-tables) check_status_tables || FAILURES=1 ;;
  index-statuses) check_index_statuses || FAILURES=1 ;;
  todo-items) check_todo_items || FAILURES=1 ;;
  focus-items) check_focus_items || FAILURES=1 ;;
  guide-limits) check_guide_limits || FAILURES=1 ;;
  shell-tools) check_shell_tools || FAILURES=1 ;;
  esac
done

print_word_count

exit "${FAILURES}"
