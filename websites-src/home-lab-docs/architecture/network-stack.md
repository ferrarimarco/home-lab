# Design Spec: Network Stack

## Implementation Status

| Component / Feature                                   | Status                | Details                                                                                                                                                                                                |
| :---------------------------------------------------- | :-------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Gateway DHCP and lease DNS**                        | **Fully Implemented** | The gateway's dnsmasq serves DHCP and lease names, managed through the `gateway_dhcp` inventory values and the `gateway-dnsmasq` playbook, which the Molecule test covers (Rationale).                 |
| **Unbound and CoreDNS Compose stack**                 | **Fully Implemented** | The node role's stack behind `configure_network_stack`, which the Molecule test enables; no host enables it yet, so the `network-stack-coredns` scrape job renders zero targets (Roles and placement). |
| **Nix resolver role on hl02**                         | **Missing**           | Unbound and CoreDNS as NixOS modules, with the zone data in a JSON file that Ansible reads as well (Roles and placement).                                                                              |
| **Twin resolver on pve2 and VRRP address**            | **Missing**           | The second instance and the keepalived address in the infrastructure range (Roles and placement).                                                                                                      |
| **Infrastructure address range and static addresses** | **Missing**           | The address plan in the inventory and a static address per host in its own toolchain (Addressing).                                                                                                     |
| **Edge zone and reverse zone in CoreDNS**             | **Missing**           | Server, gateway, and CNAME records generated from the inventory (Zones and names).                                                                                                                     |
| **Client zone on the router**                         | **Missing**           | The router's LAN domain moves to a client zone after the resolver switch (Staged route).                                                                                                               |

## Goal

The lab's server names resolve from a resolver pair that the lab declares, and
infrastructure addressing is declared where each host is declared. The router
keeps DHCP for ephemeral clients and answers their lease names.

## Rationale

