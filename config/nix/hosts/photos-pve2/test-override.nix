_: {
  extraConfig = {
    # The sizing of the upstream Immich test: the server, the machine
    # learning service, and Postgres do not start in the default 1 GB.
    virtualisation = {
      cores = 2;
      memorySize = 4096;
      diskSize = 4096;
    };
  };

  extraTestScript = ''
    print("--- Verifying the photo library server ---")
    machine.wait_for_unit("immich-server.service")
    machine.wait_for_unit("immich-machine-learning.service")
    machine.wait_for_open_port(2283)
    # The path the monitoring backends probe, without authentication
    machine.wait_until_succeeds("curl -sSf http://localhost:2283/api/server/ping | grep pong > /dev/null", timeout=300)
    # The phones reach the server from the lab network, not from loopback
    machine.succeed("ss -tln | grep -F '*:2283' > /dev/null")
    # The Proxmox node declares the library dataset with this mode, which the
    # server's start must leave on the media location.
    mode = machine.succeed("stat --format=%a /var/lib/immich").strip()
    assert mode == "700", f"Expected the mode 700 on the media location, got: {mode}"
    # The Proxmox node owns the bind-mounted directories by these IDs plus the
    # offset of the container's ID map: a change here needs one there.
    for user, expected in (("immich", "800:800"), ("postgres", "71:71")):
        actual = machine.succeed(f"echo $(id -u {user}):$(id -g {user})").strip()
        assert actual == expected, f"Expected the IDs {expected} for {user}, got: {actual}"
    # The exporter names every collector it runs in its own success series:
    # the ones that would report the Proxmox node's state must be off.
    machine.wait_for_open_port(9100)
    metrics = machine.succeed("curl -sSf http://localhost:9100/metrics")
    assert 'collector="systemd"' in metrics, "Expected the systemd collector in the exporter's output"
    for collector in ("edac", "hwmon", "zfs"):
        assert f'collector="{collector}"' not in metrics, f"Expected the {collector} collector to be off"
  '';
}
