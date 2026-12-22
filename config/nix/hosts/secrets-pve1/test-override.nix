{ pkgs, ... }:

let
  keysDirectory = "/var/lib/openbao-keys";

  # The key of the committed certificate of the operator is outside the
  # repository, so the test logs in with pairs of its own: the operator's, and
  # the one of a host that the declaration of the test enrolls.
  certificates =
    pkgs.runCommand "secrets-store-test-certificates" { nativeBuildInputs = [ pkgs.openssl ]; }
      ''
        mkdir "$out"
        for name in operator host; do
          openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc -days 3650 \
            -subj "/CN=test-$name" -addext "extendedKeyUsage=clientAuth" \
            -keyout "$out/$name-key.pem" -out "$out/$name.pem"
        done
      '';

  roleDeclaration = import ../../roles/openbao-server/declaration.nix {
    operatorCertificateFile = "${certificates}/operator.pem";
    localCertificateFile = "${keysDirectory}/local.pem";
  };

  # The declaration of the role, with a host, a generated secret, and a
  # supplied one, none of which it holds yet
  declaration = roleDeclaration // {
    policies = roleDeclaration.policies // {
      host-alpha = ''
        path "${roleDeclaration.mount}/data/hosts/alpha/*" {
          capabilities = ["read"]
        }
      '';
    };
    hostLogins.host-alpha = {
      certificateFile = "${certificates}/host.pem";
      tokenLifetime = "1h";
    };
    secrets = [
      {
        path = "hosts/alpha/key";
        kind = "randomBytes";
        bytes = 32;
        encoding = "base64";
      }
      {
        path = "provisioning/ansible/all/supplied";
        kind = "supplied";
      }
    ];
  };
