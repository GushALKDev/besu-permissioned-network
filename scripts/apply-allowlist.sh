#!/usr/bin/env bash
# Copies .network/permissions_config.toml to every running node, so that all lists stay identical.
# Validators reload it through the PERM API. The RPC node has no PERM API, so it is restarted.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

for node in "${VALIDATORS[@]}" rpc; do
  docker compose exec -T "$node" sh -c 'cat >/data/permissions_config.toml' <"$ALLOWLIST"
done
for node in "${VALIDATORS[@]}"; do
  log "$node: $(node_rpc "$node" perm_reloadPermissionsFromFile)"
done
quiet docker compose restart rpc
require_healthy_network
log "The five nodes use the same allowlists"
