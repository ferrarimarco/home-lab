resource "proxmox_virtual_environment_container" "nas_pve1" {
  provider = proxmox.pve1

  description  = "Managed by Terraform - NixOS LXC NAS"
  node_name    = var.proxmox_virtual_environment_hosts["pve1"].node_name
  vm_id        = 200
  unprivileged = false # Privileged: bind mounts keep host UID/GID (no idmap)
  started      = true

  # Start before the guests that mount this container's shares: Proxmox starts
  # the guests without an order after the ordered ones, so the clients need no
  # order of their own (node-local, like the shares). Samba listens about three
  # seconds after the container starts; the delay covers it with margin.
  startup {
    order    = 1
    up_delay = 15
  }

  features {
    nesting = true
  }

  # Tailscale needs the TUN device, which is not in the container's /dev by
  # default; see the NAS spec, section 13.3.
  device_passthrough {
    path = "/dev/net/tun"
  }

  cpu {
    cores = 2
  }

  memory {
    dedicated = 2048
    swap      = 512
  }

  network_interface {
    name        = "eth0"
    bridge      = "vmbr0"
    mac_address = "BC:24:11:0C:A3:DB"
  }

  disk {
    datastore_id = "local-zfs"
    size         = 8 # GB - OS rootfs only; workload data is bind-mounted
  }

  operating_system {
    template_file_id = proxmox_virtual_environment_file.nixos_lxc_template_pve1.id
    # Selects PVE's native NixOS setup hooks, which write the container's
    # systemd-networkd configuration and /etc/hostname at start.
    type = "nixos"
  }

  initialization {
    hostname = "nas-pve1"

    ip_config {
      ipv4 {
        address = "dhcp"
      }
    }
  }

  # Bind mounts for ZFS datasets, parameterized via var.nas_container_bind_mounts
  dynamic "mount_point" {
    for_each = var.nas_container_bind_mounts["pve1"]
    content {
      volume = mount_point.value.host_path
      path   = mount_point.value.container_path
    }
  }

  # Persistent Samba state to survive container recreations. The host-side
  # directory must exist before the container first starts; see the NAS spec,
  # section 11.2.
  mount_point {
    volume = "/var/lib/samba-state/nas-pve1"
    path   = "/var/lib/samba"
  }

  # Persistent Syncthing state (device keys, index database) to survive
  # container recreations, following the Samba state pattern; see the NAS
  # spec, section 12.4.
  mount_point {
    volume = "/var/lib/syncthing-state/nas-pve1"
    path   = "/var/lib/syncthing"
  }

  # Persistent Tailscale node state (the node key) to survive container
  # recreations, following the Samba state pattern; see the NAS spec,
  # section 13.3.
  mount_point {
    volume = "/var/lib/tailscale-state/nas-pve1"
    path   = "/var/lib/tailscale"
  }

  # A container needs its template at creation alone: a template that an image
  # upgrade replaces leaves the container as it is.
  lifecycle {
    ignore_changes = [operating_system[0].template_file_id]
  }
}

resource "proxmox_virtual_environment_container" "secrets_pve1" {
  provider = proxmox.pve1

  description = "Managed by Terraform - NixOS LXC secrets store"
  node_name   = var.proxmox_virtual_environment_hosts["pve1"].node_name
  vm_id       = 203
  # No startup order: no guest waits for the secrets store to start
  # (Secrets Management specification, Placement).
  unprivileged = true
  started      = true

  features {
    nesting = true
  }

  cpu {
    cores = 2
  }

  # A comin deployment peaks under 1.1 GB in this container. No swap: the
  # server's unit forbids it for the memory that holds the secrets.
  memory {
    dedicated = 1536
    swap      = 0
  }

  network_interface {
    name        = "eth0"
    bridge      = "vmbr0"
    mac_address = "BC:24:11:46:79:CD"
  }

  disk {
    datastore_id = "local-zfs"
    size         = 8 # GB - OS rootfs only; the store's state is bind-mounted
  }

  operating_system {
    template_file_id = proxmox_virtual_environment_file.nixos_lxc_template_pve1.id
    # Selects PVE's native NixOS setup hooks, which write the container's
    # systemd-networkd configuration and /etc/hostname at start.
    type = "nixos"
  }

  initialization {
    hostname = "secrets-pve1"

    ip_config {
      ipv4 {
        address = "dhcp"
      }
    }
  }

  # The state of the secrets store, bind mounts so that it survives a
  # container recreation. The node owns the four directories by the guest's
  # root plus the offset of the container's ID map, and they must exist before
  # the container first starts.

  # The Raft storage: systemd keeps the state directory of the server's unit,
  # which runs as a dynamic user, under this directory.
  mount_point {
    volume = "/var/lib/openbao-state/secrets-pve1/storage"
    path   = "/var/lib/private"
  }

  # The seal key, which Ansible delivers and the guest only reads.
  mount_point {
    volume    = "/var/lib/openbao-state/secrets-pve1/seal"
    path      = "/var/lib/openbao-seal"
    read_only = true
  }

  # The key pairs that the guest generates at its first start.
  mount_point {
    volume = "/var/lib/openbao-state/secrets-pve1/keys"
    path   = "/var/lib/openbao-keys"
  }

  mount_point {
    volume = "/var/lib/openbao-state/secrets-pve1/snapshots"
    path   = "/var/lib/openbao-snapshots"
  }

  # A container needs its template at creation alone: a template that an image
  # upgrade replaces leaves the container as it is.
  lifecycle {
    ignore_changes = [operating_system[0].template_file_id]
  }
}
