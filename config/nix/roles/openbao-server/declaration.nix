# The access model of the secrets store, which apply-declaration.sh applies. A
# plain function, so that scripts/run-openbao.sh evaluates it for the temporary
# instance without the flake.
{
  # The committed certificate of the operator's two logins
  operatorCertificateFile,
  # The certificate that the server generated for its own login
  localCertificateFile,
}:
let
  mount = "lab";
  # A snapshot carries the valid tokens to the store that restores it, so the
  # tokens of the logins that administer the store are short
  administrationTokenLifetime = "15m";
in
{
  inherit mount;

  # One policy per login, under the login's name
  policies = {
    # Writes any secret and reads the canary alone, which it creates once
    operator-admin = ''
      path "${mount}/data/*" {
        capabilities = ["create", "update"]
      }
      path "${mount}/data/provisioning/canary" {
        capabilities = ["create", "read"]
      }
      path "${mount}/metadata/*" {
        capabilities = ["list", "delete"]
      }
      path "auth/cert/certs/*" {
        capabilities = ["create", "update"]
      }
      path "sys/storage/raft/snapshot" {
        capabilities = ["read", "update"]
      }
      path "sys/rotate/root" {
        capabilities = ["update", "sudo"]
      }
    '';

    operator-provisioning = ''
      path "${mount}/data/provisioning/*" {
        capabilities = ["read"]
      }
      path "${mount}/data/shared/*" {
        capabilities = ["read"]
      }
    '';

    # Administers the policies and the logins, and saves snapshots. On the
    # secrets it lists the names and creates a value, and neither reads nor
    # replaces one. It cannot create the canary, which says that a storage is
    # new: only the operator's tooling does.
    server-local = ''
      path "sys/mounts/${mount}" {
        capabilities = ["create", "update", "read"]
      }
      path "sys/policies/acl" {
        capabilities = ["list"]
      }
      path "sys/policies/acl/*" {
        capabilities = ["create", "update", "delete"]
      }
      path "sys/policies/password" {
        capabilities = ["list"]
      }
      path "sys/policies/password/*" {
        capabilities = ["create", "update", "delete"]
      }
      path "sys/policies/password/+/generate" {
        capabilities = ["read"]
      }
      path "sys/tools/random/*" {
        capabilities = ["update"]
      }
      path "auth/cert/certs" {
        capabilities = ["list"]
      }
      path "auth/cert/certs/*" {
        capabilities = ["create", "update", "delete"]
      }
      path "${mount}/data/*" {
        capabilities = ["create"]
      }
      path "${mount}/data/provisioning/canary" {
        capabilities = ["deny"]
      }
      path "${mount}/metadata/*" {
        capabilities = ["list"]
      }
      path "sys/storage/raft/snapshot" {
        capabilities = ["read"]
      }
    '';
  };

  # The policies that a generated password follows, by name
  passwordPolicies = { };

  # Registered whatever the store holds
  logins = {
    operator-admin = {
      certificateFile = operatorCertificateFile;
      tokenLifetime = administrationTokenLifetime;
    };
    # Well above the longest run of the two scripts that log in under it
    operator-provisioning = {
      certificateFile = operatorCertificateFile;
      tokenLifetime = "8h";
    };
    server-local = {
      certificateFile = localCertificateFile;
      tokenLifetime = administrationTokenLifetime;
    };
  };

  # The NixOS hosts that run the agent, registered once the canary exists
  hostLogins = { };

  # Each with its path under the mount and its kind: password (with its
  # passwordPolicy), randomBytes (with its bytes and its encoding, base64 or
  # hex), or supplied
  secrets = [ ];
}
