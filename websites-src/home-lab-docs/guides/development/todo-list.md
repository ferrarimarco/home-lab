# Manage the centralized todo list

The [specs index](../../architecture/README.md) tracks all future work and todo
items for the home lab in its "Specifications to write and TODOs" section, so
that specifications carry no future work sections or todo items of their own.
This guide describes the conventions that keep that list useful.

## Structure

- The section is organized in themed subsections (for example Security,
  Networking, Monitoring and alerting). Add new items to the matching themed
  subsection; create a new subsection only when no existing theme fits.
- The "Current focus" subsection lists the items being actively worked toward,
  in priority order: data-loss and reliability risks first, then security
  exposure, then automation. Keep it short (at most five items), each item a
  one-liner linking to its themed subsection, and never empty, which
  `test/scripts/docs-shape-test.sh` checks: when the last focus item closes,
  promote the next one in the same change.
- The "Ideas" subsection, last, parks the undated ideas that have no decision
  and no first step (wishlists, links to read, questions), grouped by theme, so
  the themed subsections hold only work. An idea becomes an item when it gets a
  date and a first step; software alternatives go to the
  [software candidates](../../architecture/software-candidates.md) page instead,
  whose rows link to the idea or the item that evaluates them.

## Adding, moving, and rewording items

An item is a claim about the repository: that something is missing. Before
adding an item, and before moving or rewording an existing one (a triage, a
merge of two lists), read the code, the specification, and the guides it names
and confirm that the claim holds: the work may have landed already, in part or
under another name. An item whose claim cannot be read from the repository (a
host's state, a vault variable, a measurement) names the command that checks it.

A move leaves pointers to the old place behind (a guide that says where an idea
is parked): run the search of [Completing items](#completing-items) for them
before the plan lists its files.

## Item shape

An item is work with a next step, and reads as one:

- A bold title that names the problem while its design is open (one that names a
  solution reads as a decision), with the date of the decision or of the last
  change of state, then the remaining steps in order, or the pointer below when
  a specification tracks them, and what the work waits on, with `Depends on:`,
  `Blocks:`, and `Waits on:` annotations as the next section describes.
- Evidence and narrative (an incident chronology, measurements, the alternatives
  weighed, the design of a postponed attempt) live in the page that owns them, a
  guide, an archive note, or the specification, and the item links to them. The
  text of an item, and of each sub-item, stays within ten lines, sub-items not
  counted, which `test/scripts/docs-shape-test.sh` checks: a longer one is
  carrying narrative that belongs in such a page.
- An item whose work the rows of a specification's status table track is a
  pointer: the title, the date, a link to the table, and the annotations. Its
  remaining steps are the rows that are not `Fully Implemented`, in the table's
  order, or the steps of the section where the specification states the order,
  with the state of the rollout in the Details column of the rows. A row whose
  Details say what it comes with, or which item does it, is done with that. The
  item adds only what the specification does not hold: a step that neither a row
  nor that section holds, or the order of the steps within a row.
- An item whose work no row tracks keeps its steps, and links to the
  specification's design instead of restating it; a design that only the item
  holds moves to the specification.
- An item does not restate a fact that the code or another page holds and that
  changes without the item (a job count, a version, a bot's pull request number,
  whether a host is on): it links to where the fact lives, or gives the figure
  as a measurement with its date.

## Dependencies

- Record dependencies between items as trailing sentences with consistent
  phrasing, so they stay greppable: `Depends on: ...` and `Blocks: ...`.
- `Depends on:` and its inverse `Blocks:` record hard prerequisites only, items
  without which the work cannot be done. An ordering preference (doing one item
  first because it shrinks another) is a plain sentence, not a dependency: a
  preference recorded as a dependency later has to be untangled.
- When a prerequisite has several steps, both annotations name the step that
  satisfies the dependency, or the status row when the prerequisite points at a
  status table (`Depends on: the NixOS release upgrade, its 26.11 step`, and
  `Blocks: ..., until its 26.11 step` on the other side;
  `its Restore rehearsal row` for a row): the item's name alone reads as met
  when its first step lands, while the condition (a version, a feature) lives in
  the dependent's page.
- `Waits on:` records what an item waits for outside the list (an upstream
  release, a host event, a measurement window), and names the event in the words
  the change that brings it would use: `Waits on: the raspberrypi2 re-image`,
  not "once every host runs systemd 248". A condition on a property (a version,
  a count) names the hosts or components that still fail it, so the sweep of
  "Completing items" reaches it from their names.
- Link cross-subsection references to the themed subsection anchors (for example
  `[Networking](#networking)`).

## Completing items

An item leaves the list in one of three ways: it is implemented and reflected in
the relevant specification; it is explicitly discarded; or it was a decision to
take, and the decision is taken and recorded with its rationale in the page that
owns it (the specification, the references page, or an archive note). A decided
item that stays in the list has no exit and only grows, so record the decision
and remove the item in the same change, leaving at most a one-line pointer where
another item depends on it. An item that names several steps or options leaves
only when each one has an outcome on record: done, rejected with its reason in
the page that owns it, or moved to an item of its own. In every case:

- Remove it from its themed subsection.
- Remove it from "Current focus" if it is listed there, and promote the next
  priority if needed.
- Update or remove the `Depends on:` and `Blocks:` annotations of other items
  that referenced it.
- A verified change sometimes completes items as a side effect (for example, a
  rollout that also deploys an integration an item was waiting on): close those
  items in the same pass, so the list does not drift.
- Delete the paragraphs that work around the defect the item fixed: a guide
  describes a defect of the repository's own code only while its item is open,
  as the [documentation guide](./documentation.md#code-before-prose) describes.
- Search the specifications, the guides, and this list for the words that
  described the step as pending (`until the <event>`,
  `once the <component> exists`, `Depends on:` or `Waits on: the <event>`, the
  names of the hosts and components the change touched) and update every hit in
  the same change: a landed step leaves stale text wherever it was awaited,
  status table rows and guides included, not only in its own item.

## Deferring work

When part of an approved plan is put on hold, add the deferred work as an item
in the same pass, with the date and why it is on hold, and close it when the
work later lands.

Work that pauses between sessions because it waits on something (a host that is
off, a measurement window, an action of the user) is deferred work too: record
it as an item with the date, what remains in order or the status table that
tracks it, and what it waits on, and update that item as the work advances, so
that any session finds the current state in one place. The progress of a rollout
goes in the Details column of the specification's status table. A private note,
such as an agent's memory store, is not that place: nothing versions it, and
each session rewrites it.

## Auditing the list

The rules above act when a change lands, so they miss an item that was wrong
when it entered and a text the sweep did not reach. When the last "Current
focus" item closes, read the whole list against the repository before promoting
the next ones: for each item that names something checkable (a file, a variable,
a rule, a workflow), confirm that the work is still missing and that the facts
it states still hold, then close, narrow, or correct it. Report the items that
cannot be checked from the repository instead of counting them as open.
