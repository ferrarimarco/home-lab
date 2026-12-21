_: {
  imports = [
    ../../roles/common
    ../../roles/proxmox-lxc
    ../../roles/comin
    ../../roles/monitoring
    ../../roles/photos
  ];

  networking.hostName = "photos-pve2";

  # comin selects the configuration by hostname and asserts at build time
  # that it is non-empty, while the upstream module forces it empty unless
  # the guest manages it (see the hostname note in the proxmox-lxc spec).
  proxmoxLXC.manageHostName = true;

  # The release this guest's data was created with. It selects the Postgres
  # major version, and so the directory of the database under its bind mount.
  system.stateVersion = "26.11";
}
