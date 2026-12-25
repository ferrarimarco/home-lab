# AI Agent Instructions & Guidelines

This document holds the rules that AI coding agents follow in the `home-lab`
repository, each with a pointer to the guide or specification that holds the
knowledge behind it. A rule here is a sentence and a link: the substance of a
task (commands, invocation patterns, recipes, decisions) goes in the guides and
the specifications, as the
[documentation guide](./websites-src/home-lab-docs/guides/development/documentation.md)
describes, never in this file.

## Specifications and Documentation

- **Read the relevant specification before changing Nix, Terraform, Ansible, or
  CI code**, for its constraints, design splits, security rules, and naming
  conventions, and update its status table and the specs index as soon as the
  change is tested, with the status semantics the documentation guide defines.
- **Todo items live only in the specs index**, as the
  [todo list guide](./websites-src/home-lab-docs/guides/development/todo-list.md)
  describes: a specification carries no future work of its own, work paused
  between sessions is a todo item, and the progress of a rollout goes in the
  status tables.
- **Guides are the knowledge base, after code:** a fact goes to a fix, a check,
  or a tool's own output before a guide, as the
  [documentation guide](./websites-src/home-lab-docs/guides/development/documentation.md#code-before-prose)
  describes; record what is left in the guide for its topic, creating one if
  needed, link to where a fact already lives instead of restating it, and keep a
  procedure in one place. The agent memory store holds only what the repository
  cannot: workstation facts and private identifiers, each behind a one-line
  index entry.
- **Pages state what is, not how it got there**, as the
  [documentation guide](./websites-src/home-lab-docs/guides/development/documentation.md)
  describes: no record of a verified rollout, no incident narrative, and a date
  only where it is the fact. A review of a documentation change, its author's
  own before the commit proposal included, reports restated or historical text,
  a rule without its check or todo item, a workaround without its todo item, a
  command example that was composed, a title that names a solution while its
  design is open, and a fact that a trim removed and nothing else holds as
  findings, and its commit proposal states the word change that
  `test/scripts/docs-shape-test.sh word-count` prints for its files and any
  raised ceiling.
- **Markdown:** file references are relative Markdown links, and committed
  documentation carries no private identifiers: before editing a page on a topic
  that a line of the memory index marks as private, read that memory. The global
  instructions carry the other style rules.
- **Build the docs site after editing `websites-src/`** with
  `scripts/run-mkdocs.sh`, as the check of the format, build, lint, commit
  pipeline of the
  [site development guide](./websites-src/home-lab-docs/guides/development/website-development.md);
  CI publishes the site from `master`, and the `docs/` output of a local build
  is gitignored and never committed.

## Operational Scripts

Use the repository's scripts instead of ad-hoc commands; the
[operational scripts guide](./websites-src/home-lab-docs/guides/development/operational-scripts.md)
describes each one with its invocation patterns (a new script prints a usage
text for `-h` and `--help`, a change to a script's arguments, checks, or
variables goes in that text, which the script gains with that change when it has
none, and in its guide entry only where a pattern or a reason changes), and CLI
tooling comes from the Nix dev shells of the
[Nix development shells guide](./websites-src/home-lab-docs/guides/development/nix-dev-shells.md),
never from the host.

- **Terraform only via `scripts/run-terraform.sh`, from the main checkout:** ask
  before any run that contacts the Proxmox API (nodes may be powered off), run
  with stdin closed so the first pending plan prints and aborts as the review
  pass, and check for changes Proxmox holds for the next start after every VM
  change.
- **Ansible only via `scripts/run-ansible.sh`:** pick the narrowest playbook
  under `config/ansible/playbooks/`, run `--check --diff` first with the full
  output captured to a log outside the repository (it embeds rendered secrets),
  review the predictions for unexpected `state: absent` teardowns, and run from
  a temporary worktree when other sessions have changes under `config/ansible`.
- **Run the Molecule tests before pushing Ansible changes:** the playbooks the
  change affects, scoped by tag while iterating and unscoped once before the
  push; the tests start privileged containers, so get approval first and state
  in the commit proposal whether the run happened.
- **Every Prometheus alerting rule gets a firing and a non-firing promtool
  case** under `test/prometheus-rules/`, run with
  `test/scripts/prometheus-rules-test.sh` before committing, and the status
  table of the
  [monitoring-alerting spec](./websites-src/home-lab-docs/architecture/monitoring-alerting.md)
  follows the rule count in the same change.
- **Run the affected host's NixOS flake check before pushing**, as the
  [Nix development guide](./websites-src/home-lab-docs/guides/development/nix.md)
  describes.
- **Lint with `scripts/lint.sh` before committing** (`scripts/format.sh` while
  editing) and read the results from its output files; Prettier owns Markdown
  formatting, so never hand-align a table, and re-read a file after a run. The
  guide has the details on fix mode, new and deleted files, and YAML comments.
- **Validate commit messages with the lint script's commit message mode** before
  proposing a commit; CI validates every pushed commit.
- **Read the
  [dependency updates guide](./websites-src/home-lab-docs/guides/operations/dependency-updates.md)**
  before changing `.github/dependabot.yaml` or investigating a missing pull
  request.
- **Read the
  [GitHub Actions guide](./websites-src/home-lab-docs/guides/development/github-actions.md)**
  before adding a workflow or changing a workflow's triggers.

## Design Rules

- **Decouple architecture from deployment:** framework specifications (how
  testing or bootstrapping works in general) stay separate from host
  specifications, which hold only the physical and logical declarations of one
  machine.
- **Only guests that serve other guests declare a Proxmox startup order;**
  consumers of their shares stay unordered, as the
  [LXC](./websites-src/home-lab-docs/architecture/proxmox-lxc.md) and
  [VM](./websites-src/home-lab-docs/architecture/proxmox-vm.md) framework specs
  explain.
- **New workloads are NixOS modules on NixOS guests;** the Debian hosts get no
  new stack, as the
  [direction](./websites-src/home-lab-docs/architecture/README.md#direction) of
  the specs index states.

## Secrets

- **Nothing secret is ever committed, even encrypted:** vault files and
  `*-secrets.tfvars*` files are gitignored by design, and committing ciphertext
  was rejected because public Git history is immortal.
- **Secrets reach configuration through `vault_*` variables** of the untracked
  Ansible vault and tfvars files. Agents cannot edit vault files: give the user
  the variable name and the vault edit mode of `scripts/run-ansible.sh`, and
  verify that a variable exists through its key listing mode, which prints no
  value, as the operational scripts guide describes.
- **Check-mode logs embed rendered secrets:** keep them in a directory that only
  the user reads and mask the values when quoting; a reboot or a cleanup can
  empty the session scratchpad, so a log that a later review needs goes
  elsewhere.

## Operating on Deployed Hosts

- **Reach the hosts over SSH as the
  [Linux administration notes](./websites-src/home-lab-docs/guides/operations/linux-administration.md)
  describe;** use read-only commands freely, get approval for state-changing
  ones, load the `apply-infra-change` skill before an apply, an upgrade, or a
  reboot, and verify afterwards with read-only checks whose evidence the report
  carries.
- **Workloads on Debian hosts are Compose projects** under
  `/etc/ferrarimarco-home-lab/<service>/compose.yaml`, managed through
  `docker compose -f <that file>` and never through raw `docker stop/start`;
  every project has a systemd unit that brings it back, as the
  [network share clients guide](./websites-src/home-lab-docs/guides/operations/network-shares.md)
  describes together with the empty-library check.
- **What the repository declares is not what runs until it is applied:** read
  the host (its rendered compose file or `docker ps` for an image pin) before
  stating a deployed version, as the
  [Drift Detection specification](./websites-src/home-lab-docs/architecture/drift-detection.md)
  lists for each toolchain.
- **Migrations follow the
  [container migration guide](./websites-src/home-lab-docs/guides/operations/container-migration.md);**
  never improvise one.
- **Where a service runs and how to read it is in the operations guides:** the
  [Home Assistant](./websites-src/home-lab-docs/guides/operations/home-assistant.md),
  [monitoring](./websites-src/home-lab-docs/guides/operations/monitoring.md)
  (the backends on hl01 and raspberrypi2, the silences for planned downtime),
  [network boot](./websites-src/home-lab-docs/guides/operations/network-boot.md)
  (the rescue toggle on hl02 decides what a host boots),
  [host power](./websites-src/home-lab-docs/guides/operations/host-power.md)
  (smart plug measurements, no HDD spin-down on pve2), and
  [ZFS replication](./websites-src/home-lab-docs/guides/operations/zfs-replication.md)
  (read, repair, and retire a replica) guides, the
  [Proxmox administration notes](./websites-src/home-lab-docs/guides/operations/proxmox.md)
  (`pct exec` into a NixOS container needs the full binary path), and the
  [Ansible development guide](./websites-src/home-lab-docs/guides/development/ansible.md)
  (the node role's settings for the Proxmox nodes).

## Ansible Conventions

- **Use the `ansible-developer` skill for any Ansible change;** warn the user
  when it is not available.
- **Read the Ansible development guide before changing a role:** it describes
  the node role's stack, tagging, and enablement machinery, the rules on
  enablement flags and Python exporter services, and the Proxmox nodes'
  settings.
