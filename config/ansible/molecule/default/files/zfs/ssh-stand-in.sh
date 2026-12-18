#!/bin/sh

# Stands in for ssh on the Molecule instance that pulls: it accepts the one
# connection the pull script opens, from the replication account alone, and
# runs the command here, against the ZFS stand-in, which holds a copy of the
# source dataset for it. The source is unreachable while the file below
# exists.

set -o errexit
set -o nounset

if [ -e /var/lib/zfs-replication-test/source-unreachable ]; then
  echo "ssh: connect to host instance port 22: Connection timed out" >&2
  exit 255
fi

if [ "$(id -un)" != "zfs-pull" ]; then
  echo "The stand-in accepts the replication account alone, not $(id -un)" >&2
  exit 255
fi

if [ "$#" -ne 8 ] ||
  [ "$1 $2 $3 $4 $5 $6 $7" != "-i /etc/zfs-replication/id_ed25519 -o UserKnownHostsFile=/etc/zfs-replication/known_hosts -o IdentitiesOnly=yes zfs-pull@instance" ]; then
  echo "Unsupported ssh arguments: $*" >&2
  exit 255
fi

exec sh -c "$8"
