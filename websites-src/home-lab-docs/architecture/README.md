# Home lab architecture

This section describes the architecture of the home lab: one design
specification per subsystem, whose status table tells design from reality, the
reference pages beside them, and the todo list for the whole lab.

## Direction

NixOS is the end state of every guest: a new workload is a NixOS module on a
NixOS guest, and a workload on a Debian host moves when it next needs a
substantial change. Ansible and Debian stay for the Proxmox nodes, and for the
Raspberry Pis until [their item](#host-configuration) decides.

## Specifications Directory Index

| Specification                                                               | Description                                                                                                                                                                                                                                                                       | Current Implementation Status |
| :-------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :---------------------------- |
| [**Home Lab Bootstrapping**](./home-lab-bootstrapping.md)                   | Global VM installation infrastructure: Nix-native custom installer ISO, secure bootstrap key loading with Git-tracking guardrails, and `nixos-anywhere`.                                                                                                                          | **Fully Implemented**         |
| [**NixOS VMs on Proxmox**](./proxmox-vm.md)                                 | Reusable framework for NixOS VMs: the `proxmox-vm` role, host structure with Disko layouts, and the Terraform VM provisioning pattern.                                                                                                                                            | **Fully Implemented**         |
| [**Declarative Integration Testing**](./declarative-integration-testing.md) | Design of the NixOS test generator framework (`make-test.nix`), dynamic test discovery, and parallel GHA matrix CI pipeline.                                                                                                                                                      | **Fully Implemented**         |
| [**NixOS LXC Containers on Proxmox**](./proxmox-lxc.md)                     | Reusable framework for NixOS LXC containers: the `proxmox-lxc` role, `system.build.tarball` templates, and the Terraform provisioning pattern.                                                                                                                                    | **Fully Implemented**         |
| [**NAS LXC Container**](./nas-lxc-container.md)                             | NixOS LXC containers on each Proxmox node exposing host ZFS datasets as SMB shares via bind mounts, plus the Syncthing service. Builds on the `proxmox-lxc` framework.                                                                                                            | **Partially Implemented**     |
| [**Monitoring Alerting**](./monitoring-alerting.md)                         | Prometheus Alertmanager in the monitoring backend stack: Telegram notification routing, the severity model, the alert rules catalogue, and the highly available backend pair.                                                                                                     | **Fully Implemented**         |
| [**Network Boot Service**](./network-boot.md)                               | Boot server on hl02 that network-boots any lab host on demand through a per-host toggle: the Raspberry Pi path (proxy DHCP and TFTP) now, x86 PXE deferred, the vendor image over NFS as the first payload, and Raspberry Pi re-provisioning as the first consumer.               | **Partially Implemented**     |
| [**Backups**](./backups.md)                                                 | Restic backups of the workload state on the Debian hosts: one repository per host on the NAS share, the declared-coverage model, and the verification ladder from structural checks to the monthly restore drill; and the backup of the checkout's secret files, outside the lab. | **Partially Implemented**     |
| [**MQTT Broker**](./mqtt-broker.md)                                         | The Mosquitto broker for the smart home workloads as a NixOS module on hl02: the `mosquitto` role, its integration test check, the TCP probe, and the cutover from the raspberrypi2 Compose stack.                                                                                | **Fully Implemented**         |
| [**OS Package Upgrades**](./os-package-upgrades.md)                         | One reviewed run of the OS packages playbook that upgrades a Debian host, reboots it when needed, and verifies it: the removal guard, the downtime silences, and the guest and pool checks on the Proxmox nodes.                                                                  | **Partially Implemented**     |
| [**Google Account Backup**](./google-account-backup.md)                     | A copy on pve2 of what the household's Google accounts hold, fetched with read-only credentials: the scheduled Takeout exports and their pull from Drive, the Drive mirror, the mail backup, and their restic copy.                                                               | **Missing**                   |
| [**Network Stack**](./network-stack.md)                                     | The lab's DNS and addressing design: Unbound and CoreDNS as a resolver pair on hl02 and pve2 behind a VRRP address, the static address plan, and the staged route that moves the router's LAN domain to a client zone.                                                            | **Partially Implemented**     |
| [**Photo Library**](./photo-library.md)                                     | The household's photos and videos in an Immich server on a NixOS container on pve2: the Google Takeout exports and their checks, the phone backup, the restic copy on a second disk of pve2, and the offsite copy.                                                                | **Partially Implemented**     |
| [**ZFS Dataset Replication**](./zfs-replication.md)                         | A second copy of chosen ZFS datasets on another Proxmox node, pulled by the node that holds it: sanoid snapshots, a syncoid pull that survives the pulling node being off, a read-only replica with a short history, and its rules. The media library is the first dataset.       | **Fully Implemented**         |
| [**Secrets Management**](./secrets-management.md)                           | OpenBao as the one store of delivered secrets: a NixOS container on pve1 that unseals unattended, certificate logins scoped per host and for provisioning, delivery to Ansible, Terraform, and the NixOS hosts, and the temporary instance and snapshots that rebuild it.         | **Partially Implemented**     |
| [**Drift Detection**](./drift-detection.md)                                 | How a difference between the lab and what the repository declares is found and reported: the states that are compared, the comparison of each toolchain, the run that the operator starts from the workstation, the host checks, and their scheduling.                            | **Missing**                   |

## Reference pages

Pages that live beside the specifications without being one (no status table, no
row in the index):

- [Software candidates](./software-candidates.md): the software considered for
  each need of the lab, in use or candidate.
- [References](./references.md): external articles and directories behind the
  lab's choices.

## Specifications to write and TODOs

This section is the centralized list of future work and todo items for the whole
home lab; specifications carry no future work sections of their own. Items are
grouped by theme, and stay here until they are implemented and reflected in the
relevant specification, or explicitly discarded. The software considered for
each need, in use or candidate, is tracked in
[Software candidates](./software-candidates.md): only active evaluations become
items here. An item is work with a next step: a decision that has been taken
leaves the list once the owning specification records it, and an undated idea
with no first step waits in the [Ideas](#ideas) subsection until it gets one.

### Current focus

The items being actively worked toward, in priority order (data-loss and
reliability risks first, then security exposure, then automation):

- The photo library rollout ([Backup](#backup)).

### Bootstrapping and provisioning

- **Manual steps left in the provisioning of a new host**: copy the ESPHome
  secrets; configure the Ansible Vault password file and the per-host vault
  files; configure the SSH keys; join the host to the tailnet (`tailscale up` is
  interactive, one run per node; the
  [NAS spec](./nas-lxc-container.md#134-node-identity-and-joining) records the
  deferral and the candidates); run Ansible; run Terraform (networking; the
  storage stack is applied on both nodes).
- **Cold-start runbook (2026-12-14)**: no guide gives the order that rebuilds
  the lab from a blank workstation: the item above lists the manual steps
  without one, and the
  [bootstrapping spec](./home-lab-bootstrapping.md#34-provisioning-and-installation-lifecycle)
  covers one NixOS VM. First step: write the order as a provisioning guide, from
  the workstation's own setup to the last guest, with the first run of the
  [Secrets Management](./secrets-management.md#the-temporary-instance) spec in
  its place; then rehearse it on a scratch guest and give each step that stays
  manual an item.
- **One declaration for the users and their keys (2026-12-14)**: the NixOS
  `common` role declares the login user and takes its keys from the flake, and
  the bootstrap role of Ansible authorizes a key for its own user on the Debian
  hosts and the nodes. First step: list, host by host, where the users and their
  authorized keys come from, then choose the one file that both toolchains read.
- **x86 network boot with a NixOS installer (2026-12-14)**: the "x86 PXE boot
  path" row of the
  [Network Boot Service status table](./network-boot.md#implementation-status)
  is deferred, so the first installation of an x86 host starts from a USB drive.
  First step: choose the payload, the NixOS netboot installer with the host's
  Disko layout, and the host that proves it. Blocks: the second server instance
  of the follow-ups below.
- **A staging set of guests (2026-12-14)**: only the live guests exercise the
  Terraform stacks, the bootstrap script, and the configuration of the nodes, so
  a change to them runs for the first time on the lab itself. First step:
  declare one scratch VM and one scratch container, rebuild them from nothing
  through the usual scripts, and record every step that was not unattended.
- **Network boot service follow-ups**, per the
  [Network Boot Service](./network-boot.md) spec:
    - A second server instance, so that pve1 and hl02 are covered too, under the
      constraint on two responders that [Coverage](./network-boot.md#coverage)
      states. First step: choose its host, since pve2, where the spec places it,
      does not run around the clock
      ([host power guide](../guides/operations/host-power.md#pve2)). Depends on:
      the x86 PXE path (deferred, see the spec).
    - Declared rescues beside the toggle command (deferred on 2026-11-05): the
      "Declared rescues" row of the spec's status table; then decide whether the
      command path stays beside the flag or the flag replaces it (the
      [design](./network-boot.md#declared-rescues-deferred) has the costs).
    - Documentation: the SD card recovery path for a Raspberry Pi that cannot
      network-boot (a lost bootloader configuration, or pve1 down), which the
      spec cites as part of a provisioning guide and no guide holds yet.

### Issues to solve

- **Errors in the journal of a boot, host by host (2026-11-30)**:
  `journalctl -b -p err` lists error lines on every host but hl02 (hl01 14, pve1
  13, nas-pve2 9, raspberrypi2 6, pve2 2, and 279 on nas-pve1, nearly all from
  the nmbd item under [NAS](#nas)), so a new error does not stand out. On hl01
  ten are `shpchp` lines for five PCI bridges of the VM, from a driver built
  into Debian's kernel (no module to blacklist), and one is the `snd_hda_intel`
  line that the VM role removed from hl02. First step: on hl01, sort the lines
  into fixed by configuration, harmless and filtered, and real; then the same on
  each other host, with an item for each real one.
- **Recurring cam-3 ffmpeg VAAPI decode crashes on hl01** (about 11 per hour:
  `Failed to sync surface` then `hwdownload` failures; they persist over RTSP
  TCP, so stream transport corruption is ruled out). Hardware acceleration stays
  enabled by decision (2026-09-23): the Frigate watchdog recovers capture each
  time and the Frigate alert rules watch for lasting degradation. Angles: Intel
  media driver and kernel versions, the camera sub-stream H.264 parameters,
  Frigate and ffmpeg updates.
- Frigate doesn't restart because the cam3 name is not yet available. Restart it
  manually from the Frigate UI.
- Home Assistant doesn't connect to Zigbee2MQTT and Telegram (DNS error):
  `/etc/resolv.conf` is empty. Need to wait for the host network to be ready?
- **Budget the hl01 root disk**: Frigate's storage maintainer frees recordings
  only when the free space drops below one hour of camera bandwidth (about 1.8
  GB), so the free space oscillates around that floor, which on a 38 GB disk
  matched the 5 percent `NodeFilesystemSpaceCritical` threshold and made the
  alert flap (2026-10-04, fixed by growing the disk to 64 GB). Size the disk for
  retention days times daily recording volume (about 1 GB per day) plus the
  Prometheus TSDB growth under its 60-day retention, and resize before the
  headroom shrinks to that floor.
- raspberrypi2 stability follow-ups (the
  [stability notes](../archive/raspberrypi2-stability-issues.md) record the
  episodes):
    - Optionally prove the hardware watchdog recovery path end-to-end with a
      deliberate kernel crash (`echo c > /proc/sysrq-trigger`): the host should
      self-reboot within the 15 second timeout. Schedule it consciously, since
      it has the usual unclean-shutdown cost.
    - **Runtime watchdog drop-in order (2026-12-22)**: the OS file
      `40-rpi-enable-watchdog.conf` sorts after the role's
      `10-runtime-watchdog.conf`, so the timeout in effect is 1 minute, not the
      declared `systemd_runtime_watchdog_seconds`
      (`systemctl show --property RuntimeWatchdogUSec`). Render the role's
      drop-in under a name that sorts last, remove the old file, and check that
      the arming task of `tasks/systemd-watchdog.yaml` no longer re-executes
      systemd on every run, a change that the
      [Ansible check run step](./drift-detection.md#ansible) would report each
      time. Do it before the recovery proof above, whose timeout it changes.
    - Prune the unreferenced `vault_raspberrypi2_monitoring_nut_*` variables
      from the raspberrypi2 Ansible vault (NUT moved to pve1; the host_vars
      references were removed on 2026-09-14).
- **ONT hang and power cycle (2026-11-04)**: the ZTE ONT hangs in a state that
  only a power cycle clears, and a smart plug is its only remote recovery lever.
  The design to assess and its failure modes are in the
  [ONT notes](../archive/ont-connection-instability.md#remote-power-cycle-design-to-assess).
  First step: find out whether the ONT sits on one of the studio plugs today.
  Depends on: the WAN check telling an ONT hang from an ISP outage
  ([Networking](#networking)).
- **The guest agent check of the host tests has two gaps (2026-11-30)**: the
  test VM module of nixpkgs enables `services.qemuGuest` in every test VM
  (`virtualisation.qemu.guestAgent.enable` in `qemu-vm.nix`), so a container's
  test asserts a unit the deployed container never runs. The check also waits
  only for the unit to be active, which an agent that exits and restarts at once
  is on every cycle (`Restart=always`, `RestartSec=0`), and nothing asks the
  agent to answer. First step: assert the agent only on hosts that enable it in
  their own configuration, and `NRestarts=0` after the wait; then run the
  nas-pve2 and hl02 tests
  (`nix build ./config/nix#checks.x86_64-linux.host-nas-pve2-test --no-link -L`).
- **A reload signal stops a Compose service that the same run restarted
  (2026-12-22)**: in the node role's
  `tasks/invoke-system-wide-configuration-handlers.yaml`, "Reload Docker Compose
  services" skips only a project that the run started, so a project that
  "Restart Docker Compose services" restarted still gets the `SIGHUP`. A process
  that has not installed its handler yet exits with status 129 and stays down
  (`InstanceDown` reports a monitoring backend's Prometheus). First step: skip
  the reload of an item whose project the run restarted, proven by an apply that
  changes a restart entry and a reload entry together, since Molecule skips both
  tasks. Until then, read `docker compose ps` after an apply of a stack.

### Reliability and resilience

- **raspberrypi2 root filesystem stall watchdog (postponed 2026-10-13)**: the
  armed hardware watchdog only resets a hung kernel, while the host's failure is
  a root I/O stall that PID 1 survives. The reviewed design and the reason for
  the postponement are in the
  [stability notes](../archive/raspberrypi2-stability-issues.md#root-filesystem-stall-watchdog-design).
  Depends on: a reproducible trigger for the stall, to be designed with the UAS
  quirk ([Host configuration](#host-configuration)). Until then a stall means a
  power cycle.

### Security

- **Secrets management rollout (2026-12-28)**: the rows of the
  [Secrets Management status table](./secrets-management.md#implementation-status),
  in order. Before a row, prove what it rests on, on scratch instances and a
  scratch container, as the sub-items list. Depends on: the seal key item below,
  for its Ansible reads row. Blocks: under
  [Monitoring and alerting](#monitoring-and-alerting), the agent login item,
  until its NixOS delivery row; under [Backup](#backup), the photo library
  administrator item, and under [Host configuration](#host-configuration), the
  hl01 workloads item, until its NixOS delivery row.
    - First start: the server logs
      `unknown or unsupported field enable-certificate-logins` for the request
      of that name in `first-start.nix` (`journalctl --unit=openbao.service` in
      the host test) and initializes all the same; read the self-initialization
      fields of the OpenBao version in use and settle whether the server ignores
      the request or the warning is noise.
    - Ansible reads: the `community.hashi_vault` plugins read from OpenBao
      2.7.3, and write to it for the migration playbook; the Ansible container
      reaches the server, and the temporary instance over the host's network.
    - Terraform reads: an ephemeral input variable configures the `bpg/proxmox`
      provider and leaves no trace in the plan or in the state.
    - NixOS delivery: the agent leaves the rendered files in place when the
      server is unreachable, at its start and later, and a unit starts from them
      with the server stopped.
- **A Let's Encrypt certificate for the listener of the secrets store
  (2026-12-20)**: the listener's certificate is self-signed, so it is committed
  for the clients to verify, and committed again when its key is lost; the
  [Secrets Management](./secrets-management.md#certificates) spec says why the
  certificates are committed. First step: decide how the store's host gets the
  DNS provider's token for the DNS challenge without reading it from the store,
  and whether the certificate names the host or a wildcard, since the names of
  issued certificates are public.
    - The client: the listener's own ACME client documents the HTTP and TLS-ALPN
      challenges alone (OpenBao 2.7.3), which a server that the internet does
      not reach cannot answer, so a client of its own writes the certificate
      file.
    - The login certificates: with the listener's out of the repository, decide
      whether the operator's and the hosts' stay committed, against the
      alternatives of that section.
- **Bind the seal key of the secrets store to pve1's TPM (2026-12-23)**: the key
  file sits in plain text beside the storage, so the seal stops neither the
  node's root nor a copy of both directories, as the
  [Seal section](./secrets-management.md#seal) states, and the store must not
  hold the lab's secrets before it does. First step: decide where the key is
  unsealed (on the node before the container starts, or in the guest with the
  TPM device passed through) and prove it on a scratch container; pve1 has a TPM
  2.0 and lacks the libraries that `systemd-creds` needs
  (`systemd-analyze has-tpm2`). Blocks: the secrets management rollout above,
  its Ansible reads row.
- **A message for a server of the temporary instance that does not exit
  (2026-12-22)**: `scripts/run-openbao.sh` waits for its server without a
  message, and only its
  [guide entry](../guides/development/operational-scripts.md#provisioning-and-configuration)
  holds the recovery step, which belongs in the
  [tool's own message](../guides/development/documentation.md#code-before-prose).
  First step: print the step when the wait begins, assert it in the case of
  `test/scripts/run-openbao-test.sh` on a server that does not exit, and cut the
  guide's paragraph.
- **Seal key rotation without a root key rotation (2026-12-19)**: the rotation
  of the [Secrets Management](./secrets-management.md#seal) spec needs a root
  key rotation because of an
  [upstream defect](https://github.com/openbao/openbao/issues/3996), whose fix
  has the milestone 2.8.0. First step: on a release with the fix, restart a
  scratch instance with the old key as the previous one, then with the new key
  alone; if it opens, remove the second step from the Seal section and the root
  key rotation from the admin login. Waits on: an OpenBao release with the fix
  in the nixpkgs pin of `config/nix`.
- **NixOS hardening, in order of intrusiveness**: trust the Tailscale interface
  in the NixOS firewall on the hosts that join the tailnet (the firewall itself
  is on for every NixOS host); harden each service unit with the systemd
  sandboxing directives (ProtectSystem, ProtectHome, NoNewPrivileges, the
  ProtectKernel family), using `systemd-analyze security` as the yardstick;
  audit every `execve` with the kernel audit subsystem and ship the logs off the
  host; strip the default packages. Later options: an ephemeral root with opt-in
  persistence (impermanence or preservation), and `noexec` on every mount except
  the Nix store, which can break Nix builds and needs a break-glass path back.
- **Require a hash for the downloads of the Proxmox role (2026-12-22)**: the
  preflight checks of the node role reject a download without a SHA-256 or a
  SHA-512 hash, while the Proxmox role passes the `checksum` of each entry of
  `images_to_download` to the module as it is, and its commented example gives
  the address of a checksum file, which pins nothing. The list is empty. First
  step: the same assertion in the Proxmox role, with a rejected entry in its
  verify playbook, and the example rewritten with a hash.

### CI/CD, infrastructure-as-code, and GitOps

- Publish the artifacts that GitHub Actions already builds (the Proxmox images
  and the NixOS host configurations, in the Nix workflow), and later build them
  in a self-hosted pipeline (Gitea or Forgejo) once one exists, so consumers
  fetch pinned artifacts instead of depending on a local build. Related: the
  automated template upload item ([NAS](#nas)).
- Compose: replace FlareSolverr's anonymous `/config` volume (a browser cache
  that its image declares, the only volume in the fleet as of the 2026-10-10
  audit) with a declared bind mount or `tmpfs`, so every stack keeps its state
  in the two backed-up trees the [Backups specification](./backups.md) names.
- Terraform:
    - **Bring the Cloudflare configuration under Terraform (2026-10-19)**:
      Cloudflare is the authoritative name server for the root zone
      (`ferrari.how`), configured by hand in its dashboard today. Manage the
      zone and its records with the
      [Cloudflare provider](https://registry.terraform.io/providers/cloudflare/cloudflare/latest/docs/resources/zone)
      in a numbered stack under `config/terraform/`, with the API token in an
      untracked tfvars file per the secrets policy, and start with a
      `terraform import` of the existing zone and records so the first apply
      changes nothing.
    - **Terraform state off the workstation, and plans on a schedule
      (2026-12-14)**: the state of every stack is a local file of the secret
      files set, and no workflow runs Terraform, so a drift shows only at the
      next run by hand. First step: choose the backend, for which the bucket of
      the Google Cloud environment item below is the first candidate, and move
      one stack to it; then a scheduled plan that reports a difference, which
      the [Drift Detection](./drift-detection.md#terraform) run makes by hand.
    - **Redesign the Terraform stacks for an unreachable node (2026-12-22)**:
      every stack configures a provider per node, so a single unreachable node
      (pve2 does not run around the clock, as the
      [host power guide](../guides/operations/host-power.md#pve2) records) fails
      the whole `run-terraform.sh` sequence, even for changes that only touch
      pve1 resources. First step: read the error of a review pass with a node
      off, which says whether the provider or the refresh of that node's
      resources fails; then weigh the designs (stacks per node, one stack
      applied per node with its own state, a provider that defers the
      connection) together with the modules item below.
    - **Test `scripts/run-terraform.sh` with stand-in commands (2026-12-22)**:
      no test script and no workflow runs the script, so a change to the order
      of its services, to the variable files each one gets, or to what stops a
      run shows only in a run against the nodes. First step: a script under
      `test/scripts/` that puts a stand-in `terraform` first in `PATH`, with
      stand-ins for what else the script calls, and asserts the command line and
      the standard input that each service receives, and that a failing step
      stops the run before the next service.
    - **Google Cloud environment (2026-11-20)**: add a numbered Terraform stack
      that creates the project and caps its quotas where the free tier allows
      ([capping usage](https://cloud.google.com/docs/quota#capping_usage),
      [disable billing to stop usage](https://cloud.google.com/billing/docs/how-to/notify#cap_disable_billing_to_stop_usage)),
      then a Cloud Storage bucket for the secret files backup, versioned or
      retained to recover a deleted snapshot. First step: decide how the stack
      authenticates (own credentials, so a blank workstation needs no key file);
      its local state joins the secret files. Blocks, under [Backup](#backup):
      the automatic secret files backup; the Google account backup rollout,
      until the project exists.
    - **Terraform modules for the Proxmox VMs and containers (2026-11-27)**: one
      module for the VMs and one for the containers, so that a setting every
      guest needs is declared once and the reference patterns of the
      [VM](./proxmox-vm.md) and [LXC](./proxmox-lxc.md) framework specs are
      enforced by code rather than by convention; today each fix, the serial
      device the latest, is repeated in every guest's resource in the workloads
      stack. First step: list what the resources of the two VMs and of the two
      containers share and where they differ (hl01, a cloud-init VM with PCI
      passthrough, is outside the VM framework spec), and decide whether one VM
      module can serve both.
- Tests to implement:
    - **Render every Compose definition in the test (2026-12-22)**: the Molecule
      inventory leaves the Frigate and Home Assistant stacks off, so the verify
      playbook's check on volumes never reads their definitions. First step:
      render the two templates without starting the stacks, or enable the stacks
      once the runner has the space.
    - Samba config file validation: `testparm -s`.
    - Evaluate `dnsmasq --test` for testing the dnsmasq configuration.
    - Validate the Unbound configuration: `unbound-checkconf unbound.conf`.
    - [Home Assistant config check](https://www.home-assistant.io/common-tasks/container/#configuration-check).
    - [Docker config validation](https://github.com/moby/moby/pull/42393).
    - Declare one rsync module in the Molecule inventory (2026-10-18): the test
      host enables the rsync daemon without `rsync_daemon_modules`, so the loop
      that builds the daemon's templates list never runs in CI, and a defect in
      it only fails on hl01.
    - Scope the verify plays that always run (2026-12-14): the verify playbooks
      of `monitoring`, `proxmox-node`, and `update-os-packages` have the
      `always` tag without the early end that the
      [Ansible development guide](../guides/development/ansible.md#scenario-playbooks-named-after-a-playbook)
      asks for, so a test scoped to tags that leave their part out can fail at
      the verify step. First step: run each test scoped to a tag without
      `untagged`.
- Ansible:
    - Read the effective SSH policy after the writes (2026-11-10): the node
      role's lockout assertion reasons about the variables, and `lineinfile`
      appends a missing directive at the end of `sshd_config`, where an active
      `Match` block would scope it, so the global policy could differ from the
      declared one while the run reports converged (no lab host has such a
      block). Read `sshd -T -C user=<ansible_user>` after the writes and assert
      `permitrootlogin` and `allowusers` against the declaration, or insert the
      directives before the first `Match` line.
    - **The Coral role cannot tell the gasket package builds apart
      (2026-11-04)**: every community build of `gasket-dkms` carries version
      `1.0-18`, so the apt module skips a pinned file when another build is
      installed, as
      [Coral driver delivery](../guides/development/ansible.md#coral-driver-delivery)
      explains. Compare the installed source with the pinned package (the
      package's `md5sums` against `/usr/src/gasket-1.0`, or a marker holding the
      installed file's checksum) and reinstall through `dpkg -i` on a mismatch.
    - Get the Proxmox VMs data from the inventory instead of the `proxmox_vms`
      list.
    - Move the handlers to a dedicated role and reuse it across all playbooks.
    - Validation: check that `start_xxxx` and `stop_xxxx` don't contradict each
      other.
    - Remove the users of a disabled stack (2026-11-18): the users task takes a
      `state` per user, but `os_users` collects the enabled stacks only, so a
      stack that is turned off leaves its dedicated users behind. Collect it
      from the selected stacks with a state that follows the stack's flag, as
      `os_groups` does.
    - Tailscale: apply a changed `tailscale up` flag to a node that is online
      (2026-11-18): the task runs only while the node is offline, so a flag
      declared later (the advertised routes) never reaches a joined node.
      Compare the declared flags with what the node reports and run the command
      on a difference.
- **Close the gaps of the workflow trigger check (2026-12-23)**:
  `check_workflow_triggers` in `scripts/common.sh` cuts a quoted path at a space
  and a hash sign, so two paths that differ after it compare equal, compares no
  `pull_request_target` trigger with the push one, and reads `on` at the first
  column only. First step: a case for each in `test/scripts/lint-test.sh`, then
  the comment cut only after the closing quote of an item.
- **Run the super-linter containers as the invoking user (2026-12-23)**: the
  lint run and the devcontainer start the image as `root`, its only user, so
  what they create in the checkout belongs to `root`: `scripts/lint.sh` resets
  the ownership of its results and mounts `.git` read-only, and the devcontainer
  can still write `.git`. First step: read the state of
  [the upstream issue](https://github.com/super-linter/super-linter/issues/5658),
  then choose between its user, an image layer that adds one, and a rootless
  Docker on the workstation. Waits on: the non-root user of super-linter.
- **A lint run does not say what it read, wrote, and left running
  (2026-12-22)**: a `scripts/lint.sh` run in a checkout that several sessions
  edit gives a verdict that is not the commit's, without saying so. Each
  sub-item names its first step, and one that changes the script comes with a
  case in `test/scripts/lint-test.sh`:
    - **Changed files (2026-12-22)**: the linters read the tracked files as they
      stand, another session's uncommitted edits included. Print the tracked
      files that `git status --porcelain` lists as modified, before the run and
      after its verdict, with a temporary worktree as the way to a commit's
      verdict.
    - **Files a check-mode run wrote (2026-12-22)**: the run mounts the checkout
      read-write, so a linter or a hook that rewrites files does so for every
      session, and the rule that the pre-commit hooks only check has no check.
      Compare the status before and after a check-mode run, print the paths that
      differ, and decide whether a difference fails the run.
    - **A stopped run (2026-12-22)**: its container keeps running until the
      linters end. Read which signal the script receives when a background run
      is stopped, then add a trap that stops the container by its name.
    - **A Nix file read as a script (2026-12-22)**: the linter has no rule for
      `.nix` files and classifies them with `file`, which reads one with a bare
      `def name(args):` line as a Python script, so the Python linters fail on
      Nix syntax. Run `file --brief` on the tracked `.nix` files and name the
      fix (type annotations on the helpers of a test script).
    - **A new file (2026-12-22)**: the linters read it only once it is
      committed. Add a mode that runs the linter image's own tools on the given
      paths before the first commit.
    - **Concurrent runs (2026-12-22)**: the Ansible linter can fail without a
      finding, on `Missing expected 'results' in ansible-galaxy cache`, while
      other lint and Molecule runs are in flight. Find whether the runs share
      the cache directory.
- **Publish ferrarimarco.github.io again (2026-12-23)**: no run that
  `gh run list --workflow website-ferrarimarco.github.io.yaml` lists has
  succeeded, the latest ones failing at the checkout of the site repository with
  `Bad credentials`, and that repository was last updated on 2025-08-17. The
  failure is accepted until the secrets management rollout gives the deploy
  token a home. Then: issue a token, store it there, and decide whether a failed
  run on the default branch gets an alert.
- **Migrate from Dependabot to Renovate (2026-12-22)**, so a single tool manages
  all dependency updates. Renovate is configured (`.github/renovate.json`)
  behind Dependency Dashboard approval and covers sources Dependabot does not
  (Ansible Galaxy requirements, pre-commit hooks). First step: approve one
  update in the dashboard and check that the workflows run on its pull request,
  since Renovate runs with the workflow's token. Then decide the approval flow
  (what merges on a green CI, what waits), port the grouping, and remove
  `.github/dependabot.yaml` and the Dependabot sections of the
  [dependency updates guide](../guides/operations/dependency-updates.md).
- **Make Renovate read the `_VERSION` variables (2026-12-23)**: the custom
  manager of `.github/renovate.json` matches no file (the workflow logs no
  `Matched` line for the `regex` manager), since its `managerFilePatterns` are
  regular expressions without the slashes that mark one, as are the two of the
  `ansible` manager. Nothing bumps the image pins of `scripts/run-mkdocs.sh` and
  `scripts/run-renovate.sh`, and the Renovate pin is older than that option.
  First step: fix the patterns and read the matched files in the workflow's dry
  run on the pull request. Then approve the Renovate bump in the dashboard and
  run the script once, or let it read the version from the workflow, as
  `scripts/lint.sh` does.
- **Move the monitoring stack from the node role to the monitoring role**: the
  node role deploys the containerized exporters and textfile collectors on
  Docker hosts while the monitoring role installs the Debian packages on the
  Proxmox nodes, so the apt success-stamp snippet lives in both (2026-10-12).
  New collectors go to the monitoring role, each behind a flag, as the one of
  the router's firmware does.
- **Guard the removal of the Samba configuration file (deferred on
  2026-11-10)**: the network-shares stack removes `/etc/samba/smb.conf` wherever
  it is disabled, the debconf-generated file of `samba-common` included (pve1
  lost its sample on 2026-11-10 and pve2 on 2026-11-16, harmless there: no smbd,
  and smbclient falls back to defaults). Render the template with a marker and
  remove the file only when the marker is present, so a host that never enabled
  the stack keeps the file its packages generated.
- The `raspberry_pi_sense_hat_apt_packages` list in the node role's Raspberry Pi
  variables is referenced by no stack (read on 2026-11-10): the sense-hat
  package has never been installed or removed by the stack machinery. Wire it
  into the sense hat stack or drop it.
- Nix tests:
    - Modularize the integration-test generator: move the per-service test
      fragments (SSH, QEMU guest agent, comin, Samba, ...) out of
      `config/nix/tests/make-test.nix`, for example next to each role, so the
      generator stays maintainable as service coverage grows. Do it for all
      services at once to avoid a split paradigm.
    - Check that configured users are present.
    - Check that configured users have their SSH keys authorized (reuse the
      existing bootstrap key check, which already does most of the work).
- Reusable workflow calls with the self-repository syntax: GitHub recommends
  `uses: $/.github/workflows/<file>` over the workspace-relative `./` form, and
  zizmor's `self-repository` audit flags the `./` call in
  `website-ferrarimarco.github.io.yaml`, but actionlint 1.7.12 (the newest
  release, bundled in super-linter v9.0.0) rejects the `$/` form, so the audit
  is ignored in `config/lint/zizmor.yaml` (2026-10-18). Switch the call and drop
  the ignore once actionlint accepts the syntax.
- **Intermittent timeout of the timer catch-up check in the monitoring test
  (2026-12-22)**: the last task of the ZFS pool status play in
  `config/ansible/molecule/default/verify-monitoring.yml` timed out in CI when
  it ran one second after a quarter hour, the timer's schedule (2026-12-21).
  Likely cause, not confirmed by a run: the play starts the collector five times
  within ten seconds, the catch-up included, which is systemd's default start
  limit, so a scheduled run in that window makes the catch-up a sixth start,
  which systemd refuses. First step: add a sixth start to the play and read the
  collector's `Result`; then reset the counter with `systemctl reset-failed`
  before the catch-up.

### Host configuration

- **Implement the OS package upgrade run (2026-11-26)**: the
  [OS Package Upgrades](./os-package-upgrades.md) status table says what no real
  host ran yet. Remaining, in order: the first real runs, pve2 before pve1 (one
  guest, no monitoring replica), following the
  [procedure](../guides/operations/linux-administration.md#os-package-upgrade),
  with a run where each check of the verification must fire; a last read of that
  procedure and the guides for what the runs showed. Waits on: a package that
  sets the reboot-required flag on pve2, or a kernel in its check run's plan.
- **Remove the kernel series that Proxmox no longer protects (2026-11-26)**: a
  node keeps every kernel series it installed, as the
  [Proxmox administration notes](../guides/operations/proxmox.md#old-kernel-series-stay-installed)
  explain (check with `dpkg -l 'proxmox-kernel-[0-9]*' | grep '^ii'` on a node).
  First step: a task of the OS packages role that, after the autoremove, purges
  the installed kernel packages that `/etc/apt/apt.conf.d/76pveconf` does not
  name, behind a simulation that fails the host when the purge would take any
  other package, with a Molecule case and a section in the
  [OS Package Upgrades](./os-package-upgrades.md) spec. Then report the
  packaging interaction to Proxmox; the previous series' reboots remain.
- **Refresh hl01's cloud-init seed at its next planned restart (2026-11-26)**:
  the user data snippet of hl01 on pve1 is older than its template, as the
  Proxmox playbook reports at every run, so a rebuilt hl01 would be provisioned
  with a locale that cloud-init fails on, and with a key list that gives root
  the keys too. Delete the snippet, run the playbook, and restart the VM, which
  provisions it again, as the
  [Proxmox administration notes](../guides/operations/proxmox.md#a-changed-cloud-init-snippet-provisions-the-vm-again)
  describe.
- **Converge pve2's root filesystem and bootloader with pve1's (2026-10-22)**:
  pve2 boots GRUB from an ext4 root on LVM, where pve1 has a ZFS root and
  systemd-boot, as the
  [Proxmox administration notes](../guides/operations/proxmox.md#root-filesystem-and-bootloader-of-the-nodes)
  describe together with the cost of a reinstall. Align at pve2's next reinstall
  by choosing a ZFS root in the installer with Secure Boot off; a reinstall only
  for this is not worth that cost.
- **Assert the preconditions of a release upgrade (2026-12-21)**: step 1 of the
  [release upgrade procedure](../guides/operations/linux-administration.md#release-upgrade)
  is read by hand: the held packages, the packages from backports or third-party
  repositories, and the free space on the root filesystem. First step:
  assertions that run when `debian_release_force_upgrade` is set, each with a
  Molecule case where it must fire, then the step cut down to what stays a
  judgment. The reads after the reboot (the release, `dkms status`) follow.
- **Declare the BMC settings of pve2 (2026-12-21)**: the fan thresholds and the
  Operator account exist only in the BMC and in the
  [hardware guide](../guides/operations/hardware.md), and the thresholds may
  need applying again after a BMC reset. First step: a task that reads both with
  `ipmitool` and compares them with inventory values, before any task writes
  them.
- **Prometheus node exporter on the Asus RT-AX86U**: copy the node public key to
  the router, trust its host key on the connecting node, run the arm64 release
  binary from USB storage, relaunch it when not running from a `cru` cron entry,
  add the router to the `node` scrape job, and verify the netdev collector
  reports the interface counters, since
  [some exporter releases failed on this firmware](https://www.snbforums.com/threads/successfully-got-node_exporter-on-rt-ax58u.64683/).
  The stock firmware has no `init-start` hook, so the launcher is a USB stick
  with a fake Download Master package, as the
  [gateway notes](../archive/asus-rt-ax86u-tim-gateway.md#script-launchers-and-firmware-update-signals)
  describe. No USB storage is attached to the router, so start with that stick.
- **Move the workloads of hl01 to NixOS as each needs a substantial change
  (2026-12-22)**: hl01 runs its workloads as Compose projects from the node
  role, and NixOS is the end state of every guest ([direction](#direction)).
  First step: list them and, for each, whether the pinned nixpkgs has a module,
  since no NixOS host runs a container
  ([software candidates](./software-candidates.md)). Depends on: the secrets
  management rollout, its NixOS delivery row.
- **Decide whether the Raspberry Pis move to NixOS (2026-12-22)**: raspberrypi2,
  the one Raspberry Pi in use, is configured by the node role's Raspberry Pi
  tasks (bootloader configuration, kernel command line, Argon case, hardware
  watchdog), and the flake has no ARM host. First step: list those tasks and
  what replaces each on NixOS at the pinned nixpkgs, and where an ARM system
  would be built; then install one on a decommissioned Raspberry Pi. The outcome
  decides how much of the node role stays.
- raspberrypi2:
    - Enable TRIM on the external SSD
      ([reference](https://www.jeffgeerling.com/blog/2020/enabling-trim-on-external-ssd-on-raspberry-pi)).
    - Force the Argon One M.2 bridge (ASMedia `174c:1156`, the root SSD) off the
      `uas` driver with `usb-storage.quirks: 174c:1156:u` in the host's
      `raspberry_pi_kernel_command_line_options` (the node role rewrites
      `cmdline.txt` and reboots since 2026-11-09). This is the first mitigation
      for the root storage stalls of 2026-10-06 and 2026-10-07 (see the
      [stability notes](../archive/raspberrypi2-stability-issues.md)); verify
      with `lsusb -t` that the bridge binds to `usb-storage` after the reboot.
    - Test the Argon case's poweroff hook: the node role places it in
      `/usr/lib/systemd/system-shutdown` since 2026-11-09 (it sat in an unread
      directory before), so whether the case cuts the power at the end of a
      poweroff has never been observed. Power the host off on a quiet day,
      confirm the case's LED and fan stop, and record the outcome in the
      [stability notes](../archive/raspberrypi2-stability-issues.md).
    - Stable device path for the Zigbee dongle: the Sonoff dongle (USB ID
      `1a86:55d4`) has enumerated at least once with another descriptor set, so
      the `by-id` symlink that `zigbee_adapter_device_path` names can be missing
      ([details](../guides/operations/zigbee2mqtt.md#the-two-descriptor-sets-of-the-dongle)).
      Add a udev rule matching the vendor and product IDs
      (`SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="55d4", SYMLINK+="zigbee_dongle"`),
      which exists under either enumeration, and point the inventory variable at
      its symlink.

- **Compare the BIOS settings of pve2 with their file (2026-12-21)**: nothing
  compares the firmware with `config/bios/pve2/bios-changes.cfg`
  ([Drift Detection](./drift-detection.md#what-is-compared-and-what-is-not)).
  First step: on pve2, export the current configuration as the
  [hardware guide](../guides/operations/hardware.md#bios-configuration-with-sum)
  describes, and read whether the export holds each setting of the file in a
  form that a command can compare. Then decide between a check of the node's
  test file and a step of the run.
- **Have pve2 on at the hour of the photo library's database dump
  (2026-12-23)**: Immich writes the dump on a schedule only
  ([Storage](./photo-library.md#storage)), and no period that pve2 spent on from
  2026-11-16 to 2026-12-22 included that hour (the `up` series of its node
  exporter on the monitoring backends). First step: choose between running pve2
  around the clock and powering it on on a schedule with the
  [boot playbook](../guides/development/ansible.md#the-boot-role), which would
  also serve the pulls of the [ZFS replication](./zfs-replication.md), and
  record the decision in the
  [host power guide](../guides/operations/host-power.md#pve2).

### Networking

- **Read the running SSH service after the gateway role changes it
  (2026-12-22)**: the role reads the written variables back, which shows nothing
  about the running service, and the
  [Ansible development guide](../guides/development/ansible.md) says to read the
  `dropbear` process on the router by hand. First step: a task after the write
  of the SSH variable that reads the flags of the process and fails when they
  differ from the declared policy, with a case on the stand-in of the Molecule
  test.
- **Static addresses for the servers and the address plan (decided
  2026-10-24)**: the "Infrastructure address range and static addresses" row of
  the [Network Stack status table](./network-stack.md#implementation-status), in
  the order of [Addressing](./network-stack.md#addressing): the plan in the
  inventory; the address of each host (nas-pve1 leaves the DHCP of
  [NAS §11.3](./nas-lxc-container.md#113-networking-dhcp)); the reservations,
  reduced to pool guards, then to the cameras at the third stage of the network
  stack item below. That item's first stage takes the server records of the edge
  zone from the plan, and its [staged route](./network-stack.md#staged-route)
  gates the sequence on the resolver switch, not on the addresses.
- **Tailscale subnet router on hl02 for general remote access**: one node
  advertising the LAN covers ad-hoc remote access without installing Tailscale
  fleet-wide; service endpoints get direct nodes instead, per the NAS spec's
  [placement rationale](./nas-lxc-container.md#13-tailscale-connectivity).
  Considerations: remote access through an hl02 router is down whenever pve1's
  virtualization layer is, while raspberrypi2, the physical tailnet fallback,
  stays in service, so out-of-band reach keeps a physical device on the tailnet;
  route failover is paid, so a second router would not fail over on the free
  plan; the Tailscale Terraform provider can approve advertised routes
  declaratively (`tailscale_device_subnet_routes`).
- WAN check (`asuswrt-check-wan.sh` and its unit):
    - Re-add the ONT route script's NAT rule after each WAN restart:
      `restart_wan` rebuilds the router's firewall and drops the MASQUERADE rule
      the half-hourly `configure-route-to-ont.sh` adds, so the ONT exporter
      loses its path for up to 30 minutes after every restart. Run the route
      script from the check after a restart.
    - Tell an ONT hang from an ISP outage: on 2026-11-04 the check restarted the
      WAN 98 times against a hung ONT, and once more while the ONT was still
      booting after its power cycle. Feed the ONT ARP test and the `eth0` link
      state into the decision (link up, no ARP reply, and no PPPoE reply means
      the ONT), and expose the result for the plug trigger of the ONT item in
      [Issues to solve](#issues-to-solve). Blocks: the ONT hang and power cycle
      item ([Issues to solve](#issues-to-solve)).
- Asus gateway 2.4 GHz Wi-Fi (2026-10-09: clutter placed next to the router
  raised the band's noise floor until the radio reset itself repeatedly and
  dropped every 2.4 GHz client; clearing it restored them):
    - Record the incident, its cause, and the measurements in the manual changes
      diary.
    - Move the 2.4 GHz band from channel 11 at 40 MHz to channel 1 at 20 MHz:
      the per-channel sweep (`wl -i eth6 chanim_stats all` over SSH) showed
      channel 1 as the quietest, and 20 MHz halves the exposure to the next
      noise source. Record the change in the diary.
    - Investigate the chronic 2.4 GHz radio resets
      (`wl0: fatal error, reinitializing` in the router syslog, about four per
      day, none on 5 GHz): check for a newer firmware build, and consider
      exporting the reset counter and the noise floor once the node exporter
      runs on the router ([Host configuration](#host-configuration)).
- Network stack: deploy and harden the design of the
  [Network Stack](./network-stack.md) specification. The node role's stack is
  behind `configure_network_stack`, which no host enables, so the
  `network-stack-coredns` scrape job renders zero targets, accepted until the
  deployment (2026-10-04). Cloudflare, the authoritative name server of the root
  zone, is configured by hand (its Terraform management is a
  [CI/CD](#cicd-infrastructure-as-code-and-gitops) item).
    - **Deploy the resolver pair and the staged route (2026-10-24)**: the four
      stages of the [staged route](./network-stack.md#staged-route), in order,
      the last one optional, starting with the Nix role on hl02
      ([placement](./network-stack.md#roles-and-placement)); the
      [status table](./network-stack.md#implementation-status) tracks their
      components, and the reservations of the third stage are the last step of
      the static addresses item above. Before the second stage, choose the host
      of the twin: pve2, where the spec places it, does not run around the clock
      ([host power guide](../guides/operations/host-power.md#pve2)).
    - Configure network boot for the x86 Proxmox nodes: the proxy DHCP responder
      of the [Network Boot Service](./network-boot.md) spec runs on hl02 since
      2026-11-05; the x86 path needs its `pxe-service` entry, a boot file
      (candidates: [netboot.xyz](https://github.com/netbootxyz/netboot.xyz),
      [PXE booting into netboot.xyz](https://github.com/RMerl/asuswrt-merlin.ng/wiki/Enable-PXE-booting-into-netboot.xyz)),
      and a payload type.
    - Configure dnsmasq on the Asus router to use the recursive DNS resolver:
      the upstream servers are a UI-exposed NVRAM setting the `gateway-dnsmasq`
      playbook does not manage yet; add the variable to the gateway role when
      this lands (the lab resolver can keep the router's DNS over TLS listener
      as its forwarder instead), and forward the main zone to the authoritative
      server (`server=/{{ root_fqdn }}/{{ root_dns_servers[0].ipv4_address }}`).
    - Unbound: DNS over TLS to its forwarders; DNSSEC validation (trust-anchor,
      auto-trust-anchor); `harden-unverified-glue`.
    - Block port 53 outbound on the router WAN interface, keeping port 53
      allowed within the LAN, since the router serves from DNS over TLS and DNS
      over HTTPS external resolvers.
    - Prevent LAN clients from bypassing the local resolver: NAT-redirect all
      LAN port 53 traffic to it (excluding the resolver itself), block outbound
      port 853 (DNS over TLS and DNS over QUIC), block outbound UDP 443 (QUIC,
      browsers fall back to HTTP/2), and add a DNS-over-HTTPS blocklist by
      domain on the resolver and by IP on the firewall (for example the HaGeZi
      lists). Known gaps: apps that bundle DNS over HTTPS with their application
      traffic, private DNS-over-HTTPS servers, and VPN tunnels.
    - Update the DNS records in `group_vars/all/main.yaml` to point to the DNS
      server, and define the DNS names there: refactor the roles so endpoint
      FQDNs in the vars file are automatically configured; reverse proxy
      (Traefik).
- **4G/5G WAN fallback**: dual WAN failover on the router with a USB modem or a
  tethered phone. It restores service during an ONT or ISP outage (the lab was
  offline for five hours on 2026-11-04) and lets Alertmanager deliver normally,
  at the cost of a SIM and a modem. The WAN check must then probe the primary
  interface (`i=wan0`), since a failover would hide the ONT fault from it.
- **Forward the router log off the router**: the router's 256 KB log rotated
  every two hours on 2026-11-04, so the start of that day's WAN outage was gone
  by the time the log was read. The router's log settings can send syslog to a
  remote host.

### Monitoring and alerting

- **Build the drift detection run (2026-12-21)**: the rows of the
  [Drift Detection status table](./drift-detection.md#implementation-status), in
  the table's order. Its Scheduling and reporting row starts with a decision,
  from the figures in the guide of the run: the cadence, the host, and the unit
  limits of each check.
- **A secrets agent that cannot log in raises no alert (2026-12-14)**: the
  OpenBao Agent retries without failing, so a host that is not enrolled, or
  whose certificate expired, keeps its old files unnoticed
  ([Secrets Management](./secrets-management.md#monitoring)). First step: read
  whether the agent's `exit_on_retry_failure` option, with the restart policy of
  its unit, turns a login that keeps failing into a failed unit, which the unit
  rules report. Depends on: the secrets management rollout
  ([Security](#security)), its NixOS delivery row.
- **The copy of the secrets store outside the lab has no age alert
  (2026-12-14)**: only `scripts/backup-secrets.sh` knows when it last ran
  ([Secrets Management](./secrets-management.md#backup)). First step: decide
  where the script records its last verified snapshot so that a collector of the
  lab reads it; the automatic run of the secret files backup ([Backup](#backup))
  would keep that record fresh.
- **No alert on a certificate close to its expiry (2026-12-28)**: no rule reads
  the expiry of a certificate of the lab, the listener of the secrets store
  included ([Secrets Management](./secrets-management.md#monitoring)), so an
  expired one is found when what verifies it fails. First step: list the
  certificates and decide the source for each kind: a probe exports
  `probe_ssl_earliest_cert_expiry` for one that a listener serves, and only a
  reader of the file sees one that nothing serves, such as the login
  certificates of the secrets store.
- **One metered smart plug per remaining node and one for the network stack
  (2026-11-29)**: pve2 has a plug of its own, as the
  [host power guide](../guides/operations/host-power.md#instrument) records. The
  other hosts and the network stack still share the studio plugs, which feed
  several devices each, so a figure for one of them is a difference against a
  shared baseline that moves whenever something else is plugged in.
- **Alert on a stale nixpkgs revision (2026-11-23)**: nothing reports a NixOS
  host whose packages stopped moving, whether because its release reached its
  end of life or because the pull request that updates the lock was never
  merged; both held for months before the hosts moved to NixOS 26.05. First
  step: export the date of the nixpkgs revision a host was built from as a
  metric from the NixOS `monitoring` role, with a warning rule when it is older
  than 45 days and its firing and non-firing promtool cases. A package that
  nixpkgs marks as vulnerable needs no rule: it fails the flake check. The item
  on obsolete packages below is the Debian counterpart.
- **Alert when a NixOS host needs a restart (2026-11-26)**: nothing reports a
  NixOS host that runs a system other than the one it boots next. comin exports
  `comin_need_to_reboot`, which read 1 on hl02 between its switch to 26.05 and
  its reboot and 0 after it; the gauge compares kernels, so it stayed 0 on the
  NAS containers, which needed a restart as well. First step: a warning rule on
  the gauge, held for some days, with its firing and non-firing promtool cases;
  then decide what covers the containers, starting from what comin does when a
  switch inhibitor changes, in the
  [Nix development guide](../guides/development/nix.md#what-comin-does-with-a-change-that-needs-a-restart).
- **Probe the SMB port of the NAS containers (2026-11-29)**: nothing tells that
  Samba stopped on nas-pve1 or nas-pve2: the ping probe answers while `smbd` is
  down, and the unit rules do not see the containers (the item on their unit
  metrics below). First step: add port 445 of both containers to the targets of
  the `blackbox-tcp` job, which `BlackboxTcpProbeFailed` covers. The probe of
  nas-pve2 fails while pve2 is off, like the node's own alerts: the pve2 BMC
  item below has that decision.
- **Alert on error lines in the journal (2026-11-30)**: no rule reads the
  journal, so the restart loop of the serial getty and the boot errors of the
  hosts were found by reading it by hand. First step: on one host, export the
  count of error-priority lines of the current boot as a textfile metric (a
  timer running `journalctl -b -p err`), decide how the lines a host is known to
  log are left out (a pattern file per host, or a count to stay under), and
  alert when the count grows; the "Errors in the journal of a boot" item under
  [Issues to solve](#issues-to-solve) brings the counts down first, and the Loki
  idea under [Ideas](#ideas) would cover this with more to run.
- **Unit metrics from the NAS containers (2026-11-27)**: nas-pve1 and nas-pve2
  run no node exporter, and their inventory group turns their scrape target off
  (`enable_prometheus_node_exporter_scraping`), so the unit rules of the
  [monitoring-alerting spec](./monitoring-alerting.md) see none of their units:
  a failed or restart-looping unit there raises nothing, and
  `NodeSystemdMetricsMissing` cannot report a host that has no target. First
  step: import the Nix `monitoring` role in the `nas` role and check which
  collectors make sense in a container that shares its node's kernel, then turn
  the scrape target on.
- **Alert on obsolete packages (2026-11-18)**: a package that no configured APT
  source provides anymore (the Coral runtime after Google retired its
  repository, leftovers after a release upgrade) gets no updates and raises
  nothing. Run the upstream `apt_info.py`, whose `apt_packages_obsolete` metric
  counts them, on hl01 or raspberrypi2 to confirm that it works on Debian 13;
  then bump the `monitoring-apt` pin, add a warning rule on
  `apt_packages_obsolete > 0`, and a dashboard panel. The
  [monitoring guide](../guides/operations/monitoring.md#metrics-from-the-textfile-collector)
  has the pin's reason and the Proxmox nodes' limit.
- **Kernel log error exporter (2026-10-10)**: the kernel-level signs of the
  raspberrypi2 data disk failure and of the root SSD stalls (medium errors, a
  USB reset loop, UAS command aborts) carried no metric, while the SMART
  pending-sector alert did fire. Add a textfile collector that keeps a
  cumulative counter per device and signature (block I/O errors, medium errors,
  USB device resets, UAS aborts, ext4 errors) from a journal cursor file,
  alerting with `increase(...[1h]) > 0` as `EdacUncorrectableErrors` does.
- **Check the rendered Alertmanager configuration in a test (2026-12-02)**:
  nothing parses the configuration the node role renders, since the Molecule
  tests do not start the Compose services and the rules workflow renders the
  message template only: a wrong template name or mount path stops Alertmanager
  at the apply. First step: run `amtool check-config` from the pinned image on
  the files of a converged test instance, at the paths the stack mounts them.
- **Test the fallback receiver of the delivery failure alert (2026-12-02)**:
  nothing repeats the proof of the
  [fallback](./monitoring-alerting.md#5-routing-and-severities) after a change
  to the message template or the routes. First step: a script under `test/` that
  starts Alertmanager from the pinned image with a template that fails at render
  time and a local stand-in for the Telegram API, and asserts that an ordinary
  alert is not delivered and `AlertmanagerNotificationsFailing` is.
- **Reload Alertmanager instead of restarting the monitoring stack
  (2026-12-02)**: a change to the Alertmanager configuration or to the message
  template restarts the whole stack on the replica, Prometheus included, where a
  reload of Alertmanager would do. First step: confirm that Alertmanager reads
  both files again on a SIGHUP at the pinned version, then mount them as a
  directory and reload the service, as the node role does for Prometheus.
- **Correct the `devices()` docstring of the pool status collector
  (2026-12-02)**: it says that the root device sums its children, and a pool
  with checksum errors on its device showed none on its root (ZFS 2.4). First
  step: fix the docstring in the next change to the collector, since a change to
  it needs an apply on both Proxmox nodes.
- **Key the SMART link error alert on the drive (2026-12-22)**:
  `SmartLinkCrcErrors` compares a counter with its value of a day before by the
  `disk` label, the device name, which the kernel can give to another drive at a
  boot: the rule then compares the counters of two drives. First step: read
  which series of the collector identifies a drive across boots, and join the
  rule on it. Its firing case in `test/prometheus-rules/smart.yaml` also passes
  with a threshold of 1: add a case that tells the two thresholds apart.
- **Remove a dashboard that left the repository (2026-12-22)**: the node role
  copies the dashboards directory to the monitoring backends, so a file deleted
  from the repository stays on the hosts, where Grafana keeps serving it. First
  step, at the first deletion: make the copy remove what the source lacks, with
  a file that the Molecule prepare playbook creates and the verify playbook
  expects gone.
- **Silence a planned downtime through a playbook (2026-12-21)**: a planned
  shutdown takes `amtool` silences sized and matched by hand, as the
  [monitoring operations guide](../guides/operations/monitoring.md) explains,
  while the OS packages role adds the silences of a reboot by itself
  (`tasks/reboot.yaml`). First step: move those tasks to a file that a downtime
  playbook includes with a duration, and read its silences on a replica. The
  playbook also expires, by their author, the silences of a run that ended
  early.
- **Declarative Grafana admin credentials**: vault-backed
  `GF_SECURITY_ADMIN_USER` and `GF_SECURITY_ADMIN_PASSWORD` environment
  variables in the monitoring backend compose template, so a fresh replica
  starts with the right account instead of the Grafana defaults; today the
  account exists only in Grafana's local database, seeded from an existing
  replica at bring-up (monitoring-alerting spec §3.3). The variables only apply
  to a freshly initialized database, so existing replicas need a one-time
  in-container `grafana-cli admin reset-admin-password` reading the value from
  the container environment.
- **Probe the pve2 BMC** (ICMP ping, or HTTPS against its web interface) so that
  a host that is powered off but reachable for remote power-on is
  distinguishable from one that is unplugged or whose BMC lost its network. The
  target is `pve2-bmc.edge.lab.ferrari.how`, which the gateway resolves from its
  reservation (2026-10-28). The host's downtime and backup alerts fired by
  choice while it was off, until 2026-11-16: if pve2 goes back to being woken on
  demand, decide here as well whether a host that is off on purpose keeps them
  firing.
- **Mail to root does not leave the Proxmox nodes (2026-11-30)**: the nodes hand
  root's mail to Proxmox's `mail-to-root` notification target, whose postfix
  delivers straight to the recipient's mail servers with no relay, and the
  recipient's provider rejects it (`550 5.7.1`, the sending address is not
  authorized: nine of nine messages on pve2 in thirty days). The ZFS event
  daemon's pool events, Proxmox's own notifications, and the output of cron jobs
  therefore reach nobody. First step: decide between an authenticated relay for
  postfix and a notification target that does not use mail (a webhook to the
  Alertmanager), then send a test notification. Check with
  `journalctl -t postfix/smtp --since -30d | grep -c status=bounced` on a node.
- **A disabled stack leaves its service enabled (2026-11-08)**: the stacks that
  stop a service when their flag is off keep `enabled: true` on the service
  entry (the monitoring timers, Samba, the camera, the Argon case, the Sense
  HAT), so the unit comes back at the next boot, and a configuration file
  removed with the stack can still trigger a restart of the stopped service
  through `os_services_to_restart`. The Wi-Fi stack, since removed, got both
  fixed on 2026-11-08 (`enabled` follows the flag, no restart list when
  disabled); apply the same shape to the other stacks, with a Molecule case that
  disables one.
- Alerting follow-ups deferred by the
  [Monitoring Alerting](./monitoring-alerting.md) spec:
    - A rule for a Compose project whose unit never ran: since 2026-11-07 a
      project unit requires its device units (`required_device_paths`), and a
      boot without the device fails the start by dependency, which systemd
      records as inactive rather than failed, so `SystemdUnitFailed` stays
      silent and the container rules need a started container. Candidate: an
      `absent()` rule over the container's `container_last_seen` series per
      project the inventory enables, or a check of the unit's last result.
    - Tune the textfile staleness alert threshold per collector (the first
      iteration uses one conservative threshold sized to the slowest daily
      timer, so a stuck frequent collector is detected late; the ONT exporter
      writes every 30 seconds).
    - **Dead-man's-switch**: an always-firing heartbeat alert delivered through
      a channel independent of the Prometheus host, so a dead monitoring backend
      is itself noticed. The candidate channels and what rules out the others
      are in
      [Alerting Pipeline Health](./monitoring-alerting.md#7-alerting-pipeline-health).
      Steps: choose the channel, then add the always-firing rule with its
      promtool cases and the receiver.
- Validate the reworked `sense-hat-exporter` unit (venv in a systemd state
  directory, metrics file deleted on start and exit, throttled restarts; changed
  2026-09-14) whenever a host with a Sense HAT returns to service; no such host
  is currently deployed.
- Replace the `rm` ExecStartPre workaround in the systemd units that write node
  exporter textfiles (`monitoring-apt`, `sense-hat-exporter`, the ONT exporter)
  with the `truncate:` variant of `StandardOutput`, which needs systemd 248 or
  later (2026-11-18): the hosts that run these units are on Debian 13 since the
  raspberrypi2 re-image of 2026-11-08, so nothing waits anymore.
- **A lighter ONT exporter (2026-11-16)**: the exporter's login before every
  read may be what slows the ONT's admin interface down, so it now keeps one
  session and one connection and logs out when it stops, as the
  [ONT notes](../archive/ont-connection-instability.md#the-lighter-exporter-of-2026-11-16)
  record; it runs on raspberrypi2 since that day. Remaining: after the next
  power cycle of the ONT, compare how long the interface stays fast with the 8.7
  days of the last one: `ztef6005ont_login_duration_seconds`, which a restart of
  the exporter unit samples, and `ztef6005ont_read_duration_seconds`, against
  `ztef6005ont_uptime_seconds`. Waits on: that power cycle.
- **Alert on a phone that stopped backing up to the photo library
  (2026-11-27)**: Android's battery optimization can stop the Immich app with no
  error on the server, and an item that is then deleted from Google Photos is
  lost, as the [Photo Library](./photo-library.md#phone-backup) spec explains.
  First step: read what the deployed Immich version exposes for the newest
  upload of each account (its API or its metrics), then alert on the age of that
  upload, with the rule's firing and non-firing promtool cases. Depends on: the
  photo library rollout ([Backup](#backup)), its Phone backup row.

### Smart home

- **Sonoff Zigbee dongle firmware and the `ember` driver**: the dongle on
  raspberrypi2 runs a firmware that only the deprecated `ezsp` driver of
  Zigbee2MQTT 2.x drives, and that driver is unreliable at start
  ([evidence](../guides/operations/zigbee2mqtt.md#coordinator-firmware-and-driver)).
  Flash EmberZNet 7.4 or later (the firmware builders on the
  [Zigbee2MQTT EmberZNet adapter page](https://www.zigbee2mqtt.io/guide/adapters/emberznet.html),
  from a machine with USB access, which the Crostini workstation is not, or from
  raspberrypi2 itself with a flasher container), then switch `serial.adapter` to
  `ember` in the rendered configuration template.
- **Zigbee coordinator over the network (decided 2026-10-23)**: replace the USB
  dongle with an Ethernet or PoE coordinator, so that Zigbee2MQTT connects to
  the radio over TCP (`serial.port: tcp://<host>:<port>`), runs on any host with
  no USB passthrough, and the radio sits where the mesh needs it; this is the
  decoupling step chosen instead of moving the dongle to pve1. First candidate:
  the SMLIGHT SLZB-06 family (EmberZNet, firmware updated from the device's web
  interface); verify the firmware line, the `ember` driver support, and the
  update path before buying. The coordinator backup carries the network across
  the adapter change, as it does across a reflash.
- **Declare the Zigbee device settings (2026-12-21)**: the settings of the
  presence sensor are a list in the
  [Zigbee2MQTT operations guide](../guides/operations/zigbee2mqtt.md#kitchen-presence-sensor),
  written by hand through the MQTT API, and a device can change them. First
  step: decide where the declaration lives (the configuration that the node role
  renders, or a list that a task publishes and reads back), from what
  Zigbee2MQTT persists for that device. The power-on behavior of the plug that
  feeds pve2 ([host power guide](../guides/operations/host-power.md)) is another
  such setting.
- Exclude the kitchen presence sensor's illuminance entity from the Home
  Assistant recorder: the device reports it every few seconds by design, which
  fills the database and buries the occupancy history the
  [Zigbee2MQTT operations guide](../guides/operations/zigbee2mqtt.md) reads for
  its measurements.
- **Turn off a bedroom lamp left on at night (2026-12-07)**: the two automations
  for the smart plug that feeds the lamp are designed and not in the template
  ([pattern and limits](../guides/operations/home-assistant.md#turn-off-a-lamp-by-power-cycling-its-plug)),
  because the plug reads the lamp at minimum brightness as off. Remaining, in
  order: read the illuminance of the room's presence and light sensor at each
  brightness step in the dark room, and its occupancy over one night; settle the
  illuminance threshold and how to ignore daylight before 07:00; add the
  automations and apply on hl01. Waits on: the deployment of that room's
  presence and light sensor.

### Backup

- **Detect a restic exporter that serves stale values (2026-12-05)**: the
  exporter applies `EXIT_ON_ERROR` to its first collection only (read in its
  source, not reproduced), so a repository that drops out while it runs leaves
  it up with its previous values, while the
  [backup operations guide](../guides/operations/backup.md#the-exporter) and the
  comment of the exporter unit describe an exit. Steps: reproduce it on a
  scratch repository with a short `REFRESH_INTERVAL`; report it upstream, or add
  a rule on a collection that stopped changing; correct the guide and the
  comment.
- **Run the secret files backup automatically (2026-11-20)**:
  `scripts/backup-secrets.sh` runs by hand, and `run-ansible.sh` and
  `run-terraform.sh` only warn on exit, since the first destination is too slow
  ([Backups specification](./backups.md#the-secret-files-of-the-checkout),
  [measurement](../guides/operations/backup.md#set-up-a-destination)). Steps:
  add a destination that answers in seconds, either the Cloud Storage bucket
  through restic's own backend or the rclone remote on an OAuth client of its
  own, both of which live in the Google Cloud project, then have the two scripts
  run the backup where they warn. Depends on: the Google Cloud environment item
  ([CI/CD](#cicd-infrastructure-as-code-and-gitops)).
- **Photo library rollout (2026-12-23)**: the rows of the
  [Photo Library status table](./photo-library.md#implementation-status) that
  are not `Fully Implemented`, in the table's order and under its
  [assumptions](./photo-library.md#assumptions-the-rollout-verifies), up to the
  Deletion check row; then the operations guide. Depends on: the Google account
  backup rollout below, its Archive pull row, from the Google Photos exports row
  on. Blocks: the phone backup alert
  ([Monitoring and alerting](#monitoring-and-alerting)), until its Phone backup
  row; the Google storage item below, until its Deletion check row.
- **Turn off gunicorn's control socket in the machine learning service
  (2026-12-22)**: at each start the service logs
  `Control server error: [Errno 13] Permission denied: '/var/empty/.gunicorn'`,
  because gunicorn (26.0.0) creates the socket of its `gunicornc` command under
  the home of the service user, which is `/var/empty`; the service runs without
  it. First step: pass `--no-control-socket` through `GUNICORN_CMD_ARGS` in the
  machine learning environment of the `photos` role, and assert in the host test
  that the line is gone.
- **Create the administrator of a new photo library from the secrets store
  (2026-12-22)**: the first user that registers on a new server becomes its
  administrator; the module has no option for it, and the account of the library
  on pve2 was created by hand. First step: a unit of the `photos` role that
  calls `POST /api/auth/admin-sign-up` while the server reports `isInitialized`
  as false, with the credentials from the store. Depends on: the secrets
  management rollout ([Security](#security)), its NixOS delivery row.
- **Google account backup rollout (2026-11-30)**: the rows of the
  [Google Account Backup status table](./google-account-backup.md#implementation-status)
  that are not `Fully Implemented`, in the table's order, each
  [assumption](./google-account-backup.md#assumptions-the-rollout-verifies)
  verified before the row that rests on it; the operations guide comes last.
  Depends on: the Google Cloud environment item
  ([CI/CD](#cicd-infrastructure-as-code-and-gitops)), for the project that holds
  the OAuth client. Blocks: the photo library rollout above, from its Google
  Photos exports row, until its Archive pull row.
- **Decide the cleanup of pulled Takeout archives (2026-11-30)**: the lab cannot
  delete an archive in Drive, so each owner deletes the pulled ones by hand
  ([transit](./google-account-backup.md#transit-of-the-takeout-archives)). First
  step: read what the second archive of a Photos schedule holds and how long an
  archive can wait in Drive, then decide between the manual cleanup and a script
  inside the account, and record the decision in the spec. Waits on: the second
  archive of the first Photos schedule.
- **Free Google storage before the quota fills (2026-11-30)**: the account that
  holds most of the photos is near the quota of the plan that the household's
  accounts share ([figures](./google-account-backup.md#scope)), and the phones
  keep uploading there
  ([deletion rules](./photo-library.md#what-goes-into-the-library)). Steps:
    1. Enlarge the plan for the first archives of the photo library rollout, and
       return to the smaller one after their
       [cleanup](./google-account-backup.md#transit-of-the-takeout-archives),
       once the plan has room for a month of archives.
    2. Delete a first set that passed the
       [deletion check](./photo-library.md#deletion-check) and read the
       account's storage figure, to answer the
       [trash assumption](./photo-library.md#assumptions-the-rollout-verifies).
    3. Go on with sets picked item by item, among the largest videos.
    4. Delete sets chosen in bulk only once the offsite copy exists.

    Depends on: the photo library rollout, its Deletion check row; for the bulk
    deletions, the second copy of the restic repositories.

- **Rehearse the secret files restore on a blank workstation (2026-11-20)**: the
  script restores every snapshot it writes, but the
  [procedure](../guides/operations/backup.md#restore-on-a-blank-workstation)
  that starts from a new clone, the password, and the repository has not run
  end-to-end. Run it in a scratch clone, correct the guide where it differs, and
  update the status row of the [Backups specification](./backups.md).
- **Second copy of the restic repositories (2026-10-19)**: the repositories have
  no second copy, so a disk failure on pve1 loses every backup along with the
  share ([Backups specification](./backups.md#where-the-data-goes)). Give the
  offsite or cloud destination of the destination item below a copy of the
  repositories as well, either `restic copy` into a second repository (which
  keeps restic's integrity checks on both copies) or a
  [replicated dataset](./zfs-replication.md), and extend the verification ladder
  of the Backups specification to the copy. The pve2 repositories of the photos
  and of the Google accounts get theirs there too. Depends on: the destination
  item below. Blocks: the bulk deletions of the Google storage item above.

- **Restore a host's SSH identity by name (2026-12-21)**: the
  [backup operations guide](../guides/operations/backup.md#in-place-through-the-playbook)
  passes `restore-workloads.yaml` a hand-written JSON list of paths and the unit
  to restart. First step: a variable of the playbook that selects that list,
  with a case in `verify-restore-workloads.yml`, then the guide's command cut
  down to it.
- **Restore to a scratch target through the playbook (2026-12-21)**: a restore
  for inspection is a `systemd-run` command typed on the host, as the
  [guide](../guides/operations/backup.md#for-inspection-through-the-script)
  shows. First step: a target variable in `restore-workloads.yaml` that stops no
  service, with the drill's scratch directory as its documented value.
- **Run the first backup and drill from the role (2026-12-21)**: after a host's
  first apply, the job, the exporter restart, and the drill are started by hand,
  as the [guide](../guides/operations/backup.md#the-exporter) says, and
  `ResticMetricsMissing` fires until they are. First step: have the backup role
  start them when it has just initialized a repository, with a Molecule case on
  a fresh repository.
- Back up the Tailscale node state and automate the Samba passwords on the
  Debian hosts, so a re-provisioned host needs neither a manual tailnet re-join
  with route re-approval nor `smbpasswd` runs. Both hold secret material; the
  [Samba password automation design](./nas-lxc-container.md#73-password-automation)
  keeps it out of the repository.
- **Choose the destination of the second copies (2026-11-30)**: the second copy
  of the restic repositories and the offsite copies of the photo library and of
  the Google accounts have no destination. First step: size the set (the photo
  repository, the accounts repository, the state repositories), price each
  candidate for a year of storage and for one full restore, and record the
  decision in the [Backups specification](./backups.md#where-the-data-goes).
  Blocks: the second copy of the restic repositories above. Candidates:
    - Offsite backup: deploy an offsite host, configure Tailscale, network
      shares, and the backup (repository, schedule, scheduled restic check,
      retention).
    - Cloud backup: cloud sync via Rclone if the provider is not supported by
      restic
      ([VFS caching](https://rclone.org/commands/rclone_mount/#vfs-file-caching)
      to keep retrieval costs down); providers to evaluate: Google Cloud,
      Backblaze, Amazon Glacier, and Google Drive, which counts toward the
      storage plan that the Google storage item above frees; then configure the
      backup (repository, schedule, scheduled restic check, retention).

### NAS

Related specification: [NAS LXC Container](./nas-lxc-container.md).

- **Name the repair when a pull leaves no base (2026-12-22)**: the pull script
  ends with "the next pull has no base" when the source has neither a snapshot
  nor a bookmark of the replica's newest snapshot, and the
  [ZFS replication guide](../guides/operations/zfs-replication.md#repair-a-broken-chain)
  tells how to find the snapshot to roll back to by comparing GUIDs by hand.
  First step: have the script print that snapshot, the newest of the replica's
  whose GUID the source still lists, from the two listings it already holds,
  with a case in the Molecule test, then cut the guide's comparison step.
- **The NAS containers compete as NetBIOS master browser (2026-11-26)**: the
  `nas` Nix role runs `nmbd` on both containers with the same workgroup and no
  browser settings, and each logs the other's answer as an error
  (`journalctl -t nmbd -p err` on either: "Multiple (2) responses received" for
  the workgroup, 41 times on nas-pve1 in its boot of 2026-11-26 before the
  release upgrade). The declared clients mount the shares by DNS name. First
  step: check whether anything in the lab browses the shares over NetBIOS; if
  nothing does, disable `nmbd` in the role, otherwise make one container the
  preferred master.
- **Let Terraform apply a new NAS bind mount (2026-11-27)**: newer releases of
  `bpg/proxmox` apply an appended mount point in place
  ([NAS spec](./nas-lxc-container.md#62-zfs-dataset-bind-mounts)), while the
  stacks pin an earlier release and render the state mounts last, so a new mount
  still goes in by hand. Steps: read the breaking changes of each release in
  between, in the provider's upgrade guide, against the plans of the three
  Proxmox stacks; upgrade the provider; move the state mounts into the bind
  mount lists in their current order, so that a new entry is appended and the
  plan stays empty; drop the `pct set` procedure from the spec once a mount went
  in through Terraform.
- **Mirrored vdevs for the ZFS pools (intent recorded 2026-10-18)**: every pool
  declared in `zfs_pools` on pve1 and pve2 is a single-disk vdev, so a disk
  failure loses the pool's contents
  ([NAS spec](./nas-lxc-container.md#111-zfs-dataset-mount-points-on-the-host)).
  The intended layout is one mirror per pool, which needs a second device of at
  least the same size per pool to protect; `zpool attach` turns a single-disk
  vdev into a mirror in place, after which the pool's `zfs_pools` entry records
  the new topology (the `setup_disks` role fails on the node until it does).
  `tank-hdd` on pve2 is the first, in the next item; the
  [references](./references.md#zfs) have the articles behind mirrors.
- **Mirror `tank-hdd` with the 4 TB disk (2026-12-10)**: the disk of the machine
  that holds the files outside Google Photos becomes the second half of a
  `tank-hdd` mirror, as the
  [NAS spec](./nas-lxc-container.md#111-zfs-dataset-mount-points-on-the-host)
  decides. A copy of its files on an external disk stays untouched, as the
  [Photo Library rule](./photo-library.md#what-goes-into-the-library) asks.
  Steps:
    1. Mirror the files to the external disk once more, compare the two by hash,
       and account for what the disk holds outside the mirrored tree.
    2. Copy the media to the library on pve1, verify it by hash, and pull the
       replica.
    3. Copy the photo files to the staging share of pve2 and verify them by
       hash.
    4. Move the disk to pve2; read its SMART counters and run a long self-test;
       compare its size in bytes with the disk behind `tank-hdd`, since
       `zpool attach` refuses a smaller device.
    5. Attach it and wait for the resilver; record the mirror in the pool's
       `zfs_pools` entry.

- **Tailscale on nas-pve1: declarative device management**: manage the joined
  device via the Tailscale Terraform provider, per the
  [operational requirements](./nas-lxc-container.md#135-operational-requirements)
  of the NAS spec: a new Terraform stack (no Proxmox provider, so it runs with
  pve2 off) with `tailscale_device_key` disabling the node's key expiry. Land
  well before the default expiry (about 180 days from the 2026-10-03 join)
  silently takes the backup transport offline.
- **Redeclare the Syncthing GUI settings (2026-12-04)**: the hosts run the
  module that merges a declared section instead of replacing it, and the `gui`
  section is still undeclared, as the
  [device identity section](./nas-lxc-container.md#124-device-identity-and-state-persistence)
  of the NAS spec records. Steps: redeclare `gui.useTLS` and confirm that the
  imperative GUI credentials survive an activation; change
  `defaults.folder.path` once to verify that it applies; correct the comments of
  the nas-pve1 configuration that describe the former module.
- **Move the Syncthing configuration into a Nix role**: factor the reusable
  parts of the nas-pve1 `services.syncthing` configuration into a role under
  `config/nix/roles/` (shared service defaults in the role, per-host values in
  the host configuration), so a future nas-pve2 instance reuses it.
- **raspberrypi2 restic repository (decided 2026-09-26, revised 2026-11-17)**:
  hl01's repository stays on `rpool-sata` via the existing `backups` share (no
  consolidation onto the USB pools), and raspberrypi2's covers the workloads
  running there for as long as the host runs any: the host stays in service, so
  the repository is not winding down. Remaining step: discard each migrated
  workload's old snapshots after about a week of healthy hl01 snapshots (hl01
  picks up a migrated workload's state directory automatically). Since
  2026-10-11 the job writes to a per-host directory on the nas-pve1 `backups`
  share.
- **NFS support**: re-introduce NFS sharing alongside SMB. Evaluate
  `nfs-kernel-server` in a privileged container versus the user-space
  NFS-Ganesha server, which can run in an unprivileged container.
- **Automated template upload**: replace the local-file push
  (`proxmox_virtual_environment_file` pointing at the local build artifact, per
  the framework pattern) with `proxmox_virtual_environment_download_file`
  pulling the template from a published URL, removing the need for a locally
  built artifact at `terraform apply` time.
- **Samba password automation**: the "Samba Password Automation" row of the
  [NAS status table](./nas-lxc-container.md#implementation-status), with the
  [design of section 7.3](./nas-lxc-container.md#73-password-automation); then
  drop the imperative `smbpasswd` step
  ([SMB user management](./nas-lxc-container.md#72-imperative-part-one-time-setup))
  from the spec, and consider the same delivery for the Syncthing topology and
  GUI credentials on nas-pve1, which section 7.3 raises.
- **Single source of truth for shares**: derive the Samba share exports (NixOS),
  the bind mounts (Terraform), and the host datasets (Ansible `zfs_datasets`,
  [dataset mount points](./nas-lxc-container.md#111-zfs-dataset-mount-points-on-the-host))
  from one data structure, for example a Nix attrset emitted to `tfvars` via
  `nix eval`, so each share is declared once and the three halves cannot drift
  (see [per-host shares](./nas-lxc-container.md#51-adding-per-host-shares)).
- **Let raspberrypi2 follow a NAS that changes address (2026-12-22)**: its share
  mount kept the former address of nas-pve1 until its mount unit was restarted,
  because the host lacks the `keyutils` package, whose `key.dns_resolver` lets
  the kernel resolve the server's name again when it reconnects. hl01 has the
  package, which `cifs-utils` recommends. First step: declare `keyutils` beside
  `cifs-utils` in the host's packages, and read whether the mount then follows a
  name that changes address; then drop the raspberrypi2 sentence from the
  [network share clients guide](../guides/operations/network-shares.md#after-the-nas-changes-address).

### Documentation

- **Architectural layer model (recorded as an intent on 2026-10-19)**: the
  former architecture overview described the lab as six layers, from the
  physical hardware to the workloads
  ([the model](../archive/architecture-layer-model.md)), and nothing follows it
  yet. First step: decide whether to adopt it, by grouping the specifications
  index and the todo subsections by layer, or to discard it.
- **Replace `shell_interact()` in the Nix guide (2026-12-04)**: NixOS 26.11
  deprecates the call in interactive test runs in favour of the SSH backdoor of
  the test driver, as its release notes say. First step: open a shell in a host
  test through the backdoor on the pinned nixpkgs, then rewrite
  [the guide's section](../guides/development/nix.md#open-a-python-shell-in-a-test-virtual-machine)
  from what worked.
- **Have `scripts/common.sh` refuse a shell that is not Bash (2026-12-23)**: the
  library finds its directory through `BASH_SOURCE`, which Zsh leaves unset, so
  a function called after sourcing it in an agent shell resolves its paths
  against another directory without an error. First step: a guard at the top
  that fails with the reason when `BASH_VERSION` is unset, with a case in a test
  under `test/scripts`.
- **Check that each script prints its usage text (2026-12-22)**: the rule of
  `AGENTS.md` that a script gains its usage text with a change to its checks has
  no check, and a request for help to a script without one starts its work or
  fails on a missing argument. First step: a case in a test under `test/scripts`
  that runs each script of `scripts/` with `--help` behind stand-ins and fails
  on one that prints no usage text or goes on, with the scripts of the item
  below as its expected failures until each is done.
- **Give each script its usage text (2026-12-21)**: `build-arduino-project.sh`
  and `copy-data.sh` print no usage text, so the
  [operational scripts guide](../guides/development/operational-scripts.md) is
  their only description. First step: one script per change, the usage text
  first, then its guide entry cut down to the patterns and the reasons, and the
  guide's row of `test/docs-shape/guide-limits.txt` lowered. `copy-data.sh` also
  gets the capacity check that the
  [container migration guide](../guides/operations/container-migration.md) does
  by hand. Last step: a check that every script of `scripts/` answers `--help`.
- **Move the dated history out of the guides (2026-12-21)**:
  `test/docs-shape/guide-limits.txt` records how many lines of each guide carry
  a date, against the rule of the
  [documentation guide](../guides/development/documentation.md) that a page
  states what is. First step: the guide with the highest count, each dated
  passage to a commit body, an archive note, or a deletion, and the count of its
  row lowered in the same change.
- **Print the word change against a given commit (2026-12-23)**:
  `test/scripts/docs-shape-test.sh word-count` compares the working tree with
  the last commit, so before a fold into an earlier commit it prints the change
  of the fixup, and the figure of the commit proposal is worked out by hand.
  First step: an optional commit to compare with, the last commit by default.

- Documentation automation: generate the endpoints list, the monitoring checks,
  the inventory, the list of Home Assistant automations, the list of cron jobs,
  and the network plan (the subnet, the lab DNS zone, and the gateway's address
  and name, declared by the node role variables `edge_environment_subnet`,
  `root_dns_zone_fqdn`, and `edge_environment_gateway`; the router-side facts
  stay hand-written in the [Network Stack](./network-stack.md) specification)
  from the configuration instead of maintaining them by hand; the hand-written
  network configuration page was dropped on 2026-10-19 because it could only
  drift from those variables.

### Ideas

Undated ideas with no decision and no first step, parked by theme so that the
sections above hold only work. An idea becomes an item when it gets a date and a
first step; software alternatives go to
[Software candidates](./software-candidates.md) instead.

- Bootstrapping and provisioning:
    - Generate a Home Lab bootstrapping keypair.
    - Fully automate Terraform runs
      ([reference](https://developer.hashicorp.com/terraform/tutorials/automation/automate-terraform)),
      with CI for Terraform and the
      [Ansible terraform module](https://docs.ansible.com/ansible/latest/collections/community/general/terraform_module.html#ansible-collections-community-general-terraform-module).
    - Configure the
      [GitHub repositories](https://registry.terraform.io/providers/integrations/github/latest/docs)
      with Terraform.
- Reliability and resilience:
    - Single points of failure to mitigate. Hardware: network gateway, Wi-Fi
      access point, network switches, network cables, power supply units, UPS,
      Zigbee antenna. Software: DHCP server, DNS resolver, MQTT broker,
      Zigbee2MQTT; without an internet connection the Ansible container can't be
      built unless the image is already stored on the host running Ansible.
      Services: WAN.
    - Minimize external dependencies: NixOS ISO server host, Terraform provider
      registry, Docker image registry, Debian package repository, Nix store.
    - Automated troubleshooting playbook: test the DNS server, test the DNS
      resolver.
- Security:
    - Centralized user management: configure Linux system users, configure
      network shares permissions.
    - Check security vulnerabilities:
      [routersploit](https://github.com/threat9/routersploit).
    - Ansible:
      [dev-sec hardening collection](https://github.com/dev-sec/ansible-collection-hardening/).
    - Secure Debian:
      [Securing Debian manual](https://www.debian.org/doc/manuals/securing-debian-manual/index.en.html).
    - [Securing Home Assistant](https://www.home-assistant.io/docs/configuration/securing/).
- Host configuration:
    - pve2: compare the CPU governor, the energy performance bias, and the
      memory frequency under a controlled load once its workload is defined.
    - Proxmox nodes (pve1, pve2): configure certificates
      ([certificate management](https://pve.proxmox.com/pve-docs/pve-admin-guide.html#sysadmin_certificate_management),
      [Let's Encrypt](https://www.derekseaman.com/2023/04/proxmox-lets-encrypt-ssl-the-easy-button.html)).
    - Argon One M.2 case: set up logging for the fan controller
      ([firmware updater](https://github.com/Argon40Tech/Argon40case/blob/master/src/argonone-firmwareupdate.py),
      [I2C codes](https://github.com/Argon40Tech/Argon-ONE-i2c-Codes),
      [fan software alternative](https://forum.argon40.com/t/much-better-argon-one-fan-linux-software-alternative/891)).
- Networking:
    - Tailscale exit node: route remote client traffic through the home network
      (for example, from untrusted networks). Separate from the subnet router
      item: an exit node routes the client's internet traffic, not access to the
      LAN.
    - Tailscale: configure SSH; don't accept DNS to avoid depending on Tailscale
      being up?; update the DNS resolver IP address; don't advertise subnet
      routes if there are already unapproved routes for the same node (needs
      [tailscale#5724](https://github.com/tailscale/tailscale/issues/5724)). The
      [references page](./references.md#tailscale) lists the Tailscale articles.
    - DHCP: understand what the dhcp-script does; if staying on dnsmasq, use a
      [Repology](https://docs.renovatebot.com/modules/datasource/repology/)
      source with Renovate to update it.
    - Deploy an ad blocking server; configure block lists for Unbound
      ([StevenBlack/hosts](https://github.com/StevenBlack/hosts)).
    - [Exposing Docker's internal DNS with CoreDNS](https://theorangeone.net/posts/expose-docker-internal-dns/).
    - Store SSH fingerprints as DNS records?
    - DNS rebinding protection: see the dnsmasq "rebind" options.
- Monitoring and alerting:
    - To monitor: EdgeTPU (custom exporter, or
      [edgetpu-exporter](https://github.com/adaptant-labs/edgetpu-exporter));
      CPU C states;
      [Docker engine metrics](https://docs.docker.com/engine/daemon/prometheus/);
      the ONT login endpoint (`https://192.168.1.1/login.html`);
      [Tailscale client metrics](https://tailscale.com/blog/client-metrics);
      Prometheus Blackbox monitoring for reverse lookups;
      [Unbound](https://github.com/letsencrypt/unbound_exporter); FlareSolverr;
      HTTPS and TLS certificate validity (ferrarimarco.info, ferrari.how); the
      gateway's dnsmasq DNS queries and DHCP leases
      ([dnsmasq_exporter](https://github.com/google/dnsmasq_exporter)) and
      running processes.
    - Verify the authority section of public resource records.
    - WoL watchdog.
    - Grafana: set a datasource uid to reuse across dashboards; set the unit of
      measurement in the average DNS probe panel; automate updates of the
      provisioned dashboard JSONs (PRs with updates?).
    - Check the [UptimeRobot](https://uptimerobot.com/) configuration.
    - Automate Telegram bot creation.
    - Set up Loki for log aggregation.
- Smart home:
    - Frigate: configure the
      [live view to use the high resolution stream](https://docs.frigate.video/configuration/live#setting-stream-for-live-ui);
      use
      [environment variables](https://docs.frigate.video/configuration/#full-configuration-reference)
      to pass credentials; tune
      [notifications](https://github.com/blakeblackshear/frigate/discussions/559).
    - Smart desk:
      [dimmable LCD display](https://community.home-assistant.io/t/dimmable-pcf8574-lcd-display-with-esphome/272308),
      magnetic contact to signal actuators movement, sensor to ensure that the
      actuators are extended to the same length, actuators that report
      extension, programmable plug for the actuators power source so it can be
      disabled when not needed.
    - Sense HAT:
      [temperature correction](https://github.com/initialstate/wunderground-sensehat/wiki/Part-3.-Sense-HAT-Temperature-Correction).
    - Weather station:
      [Adafruit Wi-Fi weather station](https://learn.adafruit.com/wifi-weather-station-with-tft-display),
      [esp32-weather-epd](https://github.com/lmarzen/esp32-weather-epd).
    - Lock-state sensing for the existing door locks: a Zigbee water-leak sensor
      with an external two-wire probe, hidden in the door frame, with each probe
      wire ending in a foil pad inside the strike box; the thrown deadbolt
      bridges the pads, so "leak" means "locked". Fails safe (any fault reads as
      not locked) and cannot actuate. In Zigbee2MQTT, invert the device's leak
      payload and show the entity as a lock. Constraints: room for the wires in
      the strike box, a conductive deadbolt, and a contact that holds across the
      play of the key.
    - Automations:
        - Smart chair: contact sensor
          ([reference](https://bogdanbujdea.dev/how-i-made-my-chair-smart-with-10dollar)).
        - Closet lighting.
        - Energy: turn the studio power plug off if computers are off.
        - Safety and security: remind people to turn the alarm on when nobody is
          at home; low-battery alerts for smoke detectors and door/window
          sensors; smoke and CO2 alerts to phones and speakers; leak sensors
          with automatic water shut-off if not overridden; arm the alarm when
          everyone is away (motion notifies everyone, turns lights off, closes
          blinds, broadcasts on speakers).
        - Lights: morning wake-up fade-in, nighttime catch-all shutdown, turn
          Hue lights on when main power goes off, night red lights in the
          corridor, holiday lights, motion lights in kitchen and hallways at
          night, dusk-to-armed-night outdoor lights, kids lights-out mode after
          bedtime, bedside all-on/off button, motion plus BLE presence to turn
          lights off, movie mode, all-asleep mode dimming to 1%.
        - Voice commands: control lights.
        - Reminders and announcements: whole-home speaker announcements based on
          calendar events, school pick-up reminder based on presence, commute
          and weather briefing on work days, 17track package notifications (out
          for delivery, delivered).
        - Computers and servers: consumption thresholds (disk, CPU), notify when
          a critical device goes offline, alert if SenseHat readings report 0
          (requires physically power cycling the Raspberry Pi), UPS battery load
          and recharge.
        - Washer and dryer: voice notification when the washing cycle completes.
        - Home theater and TV: "I've got company" scene, one-button
          entertainment center power-on (may need an IR blaster), TV device as
          master power switch, mute speakers when movies play, stop speakers
          after 10 minutes of pause, time-based speaker and Chromecast volume,
          cap speaker volume at 20% on power-off.
        - Kitchen: coffee machine preheating, oven preheat status.
        - Blinds: automate blinds (sunrise/sunset offsets, close on summer sun
          via outside temperature and window lux), close when movies play.
        - Shower: exhaust fan, vanity light, preheat hair tools via smart plugs,
          house lights on, TVs off, curtains closed, heated blanket off.
        - Heating, A/C, and fans: humidity-driven exhaust fans, alert if the
          thermostat is off while heating is on (needs heater state detection),
          open door/window alerts with AC/heater shutdown and restore,
          wrong-mode detection and open-the-windows suggestions, bathroom space
          heater on a smart plug in a closed temperature loop, thermostat
          setpoints per presence, day/time, and alarm state.
        - Windows and doors: open-for-X-minutes phone alerts, leaving-home check
          with presence logic, integration with a whole-house fan.
        - [Zigbee/Z-Wave device notification blueprint](https://www.reddit.com/r/homeassistant/comments/116tk8l/psa_blueprint_to_notify_of_zigbeezwave_devices).
    - Routines:
        - Good-night command: lights and TVs off, doors locked, bedroom fan on.
        - Morning: blinds up and motion lights on a schedule, with snooze
          buttons.
        - Wake-up button: lights, thermostat, coffee maker (only if it has
          water, otherwise announce it).
        - Bedtime button: lights off, thermostat, TV off, doors locked, bedside
          lamp at 10%.
        - Bathroom motion light, fan only above 65% humidity.
        - Night bathroom light at 10% within certain hours.
        - Pressure sensor turns on the TV when sitting down.
        - BLE beacon in the car disarms the alarm on arrival.
        - Door unlock: kitchen lights, thermostat, TV with a welcome
          announcement.
        - Bathroom-door contact sensor locks the outside doors.
        - Start streaming radio when the phone is detected in a zone (work).
        - Occupancy-based automations driven by alarm state instead of
          schedules; doors auto-deadbolt at a set time with a text alert.
        - Phones-charging-after-bedtime trigger: lights off, fan on, delayed TV
          off.
    - Integrations to configure:
        - [ha-smartthinq-sensors](https://github.com/ollo69/ha-smartthinq-sensors)
        - [Syncthing](https://www.home-assistant.io/integrations/syncthing/)
        - [Local to-do](https://www.home-assistant.io/integrations/local_todo)
        - [Google Tasks](https://www.home-assistant.io/integrations/google_tasks)
        - [Feedreader](https://www.home-assistant.io/integrations/feedreader)
        - House map on dashboard
          ([ha-floorplan](https://github.com/ExperienceLovelace/ha-floorplan))
        - Family calendar
        - Toyota MyT
        - Frigate
        - [Backup](https://www.home-assistant.io/integrations/backup/)
        - [Bluetooth tracker](https://www.home-assistant.io/integrations/bluetooth_tracker/)
        - [Bluetooth LE tracker](https://www.home-assistant.io/integrations/bluetooth_le_tracker/)
        - [Certificate expiry](https://www.home-assistant.io/integrations/cert_expiry/):
          ferrari.how
        - [Google Assistant](https://www.home-assistant.io/integrations/google_assistant/)
        - Needs a Google Cloud project:
          [Google Calendars](https://www.home-assistant.io/integrations/google/),
          [Google Pub/Sub](https://www.home-assistant.io/integrations/google_pubsub/)
        - [Cloudflare](https://www.home-assistant.io/integrations/cloudflare/)
        - [Google Maps](https://www.home-assistant.io/integrations/google_maps/)
        - [Google Sheets](https://www.home-assistant.io/integrations/google_sheets)
        - [Google Travel Time](https://www.home-assistant.io/integrations/google_travel_time/)
        - [Energy monitoring](https://www.home-assistant.io/docs/energy/):
          overall consumption, set energy costs,
          [utility meter](https://www.home-assistant.io/integrations/utility_meter)
        - Gas consumption monitoring
        - [Mobile app](https://www.home-assistant.io/integrations/mobile_app/)
        - Water consumption monitoring
        - [Whois](https://www.home-assistant.io/integrations/whois): ferrari.how
          (this TLD is not currently supported)
        - [Speedtest.net](https://www.home-assistant.io/integrations/speedtestdotnet)
    - Dashboard.
- Backup:
    - Cross-host workloads backup, once the destinations exist.
    - Photo backup away from home: a tailnet node in the photo guest, as the NAS
      spec's
      [placement rationale](./nas-lxc-container.md#132-placement-rationale) has
      for a host that terminates a tailnet-facing service, and TLS for the
      server ([Photo Library](./photo-library.md)).
    - Storage replication: prefer "one-way replication where the direction
      reverses sometimes" over two-way replication, which is harder to
      implement. Filesystem level: ZFS replication, which
      [ZFS Dataset Replication](./zfs-replication.md) designs one way.
    - To back up: the Proxmox hosts
      ([pmxcfs](https://pve.proxmox.com/pve-docs/pve-admin-guide.html#chapter_pmxcfs));
      the personal files moved to network storage; the media library; with disk
      encryption: passwords, 2 factor authentication secrets, backup access
      codes, gateway configuration, photos (RAWs, Lightroom library), GitHub
      (private and public repositories and gists).
- NAS:
    - Samba performance tuning: benchmark before adding any tuning to the `nas`
      role. Modern Samba enables AIO by default, and the classic knobs interact
      (a non-zero `aio write size` disables `min receivefile size`), so tuning
      without measurement is at best a no-op.
    - SMB service discovery: enable Samba's WS-Discovery or Avahi for automatic
      share browsing on Windows and macOS clients.
