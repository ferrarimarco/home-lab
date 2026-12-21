_:

let
  # The module leaves the service user's IDs to NixOS to assign. They are
  # pinned because the Proxmox node owns the library dataset by them: the
  # dataset's owner there is this ID plus the offset of the container's ID
  # map (see the Photo Library spec, Placement).
  immichId = 800;
in
{
  # The photo library server of the Photo Library specification. The module's
  # defaults provide the rest: a local Postgres and a local cache, both
  # reached over Unix sockets, so no secrets file, and the machine learning
  # service with no acceleration device.
  services.immich = {
    enable = true;

    # An empty string listens on every interface: the phones and the import
    # tools reach the server over the lab network.
    host = "";
    openFirewall = true;
  };

  # The mode of the media location, which is the server's state directory. The
  # module's tmpfiles rule sets it to 0700, and systemd would reset it to its
  # default at each start of the server: the Proxmox node declares the library
  # dataset with one mode, so both set the same one.
  systemd.services.immich-server.serviceConfig.StateDirectoryMode = "0700";

  users.users.immich.uid = immichId;
  users.groups.immich.gid = immichId;
}
