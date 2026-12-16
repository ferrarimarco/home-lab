#!/bin/sh

# Stands in for ssh on the test instance: it accepts the one connection the
# collector of the router's firmware state opens, and runs the command here,
# against the nvram stand-in. The router is unreachable while the file below
# exists.

set -o errexit
set -o nounset

if [ -e /run/router-unreachable ]; then
  echo "Connection timed out" >&2
  exit 255
fi

if [ "$#" -ne 8 ] ||
  [ "$1 $2 $3 $4 $5 $6 $7" != "-o BatchMode=yes -o ConnectTimeout=10 -p 1234 asuswrt_administrator_username@gateway.edge.lab.ferrari.how" ]; then
  echo "Unsupported ssh arguments: $*" >&2
  exit 255
fi

exec sh -c "$8"
