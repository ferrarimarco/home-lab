resource "proxmox_virtual_environment_vm" "vm_100" {
  provider = proxmox.pve1

  name          = "hl01"
  description   = "Managed by Terraform"
  node_name     = var.proxmox_virtual_environment_hosts["pve1"].node_name
  vm_id         = 100
  scsi_hardware = "virtio-scsi-single"

  agent {
    enabled = true
    # Trim the disks right after a clone or a disk move, so the copy does not
    # hold the blocks the guest had already freed until its own fstrim timer
    trim = true
  }

  # A change Proxmox applies at the next start (the agent options, a serial
  # device) otherwise restarts the guest during the apply, with no silence in
  # place. The apply leaves such a change pending with a warning, and fails
  # when the guest must be off; silence the alerts, then restart the guest
  # from the node.
  reboot_after_update = false

  bios            = "ovmf"
  keyboard_layout = "en-us"
  machine         = "q35"

  cpu {
    cores = 3
    type  = "host"
  }

  memory {
    dedicated = 8192
    floating  = 0
  }

  network_device {
    bridge       = "vmbr0"
    disconnected = false
    firewall     = true
    mac_address  = "BC:24:11:D4:F6:64"
    model        = "virtio"
    mtu          = 0
    queues       = 0
    rate_limit   = 0
    trunks       = null
    vlan_id      = 0
  }

  disk {
    datastore_id = "local-zfs"
    discard      = "on"
    interface    = "scsi0"
    iothread     = true
    size         = 64
    ssd          = true
  }

  efi_disk {
    datastore_id      = "local-zfs"
    file_format       = "raw"
    pre_enrolled_keys = false
    type              = "4m"
  }

  # Coral PCI
  hostpci {
    device = "hostpci0"
    id     = "0000:03:00"
    pcie   = true
    rombar = true
    xvga   = false
  }

  # iGPU
  hostpci {
    device = "hostpci1"
    id     = "0000:00:02"
    pcie   = true
    rombar = true
    xvga   = true
  }

  initialization {
    datastore_id         = "local-zfs"
    interface            = "ide2"
    network_data_file_id = "local:snippets/cloud-init-hl01-network.yaml"
    user_data_file_id    = "local:snippets/cloud-init-hl01-user-data.yaml"
  }

  # The guest's kernel has a console on ttyS0. Without the device its serial
  # getty exits and restarts in a loop, and `qm terminal` has no console to
  # attach to.
  serial_device {}

  operating_system {
    type = "l26"
  }
}

resource "proxmox_virtual_environment_vm" "vm_101" {
  provider = proxmox.pve1

  name          = "hl02"
  description   = "Managed by Terraform - NixOS VM hl02"
  node_name     = var.proxmox_virtual_environment_hosts["pve1"].node_name
  vm_id         = 101
  scsi_hardware = "virtio-scsi-pci"

  agent {
    enabled = true
    # Trim the disks right after a clone or a disk move, so the copy does not
    # hold the blocks the guest had already freed until its own fstrim timer
    trim = true
  }

  # A change Proxmox applies at the next start (the agent options, a serial
  # device) otherwise restarts the guest during the apply, with no silence in
  # place. The apply leaves such a change pending with a warning, and fails
  # when the guest must be off; silence the alerts, then restart the guest
  # from the node.
  reboot_after_update = false

  bios            = "ovmf"
  keyboard_layout = "en-us"
  machine         = "q35"

  cpu {
    cores = 2
    type  = "host"
  }

  memory {
    dedicated = 4096
    floating  = 0
  }

  network_device {
    bridge      = "vmbr0"
    mac_address = "BC:24:11:D4:F6:65"
    model       = "virtio"
  }

  # OS Disk (SCSI for /dev/sda compatibility with Disko and TRIM support)
  disk {
    datastore_id = "local-zfs"
    discard      = "on"
    file_format  = "raw"
    interface    = "scsi0"
    size         = 20
    ssd          = true
  }

  # EFI Disk (Required for OVMF/UEFI)
  efi_disk {
    datastore_id      = "local-zfs"
    file_format       = "raw"
    pre_enrolled_keys = false
    type              = "4m"
  }

  # CDROM for NixOS Custom Installer ISO. The reference follows the file: an
  # image upgrade uploads the installer under a new name and removes the old
  # one.
  cdrom {
    interface = "ide2"
    file_id   = proxmox_virtual_environment_file.nixos_installer_x86_64_iso_pve1.id
  }

  # If there's no bootloader on scsi0, EFI should fall back to ide2, where the
  # installer ISO is mounted
  boot_order = ["scsi0", "ide2"]

  # The guest's kernel has a console on ttyS0. Without the device its serial
  # getty exits and restarts in a loop, and `qm terminal` has no console to
  # attach to.
  serial_device {}

  operating_system {
    type = "l26"
  }
}
