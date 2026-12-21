{
  pkgs,
  lib,
  options,
  bootstrapPublicKeys,
  ...
}:

{
  # Identity & Localization
  time.timeZone = "Etc/UTC";
  i18n.defaultLocale = "en_US.UTF-8";

  # User Configuration
  users.users = {
    ferrarimarco = {
      isNormalUser = true;
      # Pinned so bind-mounted data on privileged LXC hosts keeps consistent
      # ownership (host UID 1000 = container UID 1000); see the NAS spec,
      # section 5. Verified as a no-op for already-deployed hosts.
      uid = 1000;
      extraGroups = [
        "wheel"
        "networkmanager"
      ];
      openssh.authorizedKeys.keys = bootstrapPublicKeys;
    };
  };

  security.sudo = {
    enable = true;
    wheelNeedsPassword = false;
  };

  # System Maintenance
  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Deduplicate files in the store to save disk space
    auto-optimise-store = true;
    # Allow the user 'wheel' (sudo) to run nix commands
    trusted-users = [
      "root"
      "@wheel"
    ];
  };

  # Automatically remove old build inputs periodically
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  # Essential Tools
  environment.systemPackages = with pkgs; [
    vim
    git
    curl
    wget
    tmux
  ];

  services = {
    openssh = {
      enable = true;
      settings = {
        ChallengeResponseAuthentication = lib.mkDefault "no";
        GSSAPIAuthentication = lib.mkDefault "no";
        KbdInteractiveAuthentication = lib.mkDefault false;
        PasswordAuthentication = lib.mkDefault false;
        PermitEmptyPasswords = lib.mkDefault "no";
        PermitRootLogin = lib.mkDefault "no";
        UseDns = lib.mkDefault false;
        X11Forwarding = lib.mkDefault false;
      };
    };
  };

  # The state version is a fact of each host, the release its data was created
  # with, so this role sets none. NixOS falls back to the release in use for a
  # host that declares none, and that value moves with every release upgrade.
  # The NixOS test framework sets the same value on its nodes, with a priority
  # between that fallback and a default, so the assertion accepts no definition
  # weaker than a default.
  assertions = [
    {
      assertion = options.system.stateVersion.highestPrio <= (lib.mkDefault { }).priority;
      message = "The host declares no system.stateVersion: set it in the host's configuration.nix to the NixOS release the host is created on, and never change it afterwards.";
    }
  ];
}
