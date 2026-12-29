{
  config,
  lib,
  pkgs,
  ...
}:

# The server of the Secrets Management specification: OpenBao on integrated
# storage, which unseals with a key read from a file and initializes itself at
# its first start, and the units that apply the access model to it and save its
# snapshots.
let
  cfg = config.homeLab.secretsStore;

  # Bind mounts of the node in a container, so that they survive it
  sealDirectory = "/var/lib/openbao-seal";
  keysDirectory = "/var/lib/openbao-keys";
  snapshotsDirectory = "/var/lib/openbao-snapshots";
  # The server runs as a dynamic user, which reads neither directory: systemd
  # hands it the files it needs here
  credentialsDirectory = "/run/credentials/openbao.service";

  apiPort = 8200;
  # A single node has no peer, so the cluster port stays on loopback
  clusterPort = 8201;

  operatorCertificateFile = "${cfg.operatorCertificateFile}";

  firstStart = import ./first-start.nix {
    inherit operatorCertificateFile;
    localCertificateFile = "${credentialsDirectory}/local.pem";
  };

  declarationFile = pkgs.writeText "openbao-declaration.json" (builtins.toJSON cfg.declaration);

  programOf =
    name: runtimeInputs:
    lib.getExe (
      pkgs.writeShellApplication {
        inherit name runtimeInputs;
        text = builtins.readFile (./. + "/${name}.sh");
      }
    );
  clientTools = [
    config.services.openbao.package
    pkgs.coreutils
    pkgs.gnugrep
    pkgs.jq
  ];
  generateKeyPairs = programOf "generate-key-pairs" [
    pkgs.coreutils
    pkgs.openssl
  ];
  waitUntilActive = programOf "wait-until-active" clientTools;
  applyDeclaration = programOf "apply-declaration" clientTools;
  saveSnapshot = programOf "save-snapshot" (clientTools ++ [ pkgs.findutils ]);

  # What every program of the role takes to log in as the server itself, whose
  # key only root reads
  localLoginArguments = "${declarationFile} ${keysDirectory}/local-key.pem";

  # A unit that runs such a program, with the paths that it writes to
  localLoginUnit = command: writablePaths: {
    # A run never starts a server that someone stopped: it fails instead
    requisite = [ "openbao.service" ];
    after = [ "openbao.service" ];
    environment = {
      BAO_ADDR = "https://localhost:${toString apiPort}";
      BAO_CACERT = "${keysDirectory}/listener.pem";
      # The client looks for a stored token there, and a system unit has none
      HOME = "/var/empty";
    };
    serviceConfig = {
      Type = "oneshot";
      # The server answers before it is the active node, which a login needs
      ExecStartPre = waitUntilActive;
      ExecStart = command;
      CapabilityBoundingSet = "";
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ReadWritePaths = writablePaths;
    };
  };
  declarationUnit = mode: localLoginUnit "${applyDeclaration} ${mode} ${localLoginArguments}" [ ];
