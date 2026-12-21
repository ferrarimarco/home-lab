# Operational scripts

This document describes the operational scripts in the
[`scripts`](https://github.com/ferrarimarco/home-lab/tree/master/scripts)
directory. These scripts support developing, validating, provisioning, and
maintaining the home lab.

Run every script from the repository root: the scripts source
`scripts/common.sh` and resolve configuration files using paths relative to the
repository root. Most scripts wrap containerized tools, so they require a
working Docker installation.

## Linting and formatting

`scripts/lint.sh` runs
[super-linter](https://github.com/super-linter/super-linter) against the whole
repository, using the same container image version and configuration as the
`Lint` CI workflow (`.github/workflows/lint.yaml` and
`config/lint/super-linter.env`), so a clean local run closely predicts a clean
CI run:

```shell
scripts/lint.sh
```

The script also runs from a
[Git worktree](https://git-scm.com/docs/git-worktree): a worktree holds only the
working files, so the script mounts the main repository's metadata directory
into the container at the same absolute path, as the
[super-linter local run documentation](https://github.com/super-linter/super-linter/blob/main/docs/run-linter-locally.md)
describes.

The run covers the committed tree only, by configuration:
`config/lint/super-linter.env` sets `VALIDATE_ALL_CODEBASE=true` and leaves
`USE_FIND_ALGORITHM` at its default, so super-linter lists the files with
`git ls-tree -r HEAD`, and staging or `git add --intent-to-add` changes nothing
(a new file passed two lint runs untracked and failed its first run once
committed, 2026-10-21). Commit a new file first, lint, and amend; the
alternative is the find-based listing (`USE_FIND_ALGORITHM=true`), which walks
the working tree.

The script supports the following environment variables:

- `LINTER_CONTAINER_FIX_MODE`: set to `true` to run the linters in fix mode
  (loads `config/lint/super-linter-fix-mode.env`), letting formatters apply
  fixes to the working tree instead of only reporting issues:

    ```shell
    LINTER_CONTAINER_FIX_MODE=true scripts/lint.sh
    ```

    Fix mode can report failures against the pre-fix content, so when it
    modified files, re-run in check mode for the authoritative verdict.

- `LINTER_CONTAINER_OPEN_SHELL`: set to `true` to open an interactive Bash shell
  inside the linter container instead of running the linters, useful to debug
  linter configuration.
- `LINTER_CONTAINER_LINT_COMMIT_MESSAGE`: set to `true` to validate a commit
  message from the standard input instead of running the linters, with the same
  configuration (`commitlint.config.js`) and strictness as the lint run:

    ```shell
    LINTER_CONTAINER_LINT_COMMIT_MESSAGE=true scripts/lint.sh < <message file>
    ```

    Validate commit messages before committing: the lint run only validates the
    message of the last commit, while the `Lint` CI workflow validates the
    messages of all the pushed commits. You can run this check while a lint run
    is in progress.

- `LINTER_CONTAINER_IMAGE_VERSION`: override the linter container image version.
  Defaults to the version that the `Lint` CI workflow pins.
- `LOG_LEVEL`: super-linter log level. Defaults to `INFO`.

Super-linter writes its results to the gitignored `super-linter-output`
directory in the repository root:

- `super-linter-output/super-linter-summary.md`: the per-linter pass/fail
  summary table. Check this first to see which linters failed.
- `super-linter-output/super-linter/`: the detailed outputs, one
  `super-linter-parallel-stdout-<LINTER>` (and, when produced,
  `super-linter-parallel-stderr-<LINTER>`) file per linter, along with the
  per-linter exit codes and the lists of files each linter processed. Read the
  files for the linters the summary marks as failed to get the actual findings.

Prefer these files over scrolling the console output: they persist after the run
and separate each linter's findings. The console output is long: when a run must
be captured, redirect it in full to a log file rather than through `tail` or
`head`, which discard the failing linter's message and mask the exit code.

One lint run fits in a checkout at a time, and a Git worktree is a checkout of
its own: the linter container is named after the checkout
(`super-linter-<directory name>-<hash of its path>`), so the runs of two
worktrees do not wait for each other. A second run in the same checkout exits
with status 8 and a message, and the output files are then those of an earlier
run. When another session started it, wait for its run to finish instead of
removing the container, which would end that run; a linter shell opened with
`LINTER_CONTAINER_OPEN_SHELL` holds the name until it is closed. The same holds
for `scripts/run-mkdocs.sh` and its container, which a `serve` preview holds
until it is stopped. Only the preview publishes port 8000: one preview fits on a
machine, a second one exits with the same status whatever its checkout, and a
preview blocks the builds of its own checkout only. The check runs before the
container starts, so two runs that start together still get Docker's name
conflict error, whose advice to remove the container does not apply either. A
lint run also overwrites the `super-linter-output/` directory of its checkout,
so read the results of a run before another session starts its own there.

The linter container runs as `root` and rewrites the Git index (`.git/index`),
which then belongs to `root`. A lint run can also unstage staged changes, so
stage files after linting, right before committing. Committing still works
because Git replaces the index file instead of writing to it.

`scripts/format.sh` formats the given paths (default: the whole repository) with
the formatters that super-linter validates in check mode, running them from the
same pinned super-linter container image so results match what CI expects:

```shell
scripts/format.sh [path ...]
```

The script runs:

- [Prettier](https://prettier.io/) on Markdown, YAML, JSON, JavaScript, HTML,
  and CSS files, excluding the generated `docs/` site output and the
  `super-linter-output/` directory.
- [markdownlint](https://github.com/DavidAnson/markdownlint) with the repository
  configuration (`config/lint/.markdown-lint.yaml`) on Markdown files. Issues
  that `--fix` cannot resolve do not stop the run: the ones Prettier fixes (for
  example, table pipe alignment) are cleared by a second markdownlint pass that
  runs after the other formatters, and the script fails only when that pass
  still reports issues — those need manual fixes.
- [shfmt](https://github.com/mvdan/sh) on shell scripts. Run it on a new script
  before the lint, and make the script executable (`chmod +x`): the lint's
  BASH_EXEC check, on by default in super-linter, fails on a non-executable
  `.sh` file.
- [textlint](https://textlint.org/) with super-linter's default configuration on
  Markdown and text files. The script skips it when the given paths hold no such
  file, since textlint fails without one.
- `terraform fmt -recursive` on Terraform files.

The script runs textlint and markdownlint before Prettier, so that Prettier
formats the results of their fixes.

Directories go through every formatter; single files only go through the
formatters that support their file type. Use it as the fast inner loop when
editing: the check-mode `scripts/lint.sh` run remains the authoritative verdict.

The fixers that `scripts/format.sh` covers, and the ones it knowingly delegates
to super-linter fix mode, are listed in `scripts/common.sh`. `scripts/lint.sh`
fails when `config/lint/super-linter-fix-mode.env` enables a fixer that appears
in neither list, forcing a deliberate decision for every new fixer: implement it
in `scripts/format.sh`, or explicitly delegate it.

Five details of a lint run are easy to miss. Prettier leaves YAML comments as
written and no linter checks their width, so wrap them by hand at the 80 columns
the prose uses. A deleted file may still be named in
`config/lint/.trivyignore.yaml` and `config/lint/.checkov.baseline`: remove its
entries with it. A lint run can unstage staged changes, so stage files after
linting, right before committing. A new file is linted only once committed, so
commit, lint, and amend before pushing; the commit message mode above validates
only the last commit's message, while the `Lint` CI workflow validates every
pushed commit. Trivy and Checkov are the exception: they scan the working tree,
the files that Git ignores included, so a new kind of secret file in the
checkout fails the local run until `config/lint/trivy.yaml` skips its path, and
`config/lint/.checkov.yaml` skips the output of the lint run itself, which
quotes what the scanners reported.

`scripts/run-pre-commit.sh` runs the configured
[pre-commit](https://pre-commit.com/) hooks
(`config/pre-commit/.pre-commit-config.yaml`) against all files, creating a
dedicated Python virtual environment on first run. Pass an argument to run a
different command inside that environment instead.

## Testing

- `test/scripts/prometheus-rules-test.sh`: validates the Prometheus alerting
  rule file with `promtool check rules` and runs the rule unit tests under
  `test/prometheus-rules/` with `promtool test rules`, from the Prometheus
  container image the monitoring backend runs: the `prometheus` stage of the
  dependency updates helper Dockerfile, the single pin that Dependabot bumps and
  the node role renders into the compose files. The `Test Prometheus rules` CI
  workflow runs it on every change to the rules, the tests, the script, or the
  pin. The tests hold one file per rule group, and every rule has a firing case
  asserting its labels and annotations, and a non-firing case (below the
  threshold, or before the `for` duration elapses). The script enforces both
  before running promtool: it fails, naming the rules, when a rule has no test
  case, when a test names a rule the file does not define, or when a rule has no
  case with `exp_alerts: []`. Conventions, verified against promtool 3.15.0:
    - `rule_files` paths resolve relative to the test file, not to the working
      directory.
    - Keep `evaluation_interval: 1m`, the deployed Prometheus value: a `for`
      duration is counted in rule evaluations at that interval, while the
      per-group `interval` only spaces the input samples (groups with 30 s, 2 m,
      and 5 m intervals all fired a `for: 10m` rule at 10 minutes). Keep the
      sample interval within the 5 minute lookback for rules with a `for`
      clause, or the series goes stale between samples and the pending alert
      resets (6 m and 10 m intervals never fired it); rules without one may use
      coarser samples evaluated at sample timestamps. A `for` hold counts from
      the first evaluation where the expression holds, and a range function
      returns the mean of the samples present, so an `avg_over_time(...[30m])`
      rule with `for: 15m` fires at 15 minutes in a test whose series starts
      true, not at 45: put the non-firing case before the `for` duration.
    - `AxN` in `values` emits N+1 samples (the value, then N repeats), so a
      transition written as `0x2 1x2` happens at the third sample, not the
      second.
    - The test clock starts at the Unix epoch, so staleness rules built on
      `time()` take a sample value of `0` and an `eval_time` equal to the age to
      test.
    - `exp_annotations` must match the rendered annotations exactly, with the
      `>-` folded descriptions on one line, and `{{ $value }}` renders the
      evaluated number. `increase()` and `delta()` extrapolate to the range
      boundaries, so a counter that steps from 0 renders an integer (the start
      extrapolation is capped at zero) while one that steps from a non-zero
      baseline renders a long float: start such counters at 0, or keep `$value`
      out of the assertion.
- `test/scripts/alertmanager-templates-test.sh`: renders the Telegram message
  template of the monitoring backend with `amtool template render`, from the
  `alertmanager` stage of the same Dockerfile, for every case under
  `test/alertmanager-templates/`, and compares each result with the case's
  `.expected` file. A case is the
  [data of one notification](https://prometheus.io/docs/alerting/latest/notifications/#data)
  as JSON. The script renders HTML, the parse mode of the receiver, in a time
  zone that is one hour ahead of the UTC start times of the cases, so the
  expected texts prove the conversion. After a change to the template or to a
  case, write the expected texts again and review them with `git diff`:

    ```shell
    UPDATE_EXPECTED_FILES=true test/scripts/alertmanager-templates-test.sh
    ```

    The `Test Prometheus rules` CI workflow runs the script on every change to
    the template, the cases, the script, or the pin. The render does not show
    how Telegram displays a message, or whether it accepts the markup: a
    synthetic alert on a replica does, as the
    [monitoring guide](../operations/monitoring.md) describes.

- `test/scripts/docs-shape-test.sh [status-tables] [index-statuses] [todo-items] [word-count]`:
  runs the named checks of the [documentation guide](./documentation.md) on the
  documentation sources, or all of them when none is named (no dated
  `Fully Implemented` status row; each status in the specs index follows from
  its specification's status table; no todo item or sub-item over ten lines of
  its own text), then prints the word change of each changed source against the
  last commit, read from the working tree, other sessions' edits included.
  `word-count` alone runs no check. The lint script and the documentation
  workflow run all the checks.
- `test/scripts/build-python-venv-test.sh [requirements file]`: runs the shared
  `build-python-venv.sh` script twice against a temporary directory to check
  that it builds a virtual environment from a requirements file, skips an
  up-to-date one, and writes no pip cache; the `Test shell scripts` and
  `Test Python requirements files` CI workflows run it.
- `test/scripts/backup-secrets-test.sh`: runs a copy of
  `scripts/backup-secrets.sh` inside a fixture checkout, against local restic
  repositories, with cases that make its guards fire: a repository that was not
  initialized, an unchanged set, a restic command that fails at each step, a
  destination out of reach or pointed at another repository, a working copy or a
  pack file that differs from the snapshot, a path or a destinations file that
  is not usable, a Git worktree. A stand-in for the scripts that warn on exit
  checks that the warning fires for a changed set, stays silent where the backup
  is not configured, and leaves the exit status alone. No case covers a missing
  restic. It needs `restic` and `jq` from the `operations` Nix shell; the
  `Test shell scripts` CI workflow runs it in that shell.
- `test/scripts/run-openbao-test.sh`: runs a copy of `scripts/run-openbao.sh`
  inside a fixture checkout: the first run generates the material with the
  declared certificate (P-256, client authentication alone, ten years), a second
  run replaces nothing, and the guards fire: a Git worktree, a part that is
  missing beside the others (a clone that holds the certificate alone included),
  a key of another certificate, a file that is not a key or not a certificate, a
  seal key that is truncated, a link, a directory, or misnamed. A run with the
  recovery material as the whole set checks the exit warning. The temporary
  instance starts from snapshots of a store that the test builds, on the first
  free port pair among five from 18200: an outage drops its writes, a rebuild's
  snapshot holds them, after Enter and after an interrupt of the process group,
  and the guards fire: no snapshot or a link in its place, no `yes`, a port that
  is not a number or in use, no seal key, a server that exits, a snapshot that
  cannot be written (the kept storage then starts again), a run that writes
  during each save (a stand-in for `bao` on the `PATH` does), signals that keep
  coming during the stop, a snapshot of an undeclared seal key, one without the
  canary, and one that restores and seals the instance. A case with two seal
  keys checks which one is current, and one with a server that ignores the stop
  checks that the script waits for it. No case covers a missing tool, a
  termination or hangup signal on a rebuild, an interrupt during the start, a
  login that fails, an index that is not applied, a canary read that fails
  before the snapshot is applied, a rename of the snapshot that fails, or three
  seal keys. It needs `openbao`, `openssl`, and `jq` from the `operations` Nix
  shell, and `nix-instantiate`, and takes about three minutes on the
  workstation; the `Test shell scripts` CI workflow runs it in that shell.

## Provisioning and configuration

`scripts/bootstrap-host.sh` and `scripts/run-terraform.sh` depend on tools that
only the `operations` Nix development shell provides, so run them inside that
shell. See the [Nix development shells guide](./nix-dev-shells.md).

- `scripts/bootstrap-host.sh <hostname> <expected_mac>`: bootstraps a home lab
  host, validating that the target machine's MAC address matches the expected
  one before deploying. Hosts with a `disko.nix` are installed with
  `nixos-anywhere`; hosts without one (LXC containers) receive their
  configuration via `nixos-rebuild switch --flake --target-host`. A container
  created from a NixOS 25.11 template fails the switch to a 26.11 system with
  status 4, that system activated
  ([cause](./nix.md#the-upgrade-from-2511-to-2605)): restart it from its node
  (`pct reboot <id>`).
- `scripts/run-ansible.sh`: runs Ansible playbooks from `config/ansible` inside
  a purpose-built container. Select the playbook with
  `ANSIBLE_PLAYBOOK_FILE_NAME` and pass extra flags via
  `ADDITIONAL_ANSIBLE_FLAGS`, which the script expands through `eval`: quote an
  extra variable in single quotes inside the value (`-e '{key: [value]}'`), as a
  bare `{...}` value is split into words and fails the YAML parse. Pick the
  narrowest playbook for the change first: per-purpose playbooks under
  `config/ansible/playbooks/` exist alongside `home-lab-node.yaml`;
  `restore-workloads.yaml` restores a stack's state from a restic repository and
  is documented in the [backup operations guide](../operations/backup.md);
  `backup.yaml` converges the restic jobs of the backup role on every host that
  declares them; `update-os-packages.yaml` dist-upgrades the OS packages of the
  Debian hosts, one host at a time and behind the removal guard of the
  [OS package upgrades spec](../../architecture/os-package-upgrades.md), then
  reboots and verifies a host whose reboot-required flag is set, including a
  release upgrade prepared by the bootstrap playbook, as the
  [Linux administration notes](../operations/linux-administration.md#os-package-upgrade)
  describe; `gateway-dnsmasq.yaml` converges the DHCP settings of the gateway's
  dnsmasq (pool bounds, lease time, the DNS option, the LAN domain, and the
  reservations rendered from the inventory), keeps SSH password login and the
  Samba share of the gateway off, and sets the authentication method of its 5
  GHz radio (a change restarts the Wi-Fi), through the router's NVRAM over SSH,
  as the [Ansible development guide](./ansible.md) describes: it stays out of
  `main.yaml`, since the router is not a lab host, and needs the control
  machine's lab key in the router's authorized keys (Administration, System, in
  the web UI) before its first run; `boot-bare-metal.yaml` powers on the hosts
  that are off, through the BMC of those that declare one and with Wake-on-LAN
  packets, and waits for them, and stays out of `main.yaml` as well, so that a
  configuration run never powers a host on, as the same guide describes. The
  others (for example, `setup-disks.yaml` converges pools, datasets, mounts, and
  the `directories_to_create` list), and `main.yaml` chains all the playbooks,
  so tag-scoping it also runs the untagged tasks of every other role — on a host
  outside those roles' normal scope, the check run then predicts unrelated,
  possibly destructive changes. To scope a run to one workload stack on one
  host, combine the stack's tag with the `untagged` pseudo-tag (global, untagged
  initialization tasks must always run) and a host limit:

    ```shell
    ADDITIONAL_ANSIBLE_FLAGS="--check --diff --tags='monitoring-apt' --tags untagged --limit raspberrypi2.edge.lab.ferrari.how" \
      ANSIBLE_PLAYBOOK_FILE_NAME="home-lab-node.yaml" \
      scripts/run-ansible.sh
    ```

    Restic repositories are initialized by the backup role's read-then-act task
    only, never by the backup job: the task runs the job script with
    `RESTIC_ALLOW_INIT=true` through `systemd-run` when the repository's
    `config` file is absent and `findmnt --target` shows the repository path
    backed by a filesystem other than the root one; the job's unit refuses to
    run on the root filesystem for the same reason, and the script refuses an
    implicit initialization. A replacement host whose repository already exists
    on the share is therefore never re-initialized.

    Stack tags are the `fact_category` names declared in the
    `ferrarimarco_home_lab_node` role's `include-variables.yaml`. See the
    [Ansible development guide](./ansible.md) for how the role's tagging and
    enablement machinery works. The Docker Compose lifecycle tasks (image pulls,
    service starts, and the restarts that configuration changes trigger) carry
    the `always` tag so tag-scoped runs still execute them — their
    `molecule-notest` tag alone would deselect them, deploying changed
    configuration without restarting the services that read it; Molecule still
    skips them via `--skip-tags`.

    Always run with `--check --diff` first and review the predicted changes
    (watching for unexpected `state: absent` teardowns) before repeating the
    same command without those flags to apply.

    The script mounts `config/ansible` of the current directory, so a run reads
    the working tree, including other sessions' uncommitted changes under that
    path. Before an apply, check `git status` for such changes and, when there
    are any, run from a temporary worktree checked out at the reviewed commit,
    created as the [site development guide](./website-development.md) describes,
    by changing into it. The vault password file and the `vault.yaml` files are
    gitignored, so the worktree lacks them: hard-link them (`ln`) into the same
    paths under the worktree's `config/ansible` first, which keeps a single copy
    of the secret material. A hard link needs the worktree on the checkout's
    filesystem (a session scratchpad on the same mount qualifies); copy the
    files when `ln` fails with a cross-device error. Remove them together with
    the worktree. A session that works in a worktree of its own
    (`claude --worktree`) needs the same links for its playbook runs.

    Playbook runs and custom commands require a running SSH agent
    (`SSH_AUTH_SOCK`) holding the keys to connect to the nodes; the script
    forwards the agent socket into the Ansible container. The vault edit and
    view modes described below run `ansible-vault` only and do not need the
    agent. Shells that do not inherit the session environment (for example AI
    agent shells) must discover the socket and pass it explicitly: the user's
    agent listens at `/run/user/<uid>/openssh_agent` (an agent started by a
    login shell lands under `/tmp/ssh-*/agent.*` instead), verify the loaded
    keys with `SSH_AUTH_SOCK=<socket> ssh-add -l`, and prefix the invocation
    with `SSH_AUTH_SOCK=<socket>`. An agent that reports no identities needs the
    key added from the user's own shell, because the key has a passphrase.

    The script also wraps `ansible-vault` for vault file maintenance: neither
    the host nor the Nix dev shells provide `ansible-vault`. Set
    `ANSIBLE_EDIT_VAULT_FILE=true` to edit a vault file, or
    `ANSIBLE_VIEW_VAULT_FILE=true` to view one read-only. Both modes default to
    `inventory/group_vars/all/vault.yaml`; select a different file with
    `ANSIBLE_VAULT_FILE_PATH` (relative to `config/ansible`). An edit changes
    the secret files: on exit, in any mode, the script warns when they have no
    backup, as the `scripts/backup-secrets.sh` entry describes. For example, to
    list the key names a vault file defines without exposing secret values:

    ```shell
    ANSIBLE_VIEW_VAULT_FILE=true scripts/run-ansible.sh \
      | grep -oE '^vault[a-zA-Z_0-9-]*'
    ```

    The edit mode opens an existing file only, since `ansible-vault edit` reads
    the file first. Create a new vault file (the first secret of a host) with a
    custom command, from a terminal with the SSH agent set, as the script
    forwards the socket for every custom command:

    ```shell
    scripts/run-ansible.sh "ansible-vault create --vault-id home_lab_vault@/etc/ansible/home_lab_vault_password_file /etc/ansible/inventory/host_vars/<host>/vault.yaml"
    ```

    Never print decrypted vault values: pipe `ansible-vault view` output through
    a filter (as above) that only surfaces key names. The filter anchors on the
    `vault` prefix because all vaulted variables follow the `vault_*` naming
    convention, and the script's own log output shares the stream with the
    decrypted content.

    The script builds the Ansible container image on each run. To run an
    existing container image instead, set `ANSIBLE_CONTAINER_IMAGE_ID` to the
    container image to run, and `ANSIBLE_CONTAINER_IMAGE_SKIP_BUILD=true` to
    skip the build. The `Test Ansible collections, roles, playbooks` CI workflow
    uses these variables to build the container image once per job with the
    build cache that all the test jobs share. A Molecule run builds the
    `molecule` target under a tag with a `-molecule` suffix, so a test run and a
    playbook run never rebuild each other's image; before that suffix existed, a
    playbook run replaced the test image under a concurrent Molecule run
    (2026-10-22).

    To test a playbook with Molecule, set `ANSIBLE_TEST_DISTRO` to the container
    image of the test instance, `ANSIBLE_TEST_PLAYBOOK_NAME` to the name of the
    playbook to test, and pass the Molecule command to run:

    ```shell
    ANSIBLE_TEST_DISTRO="geerlingguy/docker-debian13-ansible:latest" \
      ANSIBLE_TEST_PLAYBOOK_NAME="bootstrap" \
      scripts/run-ansible.sh "molecule test"
    ```

    The test starts two privileged containers and removes them when the test
    completes: `instance`, with every stack on, the shape of the Debian workload
    hosts, and `proxmox`, with every Debian workload stack off and the settings
    of the Proxmox nodes group, the shape of the nodes, which exercises the
    disabled branches of the roles (absent states, stopped units, the package
    removal guard). Both are in the Proxmox nodes group, so the plays that
    target it run; the variables every instance needs are the scenario's
    `group_vars`, the stack flags and the per-host data its `host_vars`. The
    sequence runs the converge playbook in check mode on the fresh instances
    before the converge (Molecule's `check` action): the gate every production
    apply goes through, whose failures (a unit a predicted install did not
    create) no real run shows; the scenario's `prepare.yml` first refreshes the
    package lists and installs `openssh-server` and `python3-debian`, which the
    test image lacks and a host the installer set up and the playbooks reach
    over SSH has, so a first check against a fresh host needs `python3-debian`
    installed by hand. A playbook that needs more than that on the instances has
    a prepare playbook of its own, which the script selects by name, as the
    [Ansible development guide](./ansible.md#scenario-playbooks-named-after-a-playbook)
    describes. Molecule skips the tasks that have the `molecule-notest` tag:
    tests don't pull container images, don't start containerized services, and
    don't load kernel modules (the containers share the control machine's
    kernel).

    A full `main` run goes through every stack three times (check, converge, and
    idempotence) and takes about thirteen minutes (3, 7, and 3 minutes on
    2026-11-19; the
    [Ansible development guide](./ansible.md#where-the-time-goes) has the
    measurements). While iterating on one stack, scope the passes with
    `ANSIBLE_TEST_TAGS`, which takes the value of the `--tags` flag of a
    production run (the stack tag plus `untagged`, as the
    [Ansible development guide](./ansible.md) describes) plus
    `install-debian-packages`:

    ```shell
    ANSIBLE_TEST_DISTRO="geerlingguy/docker-debian13-ansible:latest" \
      ANSIBLE_TEST_PLAYBOOK_NAME="main" \
      ANSIBLE_TEST_TAGS="zigbee2mqtt,install-debian-packages,untagged" \
      scripts/run-ansible.sh "molecule test"
    ```

    The test instances start without the role's packages, and the package
    install task runs only when the run names that tag. Without it the converge
    fails at the first untagged task that needs a package (the locale
    generation, with `Is the package "locales" installed?`), and a unit whose
    dependencies a package brings (`python3-venv` for `monitoring-apt`) could
    not start either. A stack whose files land in a directory another stack
    creates needs that stack's tag too: `monitoring-backend` writes a textfile
    into the collector directory that `monitoring` creates, so scope it
    `monitoring-backend,monitoring,install-debian-packages,untagged`, or the
    copy fails with "Destination directory does not exist".

    Unset, the variable selects every task, which is what CI runs. Run the full
    unscoped test once before pushing: a scoped run does not exercise the other
    stacks' tasks, nor the tasks that consume the registered results of tasks
    the scope skipped.

    `molecule test` destroys the instances before and after its passes, so every
    run pays for their creation, the check pass, and the package installs. While
    iterating, keep the instances instead and run one action per invocation: the
    script keeps Molecule's record of the instances in
    `~/.cache/home-lab/molecule` (under `XDG_CACHE_HOME` when it is set), so an
    invocation continues where the previous one stopped.

    ```shell
    export ANSIBLE_TEST_DISTRO="geerlingguy/docker-debian13-ansible:latest"

    # Once: create, prepare, and converge the instances (7 minutes for main)
    ANSIBLE_TEST_PLAYBOOK_NAME="main" scripts/run-ansible.sh "molecule converge"

    # After each edit: converge again, with or without ANSIBLE_TEST_TAGS
    ANSIBLE_TEST_PLAYBOOK_NAME="main" scripts/run-ansible.sh "molecule converge"

    # At the end: remove the instances
    ANSIBLE_TEST_PLAYBOOK_NAME="main" scripts/run-ansible.sh "molecule destroy"
    ```

    A repeat converge of `main` takes about three minutes. The instances that
    `main` converged also take a narrower playbook, as a production host does:
    with `ANSIBLE_TEST_PLAYBOOK_NAME="home-lab-node"` a converge takes two
    minutes, and 20 seconds scoped to one stack (`zigbee2mqtt,untagged`, without
    `install-debian-packages`, since the packages are there), all measured on
    2026-11-19. `molecule idempotence` and `molecule list` continue the same
    way, and so does `molecule login --host instance` from a terminal, which
    creates the instances when there are none. `molecule check` does not: it
    runs a sequence of its own that destroys the instances before and after.

    Two limits come with kept instances. Molecule does not prepare them again,
    so a prepare playbook only runs on fresh ones, and it does not notice
    instances that changed behind its record: after removing the containers by
    hand, or to change `ANSIBLE_TEST_DISTRO`, run `molecule destroy` first. And
    a converge on instances that earlier converges changed proves less than a
    test: it skips the check pass on a fresh instance, and a file an earlier
    version of a role left behind can hide a task the role lost. The full
    `molecule test` before a push stays the verdict.

    The instances and their record belong to one checkout at a time: the
    instances have the same names in every checkout and worktree, and the record
    has one directory. The script writes the checkout that last used them to a
    file beside the record, and a command from another checkout stops with a
    message that names it, since it would run its own playbooks on that
    checkout's instances. `molecule test` and `molecule destroy` go through,
    because they start by removing the instances, and clear the file when they
    succeed. The container writes the record as root, so removing the directory
    takes a container
    (`docker run --rm --volume <parent directory>:/d alpine:3 rm -rf /d/<directory>`).

    One Molecule command fits on a machine at a time, whatever the checkout,
    since every command works on those instances: the container that runs it has
    a fixed name (`home-lab-molecule`), and the script exits with status 8 and a
    message when that container already runs, before it builds the image; a lock
    that the script holds while it runs gives the same answer to the second of
    two commands that start together. Wait for the run to finish, as for a lint
    run; a `molecule login` shell holds the name until it is closed.

    Both variables are required: `ANSIBLE_TEST_DISTRO` also switches the
    container image build to the target that contains Molecule, so a bare
    `scripts/run-ansible.sh "molecule test"` fails with
    `exec: "molecule": executable file not found`. A Molecule run needs no SSH
    agent: the script does not forward the socket when `ANSIBLE_TEST_DISTRO` is
    set.

- `scripts/run-terraform.sh`: iterates over the numbered Terraform service
  directories in `config/terraform` and runs `terraform init` and
  `terraform apply` for each one. Run
  `scripts/run-terraform.sh output <service> [<output-name>]` to print a
  service's outputs as JSON instead. The script needs `terraform` from the
  `operations` Nix shell. An apply changes the state, which is one of the secret
  files: on exit, outside the output mode, the script warns when they have no
  backup, as the `scripts/backup-secrets.sh` entry describes. Run it from the
  main checkout only: the state of each service is a local backend under
  `config/terraform/environments/backend/local` and the secret variable files
  sit under `config/terraform/environments`, all gitignored, so a Git worktree
  has none of them and a run there starts from an empty state. Reviewing and
  applying in two passes: with stdin closed (`</dev/null`) the stacks without
  changes complete and the first stack with changes prints its plan and aborts
  at the approval prompt; after reviewing that plan, a run with a single
  approval on stdin
  (`printf 'yes\n' | nix develop ./config/nix#operations --command scripts/run-terraform.sh`)
  applies that stack and still aborts at the next stack with changes, so nothing
  later is applied unreviewed. The approved run plans again, so compare its plan
  with the reviewed one before trusting the apply. The VM resources set
  `reboot_after_update = false` (the [VM spec](../../architecture/proxmox-vm.md)
  explains why): an apply that needs the guest powered off (a disk resize or
  move, a TPM device) fails, and a change Proxmox holds for the next start (the
  agent options) succeeds with a provider warning and stays pending until a
  deliberate reboot behind an Alertmanager silence
  ([monitoring operations guide](../operations/monitoring.md)). After every VM
  change, read the apply output for that warning and check the node with
  `qm pending <vmid>`. The workloads stack reads the installer ISO and the LXC
  template from `config/nix/result`: stage the images its state holds before
  every run, as the
  [LXC framework spec](../../architecture/proxmox-lxc.md#54-artifact-staging-for-terraform-proxmox-images)
  describes, since freshly built ones make the plan replace the NAS containers
  once the nixpkgs pin has moved.
- `scripts/backup-secrets.sh [backup | status | verify | run <destination> <restic arguments>]`:
  backs up the secret files of the checkout, all of which Git ignores (the
  Ansible vault password file and vault files, the Terraform secret variable
  files and local state, the ESPHome and zigbee2mqtt secrets, the bootstrap
  private key, the recovery material of the secrets store under
  `config/openbao/`), to one restic repository per destination. The developer
  token is left out: it is reissued, not restored. Nothing else holds these
  files, and the vault holds the passwords of the
  [lab's own backups](../../architecture/backups.md), so no copy of this set may
  depend on the lab alone. The script needs `restic` from the `operations` Nix
  shell (and `rclone` for a repository behind an rclone remote). It runs from
  the main checkout only and refuses a Git worktree, which holds at most the
  links to the vault files that a playbook run needs, and a checkout without the
  operator's key of the secrets store, such as a fresh clone, where a snapshot
  would lack the set. Its configuration is in `config/secrets-backup/`, which
  Git ignores as it does the secret files:
    - `destinations`: one destination per line, a name (lowercase letters,
      digits, hyphens) followed by the restic repository.
    - `password`: the password of the repositories, readable by its owner only.
      Keep a copy that needs neither this workstation nor a repository to read.
    - `extra-paths` (optional): absolute paths of secret files outside the
      checkout, one per line. A symbolic link is refused: list the file it
      names.

    The two lists are part of the set, so a restore brings them back. The
    password is not: a backup cannot hold the key that opens it.

    The modes:
    - `backup` (the default) writes a snapshot to every destination that has no
      record of the current set, and verifies it. The record is a digest of the
      set and of the repository, kept per destination under
      `~/.local/state/home-lab-secrets-backup/` and written once a snapshot is
      verified there, so a run with nothing to back up opens no repository and
      needs neither restic nor the network. The record is local: it does not see
      a repository that changed from elsewhere, which `verify` does. A
      destination that fails does not stop the others: the run exits with a
      non-zero status after the last one, and the next run tries it again.
    - `status` reads the same records and exits with a non-zero status, naming
      the destinations, when one has no record of the current set. It needs
      neither restic nor the network. `scripts/run-ansible.sh` and
      `scripts/run-terraform.sh` (outside its output mode) run it when they exit
      and print its report on standard error when it fails, without changing
      their own exit status; the warning stays silent in a checkout that has no
      `destinations` file, such as a Git worktree. They do not run the backup:
      the
      [backup operations guide](../operations/backup.md#back-up-after-a-change)
      has the commands.
    - `verify` reads every pack file of each repository
      (`restic check --read-data`), restores the latest snapshot into a
      temporary directory (under `$XDG_RUNTIME_DIR` when it is set), and
      compares it with the working copy file by file. `backup` does the same
      after each snapshot.
    - `run` passes its arguments to restic for one destination:
      `scripts/backup-secrets.sh run <destination> snapshots` lists the
      snapshots, and `run <destination> init` creates a repository, which
      `backup` never does on its own. The arguments may remove snapshots, so
      every use of `run` clears the record of its destination, and the next
      `backup` writes and verifies a snapshot there.

    The script itself never forgets or prunes a snapshot: the set is small.

- `scripts/run-openbao.sh`: operates the secrets store
  ([Secrets Management](../../architecture/secrets-management.md)) from the
  workstation. It runs from the main checkout only, inside the `operations` Nix
  shell, and warns on exit about a set without a backup, as
  `scripts/run-terraform.sh` does.
    - `recovery-material` generates what rebuilds the store
      ([recovery material](../../architecture/secrets-management.md#recovery-material))
      where none of it exists: the first seal key, as
      `config/openbao/seal-keys/<date>-<serial>.key`, named after its
      identifier, and the operator's key pair, the key as
      `config/openbao/operator-key.pem` and the certificate as
      `config/nix/certificates/operator.pem`, to commit. Git ignores
      `config/openbao/`, which `scripts/backup-secrets.sh` backs up. Where a
      part exists, the run generates nothing and fails on a part that is
      missing: a new seal key opens no storage, and a new key pair cannot log in
      where the certificate is registered. Every run then checks what exists,
      closes the modes of the directory and its keys to their owner, and fails
      on a seal key that is not a whole one and on a key that is not the
      certificate's.
    - `rebuild` and `outage` run the
      [temporary instance](../../architecture/secrets-management.md#the-temporary-instance)
      from `config/openbao/store.snap`, as that section describes. The run
      starts only once `yes` is typed, so a run with stdin closed is the review
      pass. It then prints `BAO_ADDR` and `BAO_CACERT` to export in the terminal
      of the runs, and serves until Enter, the end of its input, or an
      interrupt: end the runs first. The instance listens on `127.0.0.1`, port
      8200 and the next one; `OPENBAO_TEMPORARY_INSTANCE_PORT` moves it. Its
      storage and its listener's key are in a scratch directory under
      `$XDG_RUNTIME_DIR`.
    - A rebuild whose snapshot was not saved (the server exited, the file could
      not be written, a run kept writing) exits with status 12 and keeps the
      scratch directory, which a logout may empty. To save its writes, start
      `bao server -config=<directory>/config.json`, export `BAO_ADDR` and, as
      `BAO_CACERT`, the `listener.pem` of the directory, log in with the
      operator's certificate under `operator-admin`, run
      `bao operator raft snapshot save config/openbao/store.snap`, stop the
      server, and remove the directory.
    - The script ignores an interrupt while it waits for its server to exit. If
      the server does not exit, kill the process that `server.pid` of the
      scratch directory names, from another terminal, and the script finishes
      its cleanup.

## Documentation site

`scripts/run-mkdocs.sh` builds or serves the documentation sites with Material
for MkDocs. See [Develop and build the Home Lab site](./website-development.md).

## CI/CD tooling

- `scripts/run-renovate.sh`: runs Renovate locally.

## Miscellaneous

- `scripts/build-arduino-project.sh`: compiles an Arduino project for a given
  fully qualified board name (FQBN).
- `scripts/copy-data.sh <source-host> <source-directory> <target-directory>`:
  copies data from a remote host with rsync. Set `ENABLE_DRY_RUN=true` for a dry
  run and `ENABLE_CHECKSUM=true` to compare files by checksum.
- `scripts/common.sh`: shared helper functions and variables sourced by the
  other scripts; not meant to be invoked directly.
