# Documentation conventions

This guide describes how the specifications, the todo list, the guides, and the
agent memory store divide the knowledge of this repository, and the rules each
kind of page follows. The [site development guide](./website-development.md) has
the build and lint pipeline, and the [todo list guide](./todo-list.md) the todo
list's structure.

## Specifications and their status tables

The architecture section of the site,
[`websites-src/home-lab-docs/architecture/`](../../architecture/README.md),
holds the living design specifications that guide architectural, testing, and
deployment choices before code is modified. Its entry page is the global index:
a table outlining the scope and the overall **Current Implementation Status** of
each specification. Whenever a specification's status table changes, update that
column for the specification: `Fully Implemented` when every row of the table
is, `Missing` when every row is, and `Partially Implemented` otherwise.
`test/scripts/docs-shape-test.sh` fails on an index status that differs, on a
status table without an index row, and on an index row without a status table.

Every specification carries an **Implementation Status** table right beneath its
title (create it when a specification lacks one), with one row per component the
specification defines and a status of `Fully Implemented`,
`Partially Implemented`, or `Missing`. When the rollout of the components has a
fixed order, the specification states it, as the order of the rows or in a
section of its own: the todo item of the rollout points there for its remaining
steps, as the todo list guide describes under "Item shape". A component is
`Fully Implemented` only when it passes its tests or builds cleanly in CI. The
**Status** column tracks implementation alone. The **Details** column says in a
sentence what the component is and where the specification describes it, plus an
undated caveat for what a real host has not run yet (for example "not yet
applied on node B"), removed once the deployment is verified. A verified
deployment leaves no record in the table: the host's state is the evidence, and
`test/scripts/docs-shape-test.sh` fails on a dated `Fully Implemented` row and
on a status outside the three.

As soon as a change is tested and complete, or a logical sub-task is finished,
update the `Status` and `Details` fields of the modified components (for example
"MAC declared in Terraform; awaiting test verification"), then update the global
index, so the specifications and the code do not drift apart. A landed step also
closes or updates the todo items and rows that awaited it, as the todo list
guide describes under "Completing items".

## The todo list

Future work and todo items are tracked centrally in the "Specifications to write
and TODOs" section of the specs index, so they are never scattered across
specifications: a specification carries no "Future Work" section and no todo
items of its own. The list is organized in themed subsections with a "Current
focus" priority list and `Depends on:` and `Blocks:` dependency annotations; the
todo list guide describes adding, completing, and discarding items.

State that outlives a session lives in the repository as well: the progress of a
rollout in the status tables, and work paused between sessions as a todo item,
as the "Deferring work" section of the todo list guide describes. The agent
memory store is unversioned and every session rewrites it, so it holds only what
this repository cannot: facts about the workstation and private identifiers,
each behind a one-line index entry.

## Where a page belongs

The architecture section holds the design and the as-built description of each
subsystem: a page with a status table is a specification, and its status table,
not a separate section, tells design from reality. Reference pages (software
candidates, references) sit beside the specifications with no status table and
no row in the specifications index table, and the index lists them.
Forward-looking material, intentions included, goes in the todo list of the
index, not in a page that reads as a description of the lab; procedures go in
the guides. How a component or a page reached its current state (a verified
rollout, a review round, the incident behind a rule) stays in the Git history,
and an investigation worth keeping is a dated note in the
[archive](../../archive/README.md).

Reusable operational and development knowledge (commands, invocation patterns,
troubleshooting workflows, verification recipes) belongs in the guides, the
pages under `websites-src/home-lab-docs/guides/`, not in the agent instructions
file, which carries rules and pointers only. When a task produces such
knowledge, record what [code cannot hold](#code-before-prose) in the relevant
guide, creating one if needed: an entry is the action, its command, and one
reason clause. Each fact has one home: a new page links to where a fact already
lives (the backups specification holds the verification matrix, the operations
guide the recipes) instead of restating it, and overlap between pages is removed
rather than reworded. The one summary a specification may keep of a guide's
procedure is its workflow list (the step order, no commands): when the guide's
steps or their order change, update that list in the same edit.

A change that restructures pages (moves sections or rewrites a list of work
items) gets, before its commit, a review by a reviewer without the session's
context, who finds every item and passage of the old page in the new tree and
compares work items step by step: a comparison of facts misses a decision that
became a step.

## Code before prose

A fact takes the first of these forms that can hold it, and a guide gets only
what is left:

1. A fix: a defect of this repository's own scripts, roles, or modules is fixed,
   not described. A paragraph that works around one needs a todo item for the
   fix, and the change that closes the item deletes the paragraph.
2. A check: a rule (never, always, every X has a Y) becomes an assertion in a
   role, a test, a script preflight, or an alert. The guide entry that states
   the rule names the check, or the todo item that adds it.
3. The tool's own output: the arguments, variables, and modes of a script are in
   its usage text, a recovery command is in the failure message of the assertion
   that asks for it, and the reason for a value is a comment beside it. The
   guide links to them and keeps the invocation patterns and the reasons.
4. Guide prose: how a third-party tool behaves, a troubleshooting judgment, a
   measurement, a procedure that needs a decision at each run.

Each guide has a word ceiling and a recorded count of dated lines in
`test/docs-shape/guide-limits.txt`, which `test/scripts/docs-shape-test.sh`
checks. A change that exceeds a ceiling moves content to one of the first three
forms or trims the guide; when neither fits, it raises the ceiling and its
commit proposal states the raise. A trim lowers the count in the same change,
and the ceiling once the check reports it as too far above the guide.

## Style

The global agent instructions carry the Markdown rules that apply everywhere
(prose wrapped at 80 columns, no horizontal rules, no trailing punctuation in
headings, no numbered headings). These rules are specific to this site:

- Write what is and what to do, in the present tense. A date appears only where
  it is the fact: a measurement, a release identifier, the title of a todo item,
  an archive note.
- Replace text instead of appending to it: an edit that adds a paragraph looks
  for the one it supersedes. `test/scripts/docs-shape-test.sh word-count` prints
  the word change of each changed source against the last commit.
- A sentence on how a tool behaves comes from a run or from the tool's source at
  the version in use, and names that version; a consequence the run did not show
  is tested before it is written.
- A command example is pasted from a run that succeeded, wrapper and quoting
  included, never composed; the commit proposal names one that could not be run.
- Format file references as Markdown links with relative paths (for example
  `[README.md](./README.md)`), so that they are navigable from the site.
- Do not put private or personal identifiers (people's names, personal directory
  or share names), or the kinds of media the library holds, in committed
  documentation; describe them neutrally (for example "a personal data
  directory", "the kept media").