in
{
  options.homeLab.secretsStore = {
    name = lib.mkOption {
      type = lib.types.str;
      description = "The name that the clients reach the server under, which its listener certificate carries.";
    };

    sealKeys = {
      current = lib.mkOption {
        type = lib.types.strMatching "[0-9]{8}-[0-9]+";
        description = "The identifier of the seal key that the root key is stored under, after which its file in the seal directory is named.";
      };
      previous = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[0-9]{8}-[0-9]+");
        default = null;
        description = "The identifier of the seal key that a rotation replaces, until the root key is rotated.";
      };
    };

    operatorCertificateFile = lib.mkOption {
      type = lib.types.path;
      default = ../../certificates/operator.pem;
      description = "The certificate of the operator's two logins.";
    };

    declaration = lib.mkOption {
      inherit (pkgs.formats.json { }) type;
      default = import ./declaration.nix {
        inherit operatorCertificateFile;
        localCertificateFile = "${keysDirectory}/local.pem";
      };
      defaultText = lib.literalMD "the access model of `declaration.nix`";
      description = "The access model that the server's unit applies.";
    };
  };

  config = {
    services.openbao = {
      enable = true;
      settings = {
        ui = false;
        api_addr = "https://${cfg.name}:${toString apiPort}";
        cluster_addr = "https://127.0.0.1:${toString clusterPort}";
        storage.raft = {
          path = "/var/lib/openbao";
          node_id = config.networking.hostName;
        };
        listener.default = {
          type = "tcp";
          address = "0.0.0.0:${toString apiPort}";
          cluster_address = "127.0.0.1:${toString clusterPort}";
          tls_cert_file = "${credentialsDirectory}/listener.pem";
          tls_key_file = "${credentialsDirectory}/listener-key.pem";
          # The monitoring backends hold no login, and a token for them would
          # be a long-lived one
          telemetry.unauthenticated_metrics_access = true;
        };
        # Without a telemetry block the server answers a scrape with status
        # 400. The value is the default.
        telemetry.prometheus_retention_time = "24h";
        seal.static = {
          current_key_id = cfg.sealKeys.current;
          current_key = "file://${credentialsDirectory}/seal-current";
        }
        // lib.optionalAttrs (cfg.sealKeys.previous != null) {
          previous_key_id = cfg.sealKeys.previous;
          previous_key = "file://${credentialsDirectory}/seal-previous";
        };
        # The unit's standard output is the journal. A list, since OpenBao
        # reads nested objects as the labels of the block.
        audit = [
          {
            type = "file";
            path = "journal";
            options.file_path = "stdout";
          }
        ];
      }
      // firstStart;
    };

    networking.firewall.allowedTCPPorts = [ apiPort ];

    # Bind mounts of the node in a container, and directories elsewhere
    systemd.tmpfiles.rules = [
      "d ${keysDirectory} 0700 root root -"
      "d ${snapshotsDirectory} 0700 root root -"
    ];

    systemd.services = {
      openbao-keys = {
        description = "Key pairs of the secrets store";
        requiredBy = [ "openbao.service" ];
        before = [ "openbao.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${generateKeyPairs} ${keysDirectory} ${cfg.name}";
        };
      };

      openbao = {
        # The module leaves a running server alone at an activation, since a
        # restart seals a storage that someone then unseals by hand. This one
        # unseals by itself, so a changed setting takes effect when it arrives.
        restartIfChanged = lib.mkForce true;
        serviceConfig.LoadCredential = [
          "seal-current:${sealDirectory}/${cfg.sealKeys.current}.key"
          "listener.pem:${keysDirectory}/listener.pem"
          "listener-key.pem:${keysDirectory}/listener-key.pem"
          # The first start registers the login of the server itself from it
          "local.pem:${keysDirectory}/local.pem"
        ]
        ++ lib.optional (
          cfg.sealKeys.previous != null
        ) "seal-previous:${sealDirectory}/${cfg.sealKeys.previous}.key";
      };

      # Inactive once it ran, so each start of what wants it runs it again:
      # the server at its starts, and the target at every activation
      openbao-apply-declaration = declarationUnit "apply" // {
        description = "Declaration of the secrets store";
        wantedBy = [
          "multi-user.target"
          "openbao.service"
        ];
      };

      # Fails while a supplied secret is missing, and names it in the journal
      openbao-check-supplied-secrets = declarationUnit "missing-supplied" // {
        description = "Supplied secrets of the secrets store";
      };

      openbao-snapshot =
        localLoginUnit "${saveSnapshot} ${localLoginArguments} ${snapshotsDirectory}" [ snapshotsDirectory ]
        // {
          description = "Snapshot of the secrets store";
        };
    };

    systemd.timers = {
      openbao-check-supplied-secrets = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = "hourly";
      };

      # Before the nightly backup of the node, which covers the directory
      openbao-snapshot = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = "*-*-* 01:00:00 UTC";
      };
    };
  };
}
