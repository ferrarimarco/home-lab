#!/bin/sh

# Stands in for the service command of the gateway's firmware on the test
# instance: it accepts the calls the gateway role makes, so any other call
# fails the write task, and records them in order for the verify playbook.

set -o errexit
set -o nounset

case "$*" in
restart_dnsmasq | restart_samba | restart_sshd | restart_wireless)
  echo "$*" >>/var/lib/gateway-service/calls
  ;;
*)
  echo "Unsupported service arguments: $*" >&2
  exit 1
  ;;
esac
