_: {
  imports = [
    ../../roles/common
    ../../roles/proxmox-lxc
    ../../roles/comin
    ../../roles/monitoring
    ../../roles/openbao-server
  ];

  networking.hostName = "secrets-pve1";

  # comin selects the configuration by hostname and asserts at build time
  # that it is non-empty, while the upstream module forces it empty unless
  # the guest manages it (see the hostname note in the proxmox-lxc spec).
  proxmoxLXC.manageHostName = true;

  homeLab.secretsStore = {
    # The name under which the lab's DNS answers for this guest, which the
    # clients verify against the listener's certificate
    name = "secrets-pve1.edge.lab.ferrari.how";
    # The seal key of the recovery material that the storage's root key is
    # stored under. A rotation names the new key here and this one as the
    # previous one, once the node holds the new key's file.
    sealKeys.current = "20261220-1";
  };

  # The release this guest's storage was created with
  system.stateVersion = "26.11";
}
