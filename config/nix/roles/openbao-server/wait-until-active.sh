#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# Waits until the secrets store is initialized, unsealed, and the active node,
# which a login needs, and fails after a minute. BAO_ADDR and BAO_CACERT name
# the store.

for _ in {1..60}; do
  if server_status="$(bao status -format=json 2>&1)" &&
    jq --exit-status '.initialized and (.sealed | not) and .is_self' <<<"${server_status}" >/dev/null; then
    exit 0
  fi
  sleep 1
done

echo "The secrets store is not initialized, unsealed, and active after a minute. Its last answer: ${server_status}" >&2
exit 1