Cloudflare is the authoritative name server for the root zone (`ferrari.how`),
configured by hand. Inside the lab, the dnsmasq instance on the gateway is the
DHCP server for the `10.0.0.0/8` subnet and answers the `edge.lab.ferrari.how`
zone from its DHCP leases without being authoritative for it
([dnsmasq-discuss](https://lists.thekelleys.org.uk/pipermail/dnsmasq-discuss/2008q4/002670.html)).
It forwards everything else to its local DNS over TLS listener
(`dnspriv_enable=1`, verified 2026-10-23), and the
[gateway role](../guides/development/ansible.md#the-gateway-role) manages its
settings through the `gateway_dhcp` inventory values.

After a router reboot, that dnsmasq does not know the hosts until they renew
their leases, so their names do not resolve. A reservation with a hostname
already lands in the router's `/etc/hosts` when dnsmasq starts (verified
2026-10-23: the five reservations are there as
`<address> <hostname>.edge.lab.ferrari.how`), and the end state takes the server
names off the router altogether.

The router keeps DHCP and lease DNS by decision; the rejected alternatives have
the lab dnsmasq that would replace it.

## Design

The design follows the walkthrough of
[How to totally control DNS in your home lab](https://www.virtualizationhowto.com/2025/08/how-to-totally-control-dns-in-your-home-lab/).

### Roles and placement

Three roles stay separate: Unbound resolves, CoreDNS is authoritative, and
dnsmasq on the gateway serves DHCP.

The resolver pair is the availability-critical piece, since the router stops
being a fallback for infrastructure names once its LAN domain changes. It runs
on hl02 and on a twin NixOS guest on pve2 once pve2 runs 24/7, the same Nix role
on both, with keepalived between them
([pihole-keepalived](https://github.com/matayto/pihole-keepalived)) on a VRRP
address in the infrastructure range. DHCP needs no address of its own: both
instances answer broadcasts. hl01 does not run the resolver because its CIFS
mounts need name resolution before Docker starts. raspberrypi2 is the fallback
for the second node if pve2 stays off for long, at the price of a second
implementation (the Compose stack).

The node role's Compose stack (Unbound as the private recursive resolver,
CoreDNS as the authoritative server for the `lab.ferrari.how` zone, behind
`configure_network_stack`) exists already. The Nix role re-expresses its Unbound
and CoreDNS configuration as NixOS modules and reads the zone data from a JSON
file in the repository, which Ansible reads as well, so the records have one
home.

### Addressing

Infrastructure addressing is declared where each host is declared, and the DHCP
server serves ephemeral clients only:

- An infrastructure range outside the dynamic pool (for example `10.0.0.0/24`,
  with the pool starting after it; the pool spans the whole `10.0.0.0/8` from
  `.2` and reservations are the only exclusion today), recorded in the inventory
  as the address plan.
- A static address per host in its own toolchain: NixOS interface options for
  hl02 and the pve2 twin, the cloud-init network data file that Terraform stages
  for hl01, the container network settings for nas-pve1, the interfaces file of
  the Proxmox nodes, and the host network configuration that the node role
  renders for raspberrypi2. The resolver hosts point at their local Unbound, so
  they boot without the router.
- Reservations shrink to pool guards during the transition and then to the
  devices whose configuration the lab does not own (the cameras); cam-1's manual
  assignment is then no longer needed.

### Zones and names

CoreDNS owns `edge.lab.ferrari.how`, from the inventory: server records, the
gateway record, and CNAME aliases for services, plus the reverse zone of the
infrastructure range, with the rest of `in-addr.arpa` forwarded as today. The
gateway's own name is a server record too: `gateway.edge.lab.ferrari.how`
resolves today only because the router writes `gateway.<LAN domain>` to its
hosts file, and the ChkWAN and ONT units reach the router by that name.

The router's LAN domain becomes a client zone: a child such as
`clients.edge.lab.ferrari.how`, which CoreDNS forwards to the router by longest
match, or a sibling under `lab.ferrari.how`. Dynamic clients get a name there
within one lease and nothing is renamed.

### Staged route

The sequence is gated by the resolver switch, not by the addresses: every static
host points at Unbound in its own configuration, and DHCP clients through option
6, before the router's LAN domain changes. Afterwards the router knows servers
only under the client zone, and a host still resolving through it loses every
server name at once. The pool carve-out and option 6 are `gateway_dhcp` values
in the inventory, which the `gateway-dnsmasq` playbook applies.

1. Unbound and CoreDNS on hl02. CoreDNS owns `edge.lab.ferrari.how` with the
   `file` plugin's `fallthrough` to the existing forward to the router for
   client lease names (available since CoreDNS 1.12.2; the stack pins 1.14.7).
   DHCP option 6 points at hl02 with the router second.
2. The twin on pve2 and the keepalived address; option 6 moves to it.
3. The router's LAN domain changes to the client zone, the fallthrough is
   dropped, the pool is carved, and the reservations shrink to the cameras.
4. Optionally, a dnsmasq pair with split pools takes over DHCP: with the servers
   static and only the cameras reserved, the pair has nothing but the camera
   reservations to agree on, and lease names stay cosmetic.

### Rejected alternatives

- Renaming the servers into `lab.ferrari.how`: every consumer carries the edge
  names.
- CoreDNS owning the edge zone with `fallthrough` to the router as the end
  state: two authorities for one zone; it is the transition device only.
- Two DNS addresses handed out by DHCP instead of a VRRP address: clients take
  the first server and fall back only after per-query timeouts, which gives
  degraded service rather than availability.
- A lab dnsmasq owning DHCP, DNS, and PXE as the first step: DHCP and DNS for
  every device in the house would then depend on pve1, hl02, and a comin-driven
  VM. It is the design of the former `provisioning/docker/dnsmasq` templates
  (last in the parent of commit `0b10e5da`: `dhcp-authoritative`, `bogus-priv`,
  `domain-needed`, `expand-hosts`, `no-hosts`, `no-resolv`, TFTP with a
  `pxe-service` entry, and four files re-read on SIGHUP for static hosts, DHCP
  reservations, upstream servers, and DHCP options). It gives one declarative
  configuration, CNAMEs included, and lets the DHCP server hand out the boot
  server itself, which drops the proxy DHCP responder of the
  [Network Boot Service](./network-boot.md) spec; it stays the optional stage 4.
