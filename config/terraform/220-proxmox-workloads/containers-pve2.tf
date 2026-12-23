resource "proxmox_virtual_environment_container" "nas_pve2" {
  provider = proxmox.pve2

  description  = "Managed by Terraform - NixOS LXC NAS"
  node_name    = var.proxmox_virtual_environment_hosts["pve2"].node_name
  vm_id        = 201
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
    mac_address = "BC:24:11:E0:BB:F0"
  }

  disk {
    # pve2 has no local-zfs datastore; tank-hdd is its rootdir-capable pool.
    datastore_id = "tank-hdd"
    size         = 8 # GB - OS rootfs only; workload data is bind-mounted
  }

  operating_system {
    template_file_id = proxmox_virtual_environment_file.nixos_lxc_template_pve2.id
    # Selects PVE's native NixOS setup hooks, which write the container's
    # systemd-networkd configuration and /etc/hostname at start.
    type = "nixos"
  }

  initialization {
    hostname = "nas-pve2"

    ip_config {
      ipv4 {
        address = "dhcp"
      }
    }
  }

  # Bind mounts for ZFS datasets, parameterized via var.nas_container_bind_mounts
  dynamic "mount_point" {
    for_each = var.nas_container_bind_mounts["pve2"]
    content {
      volume = mount_point.value.host_path
      path   = mount_point.value.container_path
    }
  }

  # Persistent Samba state to survive container recreations. The host-side
  # directory must exist before the container first starts; see the NAS spec,
  # section 11.2.
  mount_point {
    volume = "/var/lib/samba-state/nas-pve2"
    path   = "/var/lib/samba"
  }

  # A container needs its template at creation alone: a template that an image
  # upgrade replaces leaves the container as it is.
  lifecycle {
    ignore_changes = [operating_system[0].template_file_id]
  }
}

resource "proxmox_virtual_environment_container" "photos_pve2" {
  provider = proxmox.pve2

  description  = "Managed by Terraform - NixOS LXC photo library"
  node_name    = var.proxmox_virtual_environment_hosts["pve2"].node_name
  vm_id        = 202
  unprivileged = true # The mount points are owned by the guest's mapped IDs
  started      = true

  # No startup order: the container serves no other guest.

  features {
    nesting = true
  }

  # Immich's documented recommendation, with machine learning enabled
  cpu {
    cores = 4
  }

  memory {
    dedicated = 8192
    swap      = 512
  }

  network_interface {
    name        = "eth0"
    bridge      = "vmbr0"
    mac_address = "BC:24:11:6D:EB:29"
  }

  disk {
    # pve2 has no local-zfs datastore; tank-hdd is its rootdir-capable pool.
    datastore_id = "tank-hdd"
    size         = 32 # GB - the system and the machine learning model cache
  }

  operating_system {
    template_file_id = proxmox_virtual_environment_file.nixos_lxc_template_pve2.id
    # Selects PVE's native NixOS setup hooks, which write the container's
    # systemd-networkd configuration and /etc/hostname at start.
    type = "nixos"
  }

  initialization {
    hostname = "photos-pve2"

    ip_config {
      ipv4 {
        address = "dhcp"
      }
    }
  }

  # The library dataset, as Immich's media location. The node owns it by the
  # service user's ID in the guest plus the offset of the container's ID map;
  # it must exist before the container first starts.
  mount_point {
    volume = "/tank-hdd/photos"
    path   = "/var/lib/immich"
  }

  # The Postgres state: on the node's root disk because Immich asks for a
  # database off the library's hard disk, and a bind mount so that it survives
  # a container recreation. Owned on the node like the library, by the guest's
  # Postgres ID.
  mount_point {
    volume = "/var/lib/postgresql-state/photos-pve2"
    path   = "/var/lib/postgresql"
  }

  # A container needs its template at creation alone: a template that an image
  # upgrade replaces leaves the container as it is.
  lifecycle {
    ignore_changes = [operating_system[0].template_file_id]
  }
}
