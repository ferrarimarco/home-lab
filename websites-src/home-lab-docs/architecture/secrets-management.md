# Design Spec: Secrets Management

## Implementation Status

| Component / Feature    | Status                | Details                                                                                                                                                                                                                                        |
| :--------------------- | :-------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Recovery material**  | **Fully Implemented** | The seal key and the operator's key in the secret files set, verified at a destination outside the lab ([recovery](#recovery-material)).                                                                                                       |
| **Temporary instance** | **Fully Implemented** | `scripts/run-openbao.sh`, which runs OpenBao on the workstation for a first run, a rebuild, an outage, and the proof of a fetched snapshot; no run of the lab has read from it yet ([temporary instance](#the-temporary-instance)).            |
| **Server container**   | **Fully Implemented** | The `openbao-server` role and the configuration of the `secrets-pve1` host, with its host test, and the container on pve1 with its node directories, its seal key delivery, and its scrape targets ([the server](#the-server)).                |
| **Access model**       | **Fully Implemented** | The mount, the policies, the logins, and the secrets declared in Nix, the program that applies them, the unit that runs it on the server, and the timer for the supplied secrets, which the host test asserts ([access model](#access-model)). |
| **Backup**             | **Fully Implemented** | The server's snapshot timer, the `snapshots` and `keys` directories in pve1's nightly job, and the fetch that `scripts/backup-secrets.sh` starts ([backup](#backup)); not applied or deployed yet, and no snapshot passed: no canary yet.      |
| **Monitoring**         | **Fully Implemented** | The server's own metrics, its health probe, and the snapshot collector on pve1 ([monitoring](#monitoring)); the rules are a row of the Monitoring Alerting specification; not applied or deployed yet.                                         |
| **Ansible reads**      | **Missing**           | The secret variables of the inventory defined by lookups, and the vault files gone ([Ansible](#ansible)).                                                                                                                                      |
| **Terraform reads**    | **Missing**           | The Proxmox credentials read at runtime, and the tokens file gone ([Terraform](#terraform)).                                                                                                                                                   |
| **NixOS delivery**     | **Missing**           | The `openbao-agent` role and a first consumer ([NixOS hosts](#nixos-hosts)).                                                                                                                                                                   |
| **Operations guide**   | **Missing**           | Supply and rotate a secret, enroll a host, rotate the seal key, restore a snapshot, rebuild the server, recover from a lockout, work through an outage.                                                                                        |

## Goal

One store, [OpenBao](https://openbao.org/), holds every secret that a host or a
run has to be given, and no repository holds any, encrypted or not. The store
generates every secret that the lab can choose by itself. Each host and each run
reads only what its scope allows. Outside the lab, the operator keeps what
recovers the store. No host needs the store in order to start.

## Rationale

The secrets live in untracked Ansible vault files and Terraform secret variable
files on the workstation, which the
[Backups specification](./backups.md#the-secret-files-of-the-checkout)
describes. That has three costs:

- **The NixOS hosts have no delivery path.** comin pulls their configuration
  from the public repository, so a secret cannot travel with it: the Samba
  passwords and the tailnet join are set by hand.
- **Secrets have no scope.** A run cannot be limited to the secrets that it
  needs.
- **The workstation is the only reader, and the operator the only writer.** A
  host cannot fetch a rotated secret by itself, and every password is typed into
  a vault file.

## Classes of secrets

| Class                 | Where it lives                                    | Examples                                                                                                  |
| :-------------------- | :------------------------------------------------ | :-------------------------------------------------------------------------------------------------------- |
| Generated on the host | On that host alone; the private part never leaves | SSH host keys, the replication key pair, the Syncthing device key, a host's key pair for the store        |
| Delivered             | In OpenBao                                        | The passwords and tokens that the vault files hold today, the Proxmox credentials of the Terraform stacks |
| Recovery              | Outside the lab                                   | The [recovery material](#recovery-material)                                                               |

A secret that a host can generate is never delivered: a run registers its public
part where it is needed, as the [replication key](./zfs-replication.md#access)
is. OpenBao holds the second class alone.

## The server

### Placement

OpenBao (2.7.3, the package of nixpkgs 26.11) runs in `secrets-pve1`, a NixOS
container on pve1 built on the [LXC framework](./proxmox-lxc.md), with the
`common`, `comin`, `monitoring`, and `openbao-server` roles and no other
service. The container is unprivileged, has no swap, and declares no startup
order, since [nothing waits for it](#starts-without-the-server). The module's
hardened unit (a dynamic user, a private user namespace, no swap) starts in such
a container with the nesting feature that the framework enables and no setting
relaxed (NixOS 26.11, OpenBao 2.7.3, Proxmox VE 9.3.1).

Four directories of the node are bind mounts of the container, as the
[NAS state](./nas-lxc-container.md#112-samba-state-directory-on-the-host) is, so
they survive its replacement:

| Under `/var/lib/openbao-state/secrets-pve1/` | In the container                                                         | Holds                                                  |
| :------------------------------------------- | :----------------------------------------------------------------------- | :----------------------------------------------------- |
| `storage`                                    | `/var/lib/private`, which holds the state directory of the server's unit | The Raft storage                                       |
| `seal`                                       | `/var/lib/openbao-seal`, read-only                                       | The seal key                                           |
| `keys`                                       | `/var/lib/openbao-keys`                                                  | The listener's key pair and the local login's key pair |
| `snapshots`                                  | `/var/lib/openbao-snapshots`                                             | The daily snapshots                                    |

The four belong to the container's root, with mode `0700`. The server's unit
runs as a dynamic user, whose state directory systemd keeps under
`/var/lib/private` and hands to that user: the mount is the parent, so that the
node declares no owner for a directory that systemd owns. The unit receives the
seal key, the listener's key pair, and the certificate of the local login as
systemd credentials. The [backup](#backup) section says what covers each.

### Seal

The server uses the static seal: it unseals at start with a 32-byte key read
from a file. The operator generates the key on the workstation, where it joins
the [recovery material](#recovery-material), and Ansible writes it to the `seal`
directory. It is the one secret that Ansible takes from a file of the
workstation, since nothing in the server's own start may depend on the server.

The key file sits on the node that holds the storage, so the seal protects what
leaves the node without it (a snapshot, the node's backup of the state) and
nothing against the node's root or a copy of both directories. OpenBao (2.7.3)
recommends the static seal only where a source of trust in the environment
supplies the key, and no such source holds it on pve1.

The server therefore starts unattended. A key carries an identifier, made of the
date it was generated on and a serial, after which its file is named, and the
storage holds its root key encrypted with one seal key. The host's configuration
names the current key and the previous one by their identifiers. A rotation
takes three steps:

1. Ansible writes the new key to the `seal` directory. The configuration then
   names it as the current one and the old one as the previous one, and the
   server restarts.
2. The operator rotates the root key, which OpenBao stores under the current
   seal key.
3. The previous key leaves the configuration.

Until the second step the old key alone opens the storage: OpenBao (2.7.3) moves
the stored root key to the current seal key by itself only where recovery keys
exist, and the [first start](#first-start) generates none. The seal accepts one
previous key, so a rotation ends before the next one starts.

### Storage, listener, and restarts

The storage is OpenBao's integrated Raft storage, on a single node. The one
listener serves HTTPS on port 8200, with the web interface off. An audit device
declared in the configuration writes every request to the journal.

The listener answers the server's own metrics without a login: the
[monitoring backends](#monitoring) hold none, and a token for them would be a
long-lived one. The configuration declares the telemetry settings, without which
the server answers a scrape with status 400 (OpenBao 2.7.3).

The nixpkgs module does not restart the server at an activation, because a
restart seals the storage. This server unseals by itself, so the role restores
the restart: a changed setting or package takes effect at the activation that
brings it.

### Certificates

Every certificate of the design is self-signed, with an ECDSA P-256 key, valid
ten years, and generated when it is missing: by a unit of its host, or by
`scripts/run-openbao.sh` on the workstation.

| Certificate    | Generated on                   | Names and usage                                              | Public part                                            |
| :------------- | :----------------------------- | :----------------------------------------------------------- | :----------------------------------------------------- |
| Listener       | The server                     | The server's lab name and `localhost`; server authentication | Committed; every client verifies the server against it |
| Local login    | The server                     | Client authentication                                        | Registered at the first start                          |
| Host login     | Each NixOS host with the agent | Client authentication                                        | Committed                                              |
| Operator login | The workstation                | Client authentication                                        | Committed                                              |

The committed certificates are in `config/nix/certificates/`, which the flake
and the two run scripts read. `scripts/run-ansible.sh` mounts the directory in
its container, from where a playbook copies the listener's certificate to the
monitoring backends. The listener's certificate is committed again only if the
`keys` directory is lost.

The public parts are committed because the repository is the one channel that
reaches every consumer: comin carries it to the NixOS hosts, and the
[declaration](#declaration) registers the logins from it. OpenBao sets no place
for them: a login certificate is registered through the API, and a client
verifies the server against a local file. A committed certificate shows a public
key, its names, and its dates. The alternatives each move the delivery
elsewhere:

- **Logins registered by hand through the API** leave the declaration, so who
  logs in is no longer reviewed with the configuration.
- **A private authority** leaves one certificate to commit, and adds a key to
  protect and a signed certificate to deliver to each host.
- **A publicly trusted certificate for the listener** takes that one out of the
  repository, and publishes its names; it is a [Security](./README.md#security)
  todo item.

### First start

The server initializes itself at its first start, through OpenBao's declarative
self-initialization, which requires an automatic seal. It enables certificate
logins and registers two of them, each with its policy: `operator-admin`, from
the committed certificate, and `server-local`, from the local certificate. The
root token of the initialization is revoked and never returned, and no recovery
keys are generated. The initialization runs once per storage. Its configuration
is a Nix function of the role,
`config/nix/roles/openbao-server/first-start.nix`, which the
[temporary instance](#the-temporary-instance) evaluates too.

## Access model

### Paths

The secrets are in one versioned key-value mount, `lab`. A secret is one JSON
value, a string, a number, a list, or a map, under the field `value`.

| Path under `lab/`                    | Holds                                                                | Read by                                                                   |
| :----------------------------------- | :------------------------------------------------------------------- | :------------------------------------------------------------------------ |
| `provisioning/terraform/<name>`      | What a stack needs to reach an API                                   | `operator-provisioning`                                                   |
| `provisioning/ansible/all/<name>`    | What Ansible renders on any host                                     | `operator-provisioning`                                                   |
| `provisioning/ansible/<host>/<name>` | What Ansible renders on one host                                     | `operator-provisioning`                                                   |
| `hosts/<host>/<name>`                | What the services of one NixOS host read                             | `host-<host>`                                                             |
| `shared/<name>`                      | A secret read both by a NixOS host and by another host or by Ansible | The host logins the declaration grants it to, and `operator-provisioning` |

The prefixes are the scopes: a run reads the provisioning and shared paths and
no host's, and a host reads its own and what it was granted. A secret moves from
`provisioning/ansible/` to `hosts/` when its workload moves to a NixOS host.

### Logins

Every login is a TLS client certificate registered under a name, with one
policy. A client always names the entry it logs in under, since a certificate
can be registered under two. There is no password login and no long-lived token.

- **`operator-admin`** supplies and removes secrets, reads the canary and no
  other value, registers a certificate, saves and restores a snapshot, and
  rotates the root key. Its policy guards against a mistake, not against its
  holder: a login that registers certificates can register one under any policy.
- **`operator-provisioning`** is the same certificate with a read-only policy.
  The two scripts log in under it, for a token that lasts eight hours, well
  above the longest run.
- **`host-<host>`** is a NixOS host that runs the agent.
- **`server-local`** is the server itself: it applies the declaration, creates
  the generated secrets, and takes the snapshots. It administers the policies
  and the logins, so its key is worth the operator's. Its rights on the secrets
  are narrower, as a guard against a fault of its unit: it lists their names,
  creates one, the canary excepted, and neither reads nor replaces a value.

A Debian host has no login: Ansible renders its secrets, as it does today.

Three behaviors of OpenBao (2.7.3) shape the policies:

- **A write needs `create` where the path holds nothing and `update` where it
  holds a secret**, one whose versions are deleted included. `create` alone is
  therefore the right of `server-local` on the secrets, and a path is free again
  only once the operator removed the secret with its versions.
- **The root key rotation needs `update` and `sudo` together** on
  `sys/rotate/root`, and takes no key share.
- **A snapshot carries the valid tokens** to the store that restores it. The
  tokens of `operator-admin` and `server-local` therefore last fifteen minutes,
  against 32 days for a login that sets no lifetime.

### Declaration

The mount, the policies, the password policies, the logins, and the secrets are
Nix data of the `openbao-server` role, `declaration.nix`, built from the
committed certificates. The role's program, `apply-declaration.sh`, applies them
as `server-local` and removes the policies, the password policies, and the
logins that are no longer declared. A unit on the server runs it at every
activation and at every start of the server, and fails instead of starting a
server that someone stopped. Enrolling a host is therefore a commit that comin
deploys, and the host test of the server asserts who reads what. No value is
ever in Nix.

The unit never removes `operator-admin`, `server-local`, or their policies,
whatever the declaration says, and the host test asserts it. Without them
nothing could log in, and the server gives no root token to fall back on. If
both are lost, the operator removes the storage, lets the server initialize
again, and restores the newest snapshot of a store with the canary in the
`snapshots` directory.

### Generated and supplied secrets

Every secret is declared with its path and its kind:

- **Generated.** A value that the lab chooses: a password from a declared
  password policy, or random bytes of a declared length and encoding. The unit
  asks OpenBao to generate it and creates it only where the path holds nothing,
  so a value is created once and never replaced.
- **Supplied.** A value that someone else issues, such as the token of a
  notification service or the credentials of a device. The operator writes it
  through the API. A second unit, on a timer, runs the program's check, which
  fails while a supplied secret is missing and names it, so that a missing value
  raises an alert without failing a deployment.

The unit never removes a secret. To rotate a generated one, the operator removes
it with its versions and starts the unit, and its consumers read the new value
at their next rendering. A secret that also protects stored data, such as the
password of a backup repository, is not rotated this way: the operations guide
has its procedure.

**A storage is new only when the operator says so.** The unit creates no secret
and registers no host login until the path `provisioning/canary` exists. Only
the operator's tooling creates it, once: the
[temporary instance](#the-temporary-instance) at a first run, and the
[migration](#migration) for the lab that exists. A server that lost its storage
therefore generates nothing, and serves no host, before its snapshot is
restored.

## Delivery

Both scripts take the store's address and certificate from two environment
variables, `BAO_ADDR` and `BAO_CACERT`, which the `bao` client reads as well.
They default to the server and to its committed certificate. The scripts pass
the token to their tool through the environment, by name, so that no printed
command holds it.

### Ansible

Each secret is one variable of the inventory, defined by a lookup and named as
its vault variable is today, without the `vault_` prefix. Its definition sits
where the vault file did: among the variables of all hosts, with a path under
`all/`, or among those of one host, with a path under that host's name. A secret
that only some hosts have stays defined for those hosts alone. No role defines
one in its own variables, which a test inventory could not override.

`scripts/run-ansible.sh` logs in before the run. The Molecule inventory defines
the variables its scenarios read with fixed values, so no test needs a server.

The lookups use the `community.hashi_vault` collection (7.1.0) and the Python
library it requires, both added to the Ansible image. Its project tests it
against HashiCorp Vault alone; Ansible's built-in URL lookup against the
key-value API is the fallback.

### Terraform

`scripts/run-terraform.sh` logs in, reads the Proxmox root credentials from
`provisioning/terraform/proxmox-root-<node>`, a map of a username and a
password, and passes them to the stacks as input variables declared ephemeral,
which Terraform (1.10 and later) omits from the state and the plan.

The API tokens that the first stack creates take the same route. That stack
exposes them as a sensitive output in place of the file it writes today, and the
script reads the output at each run and passes it on as an ephemeral variable.
Nothing writes to the store during a run.

The state still holds the tokens: the `bpg/proxmox` provider (0.111.1) returns a
token's value as an attribute of its resource. It stays in the secret files set,
and outside OpenBao, since a rebuild of the server's own guest reads it first.

### NixOS hosts

A host that imports the `openbao-agent` role declares what it reads: for each
secret, a name, the path, and the units that read it. The role runs the OpenBao
Agent (`services.openbao-agent` of nixpkgs 26.11), which logs in with the host's
certificate and renders each secret to a root-only file. It reads the store
again every five minutes, the agent's default for static secrets, and restarts
the declared units when a file changes. The agent sets no owner on a file, so
each declared unit receives its secret as a systemd credential loaded from that
file.

The host's key pair and the rendered files are under `/var/lib/openbao-agent`.
On a container that directory is a bind mount from
`/var/lib/openbao-agent-state/<host>` on the node, so a replaced container keeps
its login and its secrets. It is in no backup: a lost key is enrolled again, and
the files are rendered again.

## Starts without the server

The server depends on pve1, and a guest can fail to start. These rules keep that
from stopping the lab:

- **A host starts from its files.** No unit waits for the server or for the
  agent. A unit whose file does not exist yet does not start, and the first
  rendering starts it. The delivered secrets are static, so a rendered file
  never expires.
- **Nothing in the server's start reads from the server.** The seal key is a
  file of the node, and neither pve1 nor the container asks the server for
  anything in order to start. A key that pve1 needs in order to boot could not
  live in the server alone.
- **The operator's access does not pass through it.** The operator's SSH key
  stays authorized on every host by the configuration, and the
  [temporary instance](#the-temporary-instance) serves the runs while the server
  is down.
- **Alerting reads rendered files.** The notification path never asks the server
  for anything.

## Recovery material

What rebuilds the store, in a gitignored directory of the main checkout,
`config/openbao/`, which a run from a worktree reads there:

- The seal key and every earlier one, each named after its identifier: the
  backup of the set keeps every snapshot, and a snapshot opens only in an
  instance that declares, as its current or its previous key, the seal key that
  its root key was stored under when it was taken.
- The operator's key. Its certificate is the committed one.
- The newest snapshot that passed its [verification](#backup), as `store.snap`.
  Its modification time is its age.

The `recovery-material` mode of `scripts/run-openbao.sh` generates the first
seal key and the operator's key pair where none of the three files exists, and
generates no part beside one that exists. The directory joins the set that
`scripts/backup-secrets.sh` copies outside the lab, where it replaces the vault
files and the secret variable files as the migration empties them. That set is
protected by a password that no host of the lab holds, which is why the seal key
may sit beside a snapshot there and not in the node's backup.
`scripts/backup-secrets.sh` refuses a checkout without the operator's key, such
as a fresh clone, where a snapshot would lack the set.

## The temporary instance

`scripts/run-openbao.sh` runs OpenBao on the workstation, from the operations
shell, with the server's seal keys and first start configuration and a listener
certificate of its own, on the loopback interface, with storage in a scratch
directory. It declares the newest seal key of the recovery material as the
current one and the one before it as the previous one. It has a key pair of its
own for `server-local`: the first start registers it, and after a restore
`operator-admin` does, since a snapshot holds the certificate of the server that
saved it. It prints the two variables for the two scripts, and the Ansible
container joins the host's network for a run against it. The fetch of the
[backup](#backup) starts it to prove a snapshot of the server: it restores the
snapshot, reads the canary, and stops. A run of the lab has three uses for it:

- **First run.** The lab has no server and no secret yet, so the script refuses
  a checkout that holds a snapshot. It creates `provisioning/canary` and applies
  the [declaration](#declaration) with the program the server's unit runs, which
  creates every generated secret, and it lists the supplied ones for the
  operator to write. Ansible and Terraform then read from the instance to build
  pve1 and the container, and the instance's snapshot is restored into the
  server.
- **Rebuild.** The same, starting from the newest verified snapshot.
- **Outage.** With pve1 down, the instance serves the runs from the newest
  verified snapshot.

A first run and a rebuild save a snapshot into the recovery material when they
stop, and remove the storage only when that snapshot holds its last write: the
Raft index did not move while it was saved. A write that a run makes after that
check is lost with the storage, so the runs end before the instance stops. A
rebuild replaces a server that is lost: its snapshot takes the place of the one
it started from, and the age starts again. A first run also saves one once the
secrets are generated and supplied, before any run reads them. A rebuild and an
outage state the age of the snapshot and wait for the operator's confirmation: a
run renders what the snapshot holds, which rolls back a secret that was rotated
since. In an outage the script takes no snapshot, so what is written there is
lost with it: secrets are written to the server alone.

Every restore, into the instance and at the handover, is without the force
option. OpenBao (2.7.3) checks a snapshot against the seal key that was the
current one where it was saved, not against the key that its root key is stored
under: a snapshot saved between the first two steps of a [rotation](#seal)
restores into an instance that declares the new key alone, which then seals. The
script therefore reads the canary after a restore, as `operator-admin`, and
fails on an instance that sealed.

The handover is a snapshot restore into a server that declares the seal keys of
the instance. The operator then replaces the certificate of `server-local`,
which the snapshot holds as the workstation's, with the server's own, and the
unit applies the declaration.

## Backup

| Directory   | Covered by                                                                                                                        |
| :---------- | :-------------------------------------------------------------------------------------------------------------------------------- |
| `storage`   | The snapshots. It is in no file backup: a copy of a live database is not a snapshot.                                              |
| `snapshots` | The node's nightly job, and the verified copy outside the lab.                                                                    |
| `keys`      | The node's nightly job. Both key pairs can be generated again; a restored pair spares a new commit of the listener's certificate. |
| `seal`      | The recovery material alone.                                                                                                      |

OpenBao has no scheduled snapshot (2.7.3), so three steps make the copies:

- **Daily, on the server.** A timer saves a snapshot into the `snapshots`
  directory, as `server-local`, under a name that carries the time of the save
  and whether the store holds `provisioning/canary`. It keeps the last seven of
  each of the two kinds, so a server that lost its storage and initialized again
  does not push out the snapshots of the store that it replaces.
- **Nightly, on pve1.** The `restic-backup-nas-state` job of pve1 covers the
  `snapshots` and `keys` directories, as the
  [Backups specification](./backups.md) requires of a stateful container. Its
  repository is on another pool of pve1, so this copy survives the node's system
  pool, not the node. Its password is a delivered secret, so the seal key stays
  out of it.
- **Outside the lab.** `scripts/backup-secrets.sh` fetches the newest snapshot
  from pve1, of either kind, before it backs the set up, restores it into a
  temporary instance, and reads `provisioning/canary` from it. Only a snapshot
  that passed replaces the one in the recovery material, under the time of its
  save, and one that is older than it, as after a rebuild, leaves it in place. A
  snapshot that stays behind the server, with pve1 out of reach, without a
  snapshot, or with a newest one that is refused, does not hold the set back:
  the script backs it up as it is, then reports the fetch and, when every
  destination holds the set, ends with a status of its own. A shell without the
  tools of the fetch ends the run before the backup.

The copy outside the lab is the only one that survives pve1, and it is as old as
the last run of that script, which the operator starts by hand after supplying
or rotating a secret. The warning that the two run scripts print for a set
without a backup does not see a write to the store.

## Monitoring

- **The server.** The [monitoring backend](./monitoring-alerting.md) reads it
  from both replica hosts through two jobs, which verify it against the
  committed certificate (Prometheus 3.15.0 and the Blackbox exporter 0.28.0
  accept a self-signed certificate that is not an authority as the authority).
  The `secrets-store` job scrapes the server's own metrics, so `InstanceDown`
  reports a server that is down, and one whose certificate no longer matches the
  committed one. The `blackbox-http-secrets-store` job probes `/v1/sys/health`,
  which answers 200 only when the server is initialized, unsealed, and active,
  so the `BlackboxHttpProbeFailed` rule, extended to the job, reports a server
  that answers and is sealed.
- **The audit device.** The server fails a request that its audit device cannot
  record, with status 500 (OpenBao 2.7.3), and its health endpoint still
  answers 200. A rule reads the two failure counters of the server's metrics.
- **Its units.** The node exporter of the `monitoring` role exposes the unit
  states, so `SystemdUnitFailed` covers the server, the snapshot timer, the unit
  that applies the declaration, and the one that checks the supplied secrets.
- **The snapshots.** A collector on pve1, a timer of the monitoring role, writes
  `openbao_snapshot_newest_timestamp_seconds` from the names of the files in the
  `snapshots` directory: one series for each kind of snapshot, 0 for a kind
  without one. A rule reports a newest snapshot that is stale, whatever its
  kind. A server that lost its storage and initialized again answers its health
  endpoint and saves a snapshot every day, so a second rule reports a newest
  snapshot without the canary in a directory that holds one with it. The
  [Monitoring Alerting specification](./monitoring-alerting.md#618-secrets-store)
  holds the rules.
- **The agents.** `SystemdUnitFailed` covers an agent's unit on a host that runs
  the node exporter.

Not covered, each a
[Monitoring and alerting](./README.md#monitoring-and-alerting) todo item: an
agent that runs and cannot log in, since it retries without failing, which
includes a host certificate that expired; the age of the copy outside the lab;
and a certificate close to its expiry, the listener's included.

## Migration

The lab exists, so the server is first built with today's files, and the
temporary instance is proven on scratch instances before anything depends on it.
The rows of the [status table](#implementation-status) are in rollout order.

- **A playbook moves the vault.** Run once by the operator, as `operator-admin`,
  it follows a tracked list that maps each vault variable to its path. It
  creates `provisioning/canary` and each value that is missing, fails on a path
  whose value differs from the vault's, logs no value, and reports each path as
  written, equal, or differing, so a second run after a failure is safe. A mode
  of `scripts/run-terraform.sh` does the same for the root credentials of the
  nodes, which are in a Terraform variable file. Both are removed with the last
  vault file.
- **A secret is declared after its value moved.** The unit then finds it in
  place, and never generates a second value for a password that is in use.
- **A variable has one source.** In one step it gains its lookup, loses its
  `vault_` name wherever the inventory and the templates read it, and leaves its
  vault file, and the check-mode run of the playbooks that use it predicts no
  change.
- **A check closes the migration.** Once the last vault file is gone, a test
  fails on a variable under `config/ansible` whose name starts with `vault_`.
- **A file leaves the secret files set when it is empty.** A file whose consumer
  cannot read the store yet, such as the device secrets, stays in the set.
- **The pages follow each row:** the secrets rules of the agent instructions,
  the entries of the four scripts in the operational scripts guide, and the
  secret files section of the Backups specification.