in
{
  extraConfig =
    { config, lib, ... }:
    let
      sealKeyFile = "/var/lib/openbao-seal/${config.homeLab.secretsStore.sealKeys.current}.key";
    in
    {
      homeLab.secretsStore = {
        operatorCertificateFile = "${certificates}/operator.pem";
        inherit declaration;
      };

      # A declaration that lost the host, and what the unit never removes: the
      # login of the operator, its policy, and the policy of the server
      specialisation.without-the-protected.configuration.homeLab.secretsStore.declaration = lib.mkForce (
        declaration
        // {
          policies = removeAttrs declaration.policies [
            "host-alpha"
            "operator-admin"
            "server-local"
          ];
          logins = removeAttrs declaration.logins [ "operator-admin" ];
          hostLogins = { };
        }
      );

      # Ansible delivers the seal key to the node, whose directory the
      # container mounts
      systemd.services.test-seal-key = {
        description = "Seal key of the test";
        requiredBy = [ "openbao.service" ];
        before = [ "openbao.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          if [ ! -e ${sealKeyFile} ]; then
            install --directory --mode 0700 "$(dirname ${sealKeyFile})"
            head --bytes 32 /dev/urandom > ${sealKeyFile}
          fi
        '';
      };

      environment.systemPackages = [
        pkgs.jq
        pkgs.openssl
      ];
    };

  extraTestScript = ''
    print("--- Verifying the secrets store ---")
    keys = "${keysDirectory}"
    store = f"BAO_ADDR=https://localhost:8200 BAO_CACERT={keys}/listener.pem"
    apply_unit = "openbao-apply-declaration.service"
    check_unit = "openbao-check-supplied-secrets.service"
    logins = {
        "operator-admin": ("${certificates}/operator.pem", "${certificates}/operator-key.pem"),
        "operator-provisioning": ("${certificates}/operator.pem", "${certificates}/operator-key.pem"),
        "host-alpha": ("${certificates}/host.pem", "${certificates}/host-key.pem"),
        "server-local": (f"{keys}/local.pem", f"{keys}/local-key.pem"),
    }

    # Annotated: the test driver checks the types, and the linter reads a file
    # with a bare function definition as Python
    def bao_as(entry: str, command: str) -> str:
        certificate, key = logins[entry]
        login = f"{store} bao login -no-store -token-only -method=cert -client-cert={certificate} -client-key={key} name={entry}"
        return f"token=\"$({login})\" && {store} BAO_TOKEN=\"$token\" bao {command} 2>&1"

    def expect_denied(entry: str, command: str) -> None:
        answer = machine.fail(bao_as(entry, command))
        assert "permission denied" in answer, f"Expected a refusal for lack of a right from {entry}: {command}, got: {answer}"

    def expect_value(entry: str, path: str, expected: str) -> None:
        actual = machine.succeed(bao_as(entry, f"kv get -mount=lab -field=value {path}")).strip()
        assert actual == expected, f"Expected {expected} at {path} for {entry}, got: {actual}"

    def unit_property(unit: str, name: str) -> str:
        return machine.succeed(f"systemctl show --property={name} --value {unit}").strip()

    def expect_run(unit: str) -> None:
        machine.wait_until_succeeds(f"systemctl show --property=ActiveState --value {unit} | grep --line-regexp --extended-regexp 'inactive|failed' > /dev/null", timeout=120)
        result = unit_property(unit, "Result")
        assert result == "success", f"The last run of {unit} ended with: {result}"

    def expect_in_journal(unit: str, text: str) -> None:
        machine.wait_until_succeeds(f"journalctl --unit={unit} --output=cat | grep --fixed-strings '{text}' > /dev/null", timeout=60)

    def wait_until_unsealed() -> None:
        machine.wait_until_succeeds(f"{store} bao status -format=json | jq --exit-status '.initialized and (.sealed | not) and .is_self and .type == \"static\"' > /dev/null", timeout=120)

    # The first start: a key pair for the listener and one for the server's
    # own login, generated before the server, which reads them, and the seal
    # key, as credentials
    machine.wait_for_unit("openbao.service")
    wait_until_unsealed()
    mode = machine.succeed(f"stat --format='%a %U' {keys}").strip()
    assert mode == "700 root", f"Expected the keys directory to be root's alone, got: {mode}"
    credentials = machine.succeed("ls /run/credentials/openbao.service").split()
    assert credentials == ["listener-key.pem", "listener.pem", "local.pem", "seal-current"], f"Unexpected credentials of the server: {credentials}"
    user = unit_property("openbao.service", "User")
    assert user == "openbao" and unit_property("openbao.service", "DynamicUser") == "yes", f"Expected the server to run as a dynamic user, got: {user}"
    for name, usage in (("listener", "TLS Web Server Authentication"), ("local", "TLS Web Client Authentication")):
        text = machine.succeed(f"openssl x509 -in {keys}/{name}.pem -noout -text")
        assert "ASN1 OID: prime256v1" in text and usage in text and "CA:FALSE" in text, f"Unexpected certificate {name}: {text}"
        machine.succeed(f"openssl x509 -in {keys}/{name}.pem -noout -checkend {3649 * 86400}")
        machine.fail(f"openssl x509 -in {keys}/{name}.pem -noout -checkend {3651 * 86400}")
    names = machine.succeed(f"openssl x509 -in {keys}/listener.pem -noout -ext subjectAltName")
    assert "DNS:secrets-pve1.edge.lab.ferrari.how, DNS:localhost" in names, f"Unexpected names of the listener: {names}"
    key_pairs = machine.succeed(f"sha256sum {keys}/*")

    # The declaration at the start, on a storage without the canary: the
    # operator and the server log in, the host does not, nothing is generated,
    # and the server cannot say that the storage is new
    expect_in_journal(apply_unit, "Mount lab: created")
    expect_run(apply_unit)
    expect_in_journal(apply_unit, "provisioning/canary does not exist")
    machine.fail(bao_as("host-alpha", "token lookup"))
    expect_denied("server-local", "kv put -mount=lab -cas=0 provisioning/canary value=canary")
    listing = machine.succeed(bao_as("server-local", "kv list -format=json -mount=lab") + " || true").strip()
    assert listing == "{}", f"Expected an empty store before the canary, got: {listing}"

    # The check of the supplied secrets, by its timer's unit
    machine.succeed("systemctl is-active openbao-check-supplied-secrets.timer")
    machine.succeed(bao_as("operator-admin", "kv put -mount=lab -cas=0 provisioning/canary value=canary"))
    machine.fail(f"systemctl start {check_unit}")
    assert unit_property(check_unit, "ActiveState") == "failed", "The check passes while a supplied secret is missing"
    expect_in_journal(check_unit, "provisioning/ansible/all/supplied")
    machine.succeed(bao_as("operator-admin", "kv put -mount=lab provisioning/ansible/all/supplied value=supplied"))
    machine.succeed(f"systemctl start {check_unit}")

    # An activation runs the unit again, which, the canary in place, enrolls
    # the host and generates the secret
    first_run = unit_property(apply_unit, "InvocationID")
    machine.succeed("/run/current-system/bin/switch-to-configuration test 2>&1")
    assert unit_property(apply_unit, "InvocationID") != first_run, "An activation did not run the unit of the declaration"
    expect_run(apply_unit)
    expect_in_journal(apply_unit, "Secret hosts/alpha/key: created")

    # Who reads what
    size = machine.succeed(bao_as("host-alpha", "kv get -mount=lab -field=value hosts/alpha/key") + " | base64 --decode | wc --bytes").strip()
    assert size == "32", f"Expected a generated key of 32 bytes for the host, got: {size}"
    expect_denied("host-alpha", "kv get -mount=lab provisioning/canary")
    expect_denied("host-alpha", "kv put -mount=lab hosts/alpha/key value=replaced")
    expect_value("operator-provisioning", "provisioning/canary", "canary")
    expect_value("operator-provisioning", "provisioning/ansible/all/supplied", "supplied")
    expect_denied("operator-provisioning", "kv get -mount=lab hosts/alpha/key")
    expect_denied("operator-provisioning", "kv put -mount=lab provisioning/written value=written")
    expect_value("operator-admin", "provisioning/canary", "canary")
    expect_denied("operator-admin", "kv get -mount=lab hosts/alpha/key")
    expect_denied("operator-admin", "kv get -mount=lab provisioning/ansible/all/supplied")
    expect_denied("operator-admin", "kv put -mount=lab provisioning/canary value=replaced")
    expect_denied("server-local", "kv get -mount=lab hosts/alpha/key")
    expect_denied("server-local", "kv put -mount=lab hosts/alpha/key value=replaced")

    # A restart: the server unseals by itself, on the same storage and with
    # the same key pairs
    machine.succeed("systemctl restart openbao.service")
    wait_until_unsealed()
    expect_value("operator-provisioning", "provisioning/canary", "canary")
    assert machine.succeed(f"sha256sum {keys}/*") == key_pairs, "A restart replaced a key pair"

    # A declaration without the host, the operator's login, and the policies
    # of the operator and of the server removes the host alone
    machine.succeed("/run/current-system/specialisation/without-the-protected/bin/switch-to-configuration test 2>&1")
    wait_until_unsealed()
    expect_run(apply_unit)
    expect_in_journal(apply_unit, "Policy host-alpha: removed")
    expect_in_journal(apply_unit, "Login host-alpha: removed")
    machine.fail(bao_as("host-alpha", "token lookup"))
    expect_value("operator-admin", "provisioning/canary", "canary")
    machine.succeed(f"systemctl start {apply_unit}")
  '';
}
