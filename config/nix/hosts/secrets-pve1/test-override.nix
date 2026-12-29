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

      specialisation.without-the-protected.configuration = {
        # A declaration that lost the host, and what the unit never removes:
        # the login of the operator, its policy, and the policy of the server
        homeLab.secretsStore.declaration = lib.mkForce (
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
        # A changed setting of the server, which the activation restarts for
        services.openbao.settings.log_level = "debug";
      };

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
        pkgs.curl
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
    snapshots = "/var/lib/openbao-snapshots"
    snapshot_unit = "openbao-snapshot.service"
    logins = {
        "operator-admin": ("${certificates}/operator.pem", "${certificates}/operator-key.pem"),
        "operator-provisioning": ("${certificates}/operator.pem", "${certificates}/operator-key.pem"),
        "host-alpha": ("${certificates}/host.pem", "${certificates}/host-key.pem"),
        "server-local": (f"{keys}/local.pem", f"{keys}/local-key.pem"),
    }

    # Annotated: the test driver checks the types, and the linter reads a file
    # with a bare function definition as Python
    def bao_as(entry: str, command: str) -> str:
        return f"token=\"$({login_of(entry)})\" && {store} BAO_TOKEN=\"$token\" bao {command} 2>&1"

    def login_of(entry: str) -> str:
        certificate, key = logins[entry]
        return f"{store} bao login -no-store -token-only -method=cert -client-cert={certificate} -client-key={key} name={entry}"

    def expect_no_login(entry: str) -> None:
        answer = machine.fail(f"{login_of(entry)} 2>&1")
        assert "invalid certificate" in answer, f"Expected the server to know no login {entry}, got: {answer}"

    def expect_denied(entry: str, command: str) -> None:
        answer = machine.fail(bao_as(entry, command))
        assert "permission denied" in answer, f"Expected a refusal for lack of a right from {entry}: {command}, got: {answer}"

    def expect_value(entry: str, path: str, expected: str) -> None:
        actual = machine.succeed(bao_as(entry, f"kv get -mount=lab -field=value {path}")).strip()
        assert actual == expected, f"Expected {expected} at {path} for {entry}, got: {actual}"

    def unit_property(unit: str, name: str) -> str:
        return machine.succeed(f"systemctl show --property={name} --value {unit}").strip()

    def expect_new_run(unit: str, previous_run: str) -> None:
        machine.wait_until_succeeds(f"test \"$(systemctl show --property=InvocationID --value {unit})\" != '{previous_run}'", timeout=300)
        expect_run(unit)

    def expect_run(unit: str) -> None:
        # A run takes seconds, and minutes where the test runs on emulation
        machine.wait_until_succeeds(f"systemctl show --property=ActiveState --value {unit} | grep --line-regexp --extended-regexp 'inactive|failed' > /dev/null", timeout=900)
        result = unit_property(unit, "Result")
        assert result == "success", f"The last run of {unit} ended with: {result}"

    # Each start of the server runs the unit of the declaration, which the
    # next step would otherwise meet halfway
    def start_server(command: str) -> None:
        last_run = unit_property(apply_unit, "InvocationID")
        machine.succeed(command)
        wait_until_unsealed()
        expect_new_run(apply_unit, last_run)

    def expect_in_journal(unit: str, text: str) -> None:
        machine.wait_until_succeeds(f"journalctl --unit={unit} --output=cat | grep --fixed-strings '{text}' > /dev/null", timeout=300)

    def wait_until_unsealed() -> None:
        machine.wait_until_succeeds(f"{store} bao status -format=json | jq --exit-status '.initialized and (.sealed | not) and .is_self and .type == \"static\"' > /dev/null", timeout=300)

    # The snapshots of one kind, by the end of their names, oldest first
    def snapshot_names(suffix: str) -> list[str]:
        names = machine.succeed(f"ls {snapshots}").split()
        return sorted(name for name in names if name.endswith(f"Z{suffix}.snap"))

    # Starts the unit, and returns the name of the snapshot of the kind that
    # its run added
    def save_snapshot(suffix: str) -> str:
        names = snapshot_names(suffix)
        machine.succeed(f"systemctl start {snapshot_unit}")
        added = [name for name in snapshot_names(suffix) if name not in names]
        assert len(added) == 1, f"Expected one new snapshot named *Z{suffix}.snap, got: {added}"
        mode = machine.succeed(f"stat --format='%a %U' {snapshots}/{added[0]}").strip()
        assert mode == "600 root", f"Expected the snapshot to be root's alone, got: {mode}"
        return added[0]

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
    expect_in_journal("openbao.service", '"type":"request"')

    # The metrics that the monitoring backends scrape, without a login: the
    # seal state, which the server writes at an interval, and the failures of
    # the audit device, which the rule on them reads
    metrics = f"curl --silent --fail --cacert {keys}/listener.pem 'https://localhost:8200/v1/sys/metrics?format=prometheus'"
    machine.wait_until_succeeds(metrics + " | grep --extended-regexp '^vault_core_unsealed[{]cluster=\"[^\"]+\"[}] 1$' > /dev/null", timeout=300)
    for counter in ("vault_audit_log_request_failure", "vault_audit_log_response_failure"):
        machine.succeed(metrics + f" | grep --line-regexp '{counter} 0' > /dev/null")

    # The declaration at the start, on a storage without the canary: the
    # operator and the server log in, the host does not, nothing is generated,
    # and the server cannot say that the storage is new
    expect_in_journal(apply_unit, "Mount lab: created")
    expect_run(apply_unit)
    expect_in_journal(apply_unit, "provisioning/canary does not exist")
    expect_no_login("host-alpha")
    expect_denied("server-local", "kv put -mount=lab -cas=0 provisioning/canary value=canary")
    listing = machine.succeed(bao_as("server-local", "kv list -format=json -mount=lab") + " || true").strip()
    assert listing == "{}", f"Expected an empty store before the canary, got: {listing}"

    # The snapshot of a store without the canary, by its timer's unit, named
    # for its kind. Eight older files of each kind are in place: the run
    # removes those of its own kind beyond the newest seven, and none of the
    # other kind. Of the files that are not snapshots of the server, it
    # removes the one that a run left unfinished, and no other.
    machine.succeed("systemctl is-active openbao-snapshot.timer")
    schedule = machine.succeed("systemctl show --property=TimersCalendar,Triggers openbao-snapshot.timer")
    assert "OnCalendar=*-*-* 01:00:00 UTC" in schedule and f"Triggers={snapshot_unit}" in schedule, f"Unexpected timer of the snapshot: {schedule}"
    mode = machine.succeed(f"stat --format='%a %U' {snapshots}").strip()
    assert mode == "700 root", f"Expected the snapshots directory to be root's alone, got: {mode}"
    old_names = [f"store-2020010{day}T000000Z" for day in range(1, 9)]
    machine.succeed("touch " + " ".join(f"{snapshots}/{name}{suffix}.snap" for name in old_names for suffix in ("", ".without-canary")))
    foreign_names = ["notes", "store-by-hand.snap", "store-20200101T000000Z.snap.saved"]
    machine.succeed("touch " + " ".join(f"{snapshots}/{name}" for name in foreign_names + [".store-20200101T000000Z.snap.partial"]))
    new_name = save_snapshot(".without-canary")
    machine.fail(f"ls {snapshots}/.store-*.snap.partial")
    names = snapshot_names(".without-canary")
    assert names == [f"{name}.without-canary.snap" for name in old_names[2:]] + [new_name], f"Expected the newest seven snapshots of a store without the canary, got: {names}"
    names = snapshot_names("")
    assert names == [f"{name}.snap" for name in old_names], f"A store without the canary removed snapshots of one that has it, which leaves: {names}"
    expect_in_journal(snapshot_unit, "Snapshot store-20200101T000000Z.without-canary.snap: removed")
    program = unit_property(snapshot_unit, "ExecStart").split("path=")[1].split()[0]
    usage = machine.succeed(f"{program} --help")
    assert "Usage:" in usage and "Z.without-canary.snap" in usage, f"Unexpected usage text of the snapshot program: {usage}"
    machine.fail(program)

    # The check of the supplied secrets, by its timer's unit
    machine.succeed("systemctl is-active openbao-check-supplied-secrets.timer")
    schedule = machine.succeed("systemctl show --property=TimersCalendar,Triggers openbao-check-supplied-secrets.timer")
    # systemd prints the schedule as written or in its full form
    hourly = "OnCalendar=hourly" in schedule or "OnCalendar=*-*-* *:00:00" in schedule
    assert hourly and f"Triggers={check_unit}" in schedule, f"Unexpected timer of the check: {schedule}"
    machine.succeed(bao_as("operator-admin", "kv put -mount=lab -cas=0 provisioning/canary value=canary"))
    machine.fail(f"systemctl start {check_unit}")
    assert unit_property(check_unit, "ActiveState") == "failed", "The check passes while a supplied secret is missing"
    expect_in_journal(check_unit, "provisioning/ansible/all/supplied")
    machine.succeed(bao_as("operator-admin", "kv put -mount=lab provisioning/ansible/all/supplied value=supplied"))
    machine.succeed(f"systemctl start {check_unit}")

    # An activation runs the unit again, which, the canary in place, enrolls
    # the host and generates the secret
    last_run = unit_property(apply_unit, "InvocationID")
    machine.succeed("/run/current-system/bin/switch-to-configuration test 2>&1")
    expect_new_run(apply_unit, last_run)
    expect_in_journal(apply_unit, "Secret hosts/alpha/key: created")

    # The snapshot of a store with the canary removes the old files of its
    # own kind alone as well
    new_name = save_snapshot("")
    names = snapshot_names("")
    assert names == [f"{name}.snap" for name in old_names[2:]] + [new_name], f"Expected the newest seven snapshots of a store with the canary, got: {names}"
    names = snapshot_names(".without-canary")
    assert len(names) == 7, f"A store with the canary removed snapshots of one without it, which leaves: {names}"
    machine.succeed("ls " + " ".join(f"{snapshots}/{name}" for name in foreign_names))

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

    # A restart of the unit of the key pairs, which restarts the server: the
    # pairs stay in place, the server unseals by itself on the same storage,
    # and the unit applies the declaration again
    start_server("systemctl restart openbao-keys.service")
    expect_in_journal("openbao-keys.service", "Key pair listener: in place")
    expect_in_journal("openbao-keys.service", "Key pair local: in place")
    assert machine.succeed(f"sha256sum {keys}/*") == key_pairs, "A start replaced a key pair"
    expect_value("operator-provisioning", "provisioning/canary", "canary")

    # The unit refuses half of a pair, and the server does not start without
    # it. The check of the supplied secrets and the snapshot then fail, and
    # do not start a stopped server.
    machine.succeed(f"mv {keys}/local.pem /root/local.pem")
    machine.fail("systemctl restart openbao-keys.service")
    expect_in_journal("openbao-keys.service", "Half of the key pair local is missing")
    machine.fail("systemctl is-active openbao.service")
    machine.fail(f"systemctl start {check_unit}")
    machine.fail(f"systemctl start {snapshot_unit}")
    machine.fail("systemctl is-active openbao.service")
    machine.succeed(f"mv /root/local.pem {keys}/local.pem")
    start_server("systemctl start openbao.service")
    assert machine.succeed(f"sha256sum {keys}/*") == key_pairs, "The refusal replaced a key pair"

    # An activation restarts the server for a changed setting. Its declaration,
    # without the host, the operator's login, and the policies of the operator
    # and of the server, removes the host alone.
    last_start = unit_property("openbao.service", "InvocationID")
    last_run = unit_property(apply_unit, "InvocationID")
    machine.succeed("/run/current-system/specialisation/without-the-protected/bin/switch-to-configuration test 2>&1")
    assert unit_property("openbao.service", "InvocationID") != last_start, "The activation did not restart the server for a changed setting"
    wait_until_unsealed()
    expect_new_run(apply_unit, last_run)
    expect_in_journal(apply_unit, "Policy host-alpha: removed")
    expect_in_journal(apply_unit, "Login host-alpha: removed")
    expect_no_login("host-alpha")
    expect_value("operator-admin", "provisioning/canary", "canary")
    machine.succeed(f"systemctl start {apply_unit}")

    # A snapshot of the unit restores: the store loses what was written after
    # it, and keeps the canary
    new_name = save_snapshot("")
    machine.succeed(bao_as("operator-admin", "kv put -mount=lab provisioning/after-the-snapshot value=later"))
    expect_value("operator-provisioning", "provisioning/after-the-snapshot", "later")
    machine.succeed(bao_as("operator-admin", f"operator raft snapshot restore {snapshots}/{new_name}"))
    lookup = bao_as("operator-provisioning", "kv get -mount=lab -field=value provisioning/after-the-snapshot")
    machine.wait_until_succeeds(f"({lookup} || true) | grep --fixed-strings 'No value found' > /dev/null", timeout=300)
    expect_value("operator-provisioning", "provisioning/canary", "canary")
  '';
}
