{
  lib,
  pkgs,
  modulesPath,
  ...
}:

{
  imports = [
    # Built-in NixOS profile for QEMU/KVM guests
    # Ref: https://github.com/NixOS/nixpkgs/blob/master/nixos/modules/profiles/qemu-guest.nix
    (modulesPath + "/profiles/qemu-guest.nix")
  ];

  # Standard VirtIO drivers for Proxmox
  boot.initrd.availableKernelModules = [
    "ahci"
    "ehci_pci"
    "sd_mod"
    "sr_mod"
    "uhci_hcd"
    "usbhid"
    "virtio_pci"
    "virtio_scsi"
  ];

  # Enable the QEMU Guest Agent
  services.qemuGuest.enable = lib.mkDefault true;

  # Enable growing the root partition on boot
  boot.growPartition = lib.mkDefault true;

  boot.kernelModules = [
    "kvm-intel" # KVM virtualization helper modules
  ];

  # The serial console is the one `qm terminal` and the xterm.js console of
  # Proxmox attach to. The kernel takes the last console listed as the system
  # console, and sends its messages to the one on the virtual display too.
  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0"
  ];

  # Proxmox gives every q35 VM an audio controller with no codec, which the
  # driver reports as an error at every boot.
  boot.blacklistedKernelModules = [ "snd_hda_intel" ];

  # Bootloader for UEFI VMs (Proxmox OVMF)
  # Wrapped in mkDefault so a specific legacy-BIOS VM can override this to use GRUB if ever needed.
  boot.loader.systemd-boot.enable = lib.mkDefault true;
  boot.loader.efi.canTouchEfiVariables = lib.mkDefault true;

  # Prevent systemd-boot from keeping infinitely many old generations,
  # which can eventually fill up the small /boot EFI partition.
  boot.loader.systemd-boot.configurationLimit = lib.mkDefault 10;

  environment.systemPackages = with pkgs; [
    pciutils # Useful for debugging Proxmox passthrough
  ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
