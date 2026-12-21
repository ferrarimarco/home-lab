# Design Spec: Drift Detection

## Implementation Status

| Component / Feature                                       | Status      | Details                                                                                                                                                                                                             |
| :-------------------------------------------------------- | :---------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Run**                                                   | **Missing** | The script that starts every step and every check from the workstation and prints the verdict and the cost of each; its guide gains the figures as the steps land ([The run](#the-run)).                            |
| **Terraform plan step**                                   | **Missing** | A plan mode of `scripts/run-terraform.sh` that plans every numbered stack and applies nothing ([Terraform](#terraform)).                                                                                            |
| **Ansible check run step**                                | **Missing** | The check run of the playbooks from a tree at the compared commit, and the verdict on its recap ([Ansible](#ansible)).                                                                                              |
| **NixOS deployment read**                                 | **Missing** | The comparison of what comin reports on each NixOS host with the tip of the default branch ([NixOS](#nixos)).                                                                                                       |
| **Host checks on the Debian hosts and the Proxmox nodes** | **Missing** | goss with a test file that the node role renders, with the container check and the pending guest changes check ([Host checks](#host-checks)).                                                                       |
| **Scheduling and reporting**                              | **Missing** | A timer for each check of a host, the report of a failed one through the rules on failed units, the rule on a timer that stopped, the record of a complete run, and the injected fault ([Scheduling](#scheduling)). |

The rows are in the order of the rollout.

## Goal

The lab knows where it differs from what the repository declares. Every
comparison between the repository, what a host stores, and what runs on it has a
named mechanism, and one run that the operator starts makes the comparisons that
no rule and no timer makes.

## Scope

This specification covers how a difference between the lab and its declarations
is found and reported: the states that are compared, the contract of a check,
the run, and the scheduling. Out of scope:

- What is declared and how it is applied: the specification of each subsystem
  and the guides of each toolchain hold that, and the procedures that remove a
  difference.
- The definition of the alert rules: the
  [Monitoring Alerting specification](./monitoring-alerting.md) holds every
  rule, the ones that [the scheduling](#scheduling) of this page adds included.
- A declaration that stopped moving (a pin without updates, pending package
  upgrades): the
  [dependency updates guide](../guides/operations/dependency-updates.md) and the
  [OS Package Upgrades specification](./os-package-upgrades.md) hold it.
- A host or a service that stops answering, which the availability rules report.

## The states that are compared

| State     | What it is                                                                                                                                            |
| :-------- | :---------------------------------------------------------------------------------------------------------------------------------------------------- |
| Declared  | The default branch of the repository, with the untracked secret files of the main checkout                                                            |
| Stored    | What the last apply wrote: the files of a host, the configuration of a Proxmox guest, the system profile of a NixOS host, the settings of the gateway |
| In effect | What runs: the processes, the containers, the kernel, the QEMU process of a guest                                                                     |

Two things make them differ, and each has its own detector:

- **An unapplied change:** the repository moved and the host did not. Only
  something that holds the repository and the secrets can tell: the workstation
  for what Terraform and Ansible manage, and the host itself for a NixOS host,
  which fetches the repository.
- **A departure:** the host moved and the repository did not (an edit by hand, a
  restart that did not happen, a process that still holds what it read at its
  start). A check on the host can tell, at any time.

A check on a host reads its expected values from a file that the last apply
rendered ([The contract of a check](#the-contract-of-a-check)): it compares the
host with the declaration of that apply, never with the tip of the repository.
The steps of the run on the workstation are what compares a host with the tip.

## Undeclared state

Some state has no declaration: a setting made by hand in an interface that no
toolchain manages. Nothing can compare it. The page of its component says that
it is set by hand and how to set it again (the
[state outside the snapshots](./network-boot.md#consumer-raspberry-pi-re-provisioning)
of a re-provisioned host, the
[BMC account](../guides/operations/hardware.md#the-operator-account) of pve2),
and the todo item that would declare it is in the
[todo list](./README.md#specifications-to-write-and-todos). This page keeps no
list of it.

What nothing declares on a host that a toolchain manages is a departure, and a
check reports it where the host can list the whole class, as the
[container check](#host-checks) does for a container outside every declared
project.

## What is compared, and what is not

A comparison proves the state at the time it is made, and nothing between two of
them. It compares the lab with the repository, so it does not prove that a
declaration is the right one.

| Comparison                                                    | Mechanism                                                                                                                                                 | When                       | Proves                                                                                                                                                              | Does not prove                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       | Reported by                                                                                                                |
| :------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------- |
| The Terraform stacks against Proxmox                          | The [Terraform plan step](#terraform)                                                                                                                     | every run                  | no resource of a numbered stack differs from its declaration, whether the stack or the resource changed                                                             | a resource that no stack manages; a change that Proxmox holds for the next start of a guest                                                                                                                                                                                                                                                                                                                                                                                                          | the run                                                                                                                    |
| The playbooks against the hosts of the inventory              | The [Ansible check run step](#ansible)                                                                                                                    | every run                  | every task of `main.yaml` and of `monitoring.yaml` predicts no change on every host                                                                                 | what no task manages; what a module cannot predict in check mode ([check mode conventions](../guides/development/ansible.md#check-mode-conventions)); a file that a seed template rendered once and never renders again; a cloud-init snippet that differs from what the role would render, which the role prints without counting a change ([Proxmox administration notes](../guides/operations/proxmox.md#a-changed-cloud-init-snippet-provisions-the-vm-again)); that a process read a file again | the run                                                                                                                    |
| The gateway role against the settings of the gateway          | The [Ansible check run step](#ansible), on `gateway-dnsmasq.yaml`                                                                                         | every run                  | the settings that the [gateway role](../guides/development/ansible.md#the-gateway-role) manages are the declared ones                                               | a setting that the role does not manage                                                                                                                                                                                                                                                                                                                                                                                                                                                              | the run                                                                                                                    |
| The repository against the system that a NixOS host deployed  | comin, at every poll; the [NixOS deployment read](#nixos)                                                                                                 | continuously; every run    | the host fetched the default branch and activated what it builds; at a run, that the system of the tip is the deployed and the running one                          | that the host restarted into a system that needs a restart; a file outside the Nix store that was changed by hand                                                                                                                                                                                                                                                                                                                                                                                    | `CominFetchFailed`, `CominDeploymentFailed` ([NixOS deployments](./monitoring-alerting.md#611-nixos-deployments)); the run |
| The deployed system of a NixOS host against the running one   | `comin_need_to_reboot`                                                                                                                                    | every scrape               | the running kernel is the one of the deployed system                                                                                                                | anything on a container, which has no kernel of its own ([Nix development guide](../guides/development/nix.md#what-comin-does-with-a-change-that-needs-a-restart))                                                                                                                                                                                                                                                                                                                                   | no rule: an item of the [Monitoring and alerting](./README.md#monitoring-and-alerting) todo list                           |
| The installed packages of a Debian host against what runs     | The reboot-required flag                                                                                                                                  | every scrape               | no package upgrade waits for a restart of the host                                                                                                                  | a service that needs a restart of its own                                                                                                                                                                                                                                                                                                                                                                                                                                                            | `RebootRequired`, once the flag is seven days old ([node health](./monitoring-alerting.md#62-node-health))                 |
| The rendered compose files against the containers             | The container check, a [host check](#host-checks)                                                                                                         | every run                  | every service of every project that the host starts runs a container that Compose created from the rendered file, and no container is outside the declared projects | that a process read a file that changed since its start                                                                                                                                                                                                                                                                                                                                                                                                                                              | the run                                                                                                                    |
| The stored configuration of a guest against the running guest | The pending guest changes check, a [host check](#host-checks)                                                                                             | every run                  | Proxmox holds no change for the next start of a guest                                                                                                               | a cloud-init snippet that changed, which provisions the VM again at its next start ([Proxmox administration notes](../guides/operations/proxmox.md#a-changed-cloud-init-snippet-provisions-the-vm-again))                                                                                                                                                                                                                                                                                            | the run                                                                                                                    |
| A file against what its process loaded                        | The restart and reload entries of the node role, at an apply ([role architecture](../guides/development/ansible.md#role-architecture-data-driven-stacks)) | every apply                | an apply that completed restarted or reloaded the services that an entry names for a file that it changed                                                           | an apply that stopped between the file and the restart, since the next one finds the file unchanged; a file changed outside an apply; a file without an entry, such as a [provisioned dashboard](../guides/operations/monitoring.md#provisioned-dashboards)                                                                                                                                                                                                                                          | nothing                                                                                                                    |
| The BIOS settings file of pve2 against its firmware           | An export read by hand ([BIOS configuration](../guides/operations/hardware.md#bios-configuration-with-sum))                                               | when the operator makes it | the settings of the file are the current ones                                                                                                                       | a setting outside the file                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | nothing                                                                                                                    |

## The contract of a check

A check is a command. It exits with status 0 when what it reads matches the
declaration and with another status otherwise, and it prints every difference.
It reads its expected values from a file that the toolchain of its host renders
from the repository's declarations (the values that configure the hosts, the
inventory, the vault), so a check and the setting that it checks share one
source.

The command does not know what started it. The run starts it, over SSH on a
host, a test suite starts it on the host that it built when that host has what
the check reads, and a timer starts it unchanged ([Scheduling](#scheduling)).

A check asserts the target state, and lands once the lab is in that state: the
difference is removed first, then the check that reports its return lands. No
check and no expected value describes another state to keep a verdict clean. A
check that is added is run once where it must fail, with the fault injected,
before it counts.

Another specification can add checks to the test file of a host and steps to the
run. They follow this contract, and that specification says what each proves.

## The run

Once a month, the operator starts one script on the workstation, from the main
checkout, in the operations shell, with the lab key. Its first line names the
commit that it compares the lab with: the tip of the default branch as the
remote holds it. It does not start when the main checkout differs from that
commit under `config/terraform`, where the state of the stacks is, and it reads
everything else from a tree at that commit, so the work in progress of a session
is not compared. That tree gets the vault password file and the vault files as
the
[operational scripts guide](../guides/development/operational-scripts.md#provisioning-and-configuration)
describes for a worktree, and the script removes it when it ends.

It then makes each comparison in turn:

1. The [Terraform plan step](#terraform), on the workstation.
2. The [Ansible check run step](#ansible), on the workstation.
3. The [NixOS deployment read](#nixos), on every NixOS host.
4. The [host checks](#host-checks), on every host that has a test file.
5. The steps that another specification adds, in the place that it names.

The script uses the SSH client of the workstation, logs in to each host with the
user that the
[Linux administration notes](../guides/operations/linux-administration.md#reach-the-hosts)
name for it, and becomes root where a check needs it. The Ansible step logs in
as the inventory says, on the NixOS hosts too, which the inventory holds.

A failed step does not stop the run. The script ends with one line for each
step, with the host, the verdict, the duration, the CPU time, and the peak
memory, and exits with a status other than 0 when a step failed or did not
start. The run powers no host on: the checks of a host that does not answer do
not start, and the Terraform plan fails without both Proxmox nodes, so the
operator starts the run while every host is on.

The script starts each check of a host as a transient unit that hands the output
of the check to the SSH session, accounts its CPU time, and is unloaded when it
ends, whatever its result (`systemd-run --wait --pipe --collect` with
`CPUAccounting=yes`). `--wait` then prints the runtime and the CPU time of the
unit (systemd 257 on raspberrypi2), and a check that the run started and that
failed leaves no failed unit for the rules on failed units to report: the run is
what reports it. raspberrypi2 boots with the memory controller off
(`cgroup_disable=memory` on its kernel command line): no control group there has
a memory figure, and no unit there can take a memory limit. The steps on the
workstation start without a unit, and their lines hold the verdict and the
duration alone.

The operations guide of the run, which lands with the script, records the
figures of each run that changes them: they are what the
[scheduling](#scheduling) is decided from.

## Unapplied changes

### Terraform

A plan mode of
[`scripts/run-terraform.sh`](../guides/development/operational-scripts.md#provisioning-and-configuration)
plans every numbered stack with the variable files of its apply, and applies
nothing. It goes on after a stack with a difference, prints the plan of each one
that has any, and exits with a status other than 0 when a stack differs, when a
plan fails, or when a stack is skipped for a missing variable file.

The workloads stack reads the installer image and the container template from
the Nix build output, and a freshly built one makes its plan replace guests. The
step plans with the images that the state holds, staged as the
[LXC framework specification](./proxmox-lxc.md#54-artifact-staging-for-terraform-proxmox-images)
describes, and fails when they are not staged.

A plan is the only comparison of the stacks, and the run is the only thing that
makes it between two applies; the item on the Terraform state of the
[CI/CD](./README.md#cicd-infrastructure-as-code-and-gitops) todo list decides
whether plans get a schedule.

### Ansible

The step runs `main.yaml`, then the two converging playbooks that it does not
import, `monitoring.yaml` and `gateway-dnsmasq.yaml`, through
[`scripts/run-ansible.sh`](../guides/development/operational-scripts.md#provisioning-and-configuration)
in check mode with the differences, without a tag and without a host limit. The
playbooks that act instead of converging (the boot, the restore, the OS package
upgrade) are not part of it.

The step fails when the recap of a host counts a changed task, a failed task, or
an unreachable host. The script prints, for each host, the names of the tasks
that predicted a change, and never a difference: the log of the check run holds
rendered secrets, so the script writes it to a directory that the operator alone
reads and prints its path.

A removal that the check run predicts (`state: absent`) is a difference like any
other. The operator reads it in the log before any apply, as the
[check mode conventions](../guides/development/ansible.md#check-mode-conventions)
describe.

### NixOS

A NixOS host applies the repository by itself, and the rules on comin report a
fetch or an activation that fails. The run adds what those rules do not see. On
each NixOS host it reads the status of comin (0.13.0), which names the commit
and the branch of the generation that it last built, the system of that
generation, and the system of its last deployment. The read fails unless:

- the commit of the built generation is the commit of the run, from the default
  branch, so that no testing branch holds the host;
- the built system, the deployed system, and the running one (the target of
  `/run/current-system`) are the same store path.

A host that is still building the tip fails the read: the operator starts the
run once the hosts have deployed it.

## Host checks

[goss](https://github.com/goss-org/goss) reads a test file and compares the host
with it. The run starts it as root on each host, in its default format, which
prints the expected and the actual value of each failed check (0.4.10). It exits
with status 0 when every check passes and with status 1 when one fails (0.4.9
from Debian 13 and 0.4.10 from the pinned nixpkgs).

The node role renders the test file of the hosts that Ansible manages. No check
of this page runs on a NixOS host, so this page renders no test file there.

goss has no resource for the two facts of this page, so each is a command of the
lab's own that the test file runs:

| Check                 | Hosts                                      | What the command prints                                                                                                                                                                                                                                                                          | How goss makes it                           |
| :-------------------- | :----------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------ |
| Containers            | the Debian hosts that run Compose projects | each service of a project that the host starts (`start_containerized_services`) without a container in the running state; each running container whose Compose configuration hash is not the one of its service in the rendered compose file; each container that belongs to no declared project | a command, and an output that must be empty |
| Pending guest changes | the Proxmox nodes                          | each guest for which `qm pending` or `pct pending` prints a line that is not a current value                                                                                                                                                                                                     | a command, and an output that must be empty |

- Compose labels each container with the hash of the service configuration that
  created it (`com.docker.compose.config-hash`), and
  `docker compose config --hash '*'` prints the hash of each service of a file:
  the two are equal for a service that needs no recreation (Compose 5.8.1 on
  hl01). The hash covers the image reference, so a pin that an apply rendered
  and that no container runs yet is a difference.
- `qm pending` and `pct pending` start every line of a guest without a held
  change with `cur` (pve-manager 9.3.1 on pve1).
- The Molecule test starts no container and has no guest (it skips the tasks
  that pull the images and start the projects), so the test file that it renders
  leaves both checks out. Each command has a script test with stubbed tools,
  beside the injected fault of [the contract](#the-contract-of-a-check).
- An output that must be empty is `stdout: ""`. An empty list (`stdout: []`)
  asserts nothing and passes whatever the command prints (seen with goss
  0.4.10).

A fact that an exporter already has as a series is reported by a rule, as the
restart of a host is. A fact that the lab would have to write a reader for is a
check.

## Scheduling

No check runs by itself: the figures of the runs decide the cadence of each
check, the host that runs it, and the limits of its unit. What does not depend
on them:

- A timer starts the command of a check as the run does.
- No timer starts the steps of the workstation.
- A unit that fails is reported by the rules on failed units of the
  [Monitoring Alerting specification](./monitoring-alerting.md#62-node-health),
  `SystemdUnitFailed` and `SystemdUnitFailingRepeatedly`. The journal of the
  unit holds what the check printed. A check adds no series and no rule for its
  verdict, so every verdict is a warning, whatever it concerns.
- A check reports this way only on a host with a node exporter.
- Those rules do not see a timer that stopped. A rule on the last trigger time
  of the checks' timers (`node_systemd_timer_last_trigger_seconds`) reports it.
- A run in which every step started and passed leaves a record on each
  monitoring host, where a unit on a timer fails on a record older than 40 days,
  the threshold of the restore drill. That unit lands with the first record.
- Once a check is scheduled, a run injects one fault: a scratch container
  outside every declared project, on a host with the container check. The script
  reads the sum of the Telegram notification counters of both replicas, starts
  the checks of that host, and waits until their alert is active and the sum
  rose; the operator confirms the message. Then it removes the container, starts
  the checks again, and waits until the alert resolves. An alert that stays
  silent fails the run, and the script removes the container however the run
  ends.

## Assumptions the rollout verifies

- A check run of `main.yaml`, of `monitoring.yaml`, and of
  `gateway-dnsmasq.yaml` on a converged lab predicts no change. A task that
  predicts one on every run is corrected before the step counts.
- The plan mode writes no state file, so a run does not make the secrets backup
  due.
- `qm pending` and `pct pending` print a line that does not start with `cur` for
  a guest with a held change: a scratch guest with one shows it.
- A change of the cloud-init settings of a VM shows in `qm pending`. If only
  `qm cloudinit pending` lists it, the check reads both.
- A check that failed in a transient unit of the run leaves no unit in the
  failed state.
- A service whose definition changed in the rendered file without a recreation
  has a hash that differs from the label of its container.
- The status of comin names a testing branch as it names the default one.
- The check run of every playbook ends within a run: the first runs measure it.
- Samples of the resident size of a check's processes are enough to size the
  checks on raspberrypi2, where no control group has a peak. The alternative is
  the memory controller on that host.

## Rejected alternatives

- Collectors of the lab's own that export facts, with a rule for each difference
  from a declared series: a collector, a rule, and two test cases for each fact
  and for each stale result, where goss gives the verdict and the rules on
  failed units report any check that a timer runs.
- The test file kept on the workstation and sent to goss on the host
  (`goss --gossfile -`): the test suites and a timer need the file on the host.
- [osquery](./software-candidates.md#security-identity-and-secrets) in place of
  goss: it reads the same facts through its tables and gives no verdict.
- A check run of the playbooks on a schedule, from a host that is always on: it
  puts the vault, the repository, and the lab key on that host, which the
  workstation already holds.
- A metric of the age of the last Ansible apply: it measures time, and fires on
  a host that has nothing to apply.
- The commit of the last apply recorded on each host and compared with the tip:
  a commit that changes nothing for a host differs all the same, and telling the
  two apart needs the check run.
- Each comparison left to its tool's own command, with no run: a difference
  shows only when someone happens to run the tool.
- A host that is off skipped by the run: it stays uncompared while every run
  passes.
- A host that is off powered on by the run: when a host starts and stops is the
  operator's decision, made through the
  [boot role](../guides/development/ansible.md#the-boot-role), and the run would
  need the silences and the shutdown that follow it.
- A fault injected for every check at every run: each check already fails once
  when it lands, and every fault disturbs a host while it lasts.
- A list of the undeclared state on this page: it restates what the page of each
  component holds, and nothing keeps it in step with them.
