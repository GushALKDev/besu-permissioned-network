#!/usr/bin/env bash
# Starts the network, generating keys and genesis on the first run.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools

[[ -e $NETWORK_DIR/config/genesis.json ]] || scripts/setup.sh
quiet docker compose up -d
log "Waiting for five connected nodes that import blocks"
require_healthy_network
log "Network is up. Chain ID $(cast chain-id --rpc-url "$RPC_URL"), height $(cast block-number --rpc-url "$RPC_URL"), RPC $RPC_URL"
