#!/usr/bin/env bash
# Deploys the ERC-3643 token with its own script, unmodified, from inside the submodule.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools
command -v forge >/dev/null || fail "forge is required"

[[ -e $TOKEN_REPO/lib/openzeppelin-contracts/contracts ]] ||
  fail "submodules are missing. Run: git submodule update --init --recursive"

# Three separate accounts. The issuer must be the broadcaster: the script's wiring calls are
# admin-gated and run as the broadcasting account.
RWA_ISSUER=$(account_address issuer)
RWA_AGENT=$(account_address agent)
RWA_CUSTODIAN=$(account_address custodian)
export RWA_ISSUER RWA_AGENT RWA_CUSTODIAN

# Build output and broadcast logs go to .network, so the submodule stays clean.
export FOUNDRY_OUT=$NETWORK_DIR/forge/out
export FOUNDRY_CACHE_PATH=$NETWORK_DIR/forge/cache
export FOUNDRY_BROADCAST=$NETWORK_DIR/forge/broadcast

log "Deploying from $(git -C "$TOKEN_REPO" rev-parse --short HEAD) as issuer $RWA_ISSUER"
(
  cd "$TOKEN_REPO"
  forge script script/Deploy.s.sol --rpc-url "$RPC_URL" --broadcast --legacy --with-gas-price 0 \
    --sender "$RWA_ISSUER" --keystore "$ACCOUNTS_DIR/issuer" --password-file "$ACCOUNTS_DIR/password"
) >"$NETWORK_DIR/deploy.log" 2>&1 || {
  tail -20 "$NETWORK_DIR/deploy.log" >&2
  fail "deployment failed, full output in .network/deploy.log"
}

chain_id=$(cast chain-id --rpc-url "$RPC_URL")
run=$FOUNDRY_BROADCAST/Deploy.s.sol/$chain_id/run-latest.json
jq -e '[.receipts[].status] | length > 0 and all(. == "0x1")' "$run" >/dev/null || fail "a deployment transaction failed"
jq '[.transactions[] | select(.transactionType == "CREATE") | {(.contractName): .contractAddress}] | add' "$run" \
  >"$NETWORK_DIR/contracts.json"
[[ -z $(git -C "$TOKEN_REPO" status --porcelain) ]] || fail "the deployment modified the submodule"

pass "$(jq '.receipts | length' "$run") deployment transactions mined, contracts:"
jq -r 'to_entries[] | "      \(.key) \(.value)"' "$NETWORK_DIR/contracts.json"
