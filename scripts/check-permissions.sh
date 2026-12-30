#!/usr/bin/env bash
# Checks the node allowlist and the account allowlist. Each rejection has a positive control, so a
# broken setup cannot look like a working permission rule.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools
require_healthy_network

enode=$(node_enode outsider)
listed=false
unlist_outsider() {
  local node
  for node in "${VALIDATORS[@]}"; do
    node_rpc "$node" perm_removeNodesFromAllowlist "[[\"$enode\"]]" >/dev/null
  done
  listed=false
}
cleanup() {
  if $listed; then unlist_outsider || true; fi
  quiet docker compose --profile outsider rm --stop --force outsider || true
}
trap cleanup EXIT

# --- Same lists everywhere ---
# Besu rewrites the file in lower case and in its own line order.
normalised() { tr '[:upper:]' '[:lower:]' | sort; }
for node in "${VALIDATORS[@]}" rpc; do
  docker compose exec -T "$node" cat /data/permissions_config.toml </dev/null | normalised |
    cmp -s - <(normalised <"$ALLOWLIST") ||
    fail "$node has a different allowlist file"
done
pass "the five nodes hold identical allowlists"

# --- Account allowlist ---
recipient=$(account_address investor-1)
expected="Sender account not authorized to send transactions"

if output=$(send_tx unlisted "$recipient" --value 0 2>&1); then
  fail "the RPC node accepted a transaction from an unlisted account"
fi
[[ $output == *"$expected"* ]] || fail "unexpected rejection reason: $output"
pass "RPC node rejects the unlisted account: $expected"

raw=$(cast mktx --rpc-url "$RPC_URL" --keystore "$ACCOUNTS_DIR/unlisted" --password-file "$ACCOUNTS_DIR/password" \
  --legacy --gas-price 0 --gas-limit 21000 "$recipient" --value 0)
if output=$(node_rpc validator-1 eth_sendRawTransaction "[\"$raw\"]" 2>&1); then
  fail "a validator accepted a transaction from an unlisted account"
fi
[[ $output == *"$expected"* ]] || fail "unexpected rejection reason: $output"
pass "a validator applies the same rule on its own"

[[ $(send_tx prospect "$recipient" --value 0 | jq -r .status) == 0x1 ]] || fail "control: a listed account was rejected"
pass "control: the same transaction from a listed account is mined"

# --- Node allowlist ---
# A listed node has 4 listed peers at most, so a fifth would be the outsider. Fewer than 4 is not a
# failure: Besu can drop a duplicate connection between two listed nodes and redial it later.
outsider_isolated() {
  local node peers
  peers_are outsider 0 && [[ $(height outsider) == 0 ]] || return 1
  for node in "${VALIDATORS[@]}" rpc; do
    peers=$(peer_count "$node") && ((peers <= 4)) || return 1
  done
}

quiet docker compose up -d --no-deps outsider
wait_until 60 "the outsider answers RPC" height outsider
hold_while 10 "the unlisted node connected to the network" outsider_isolated
pass "the unlisted sixth node stays at 0 peers and block 0 for 10 s"

# The outsider restarts because Besu redials static nodes only once a minute.
listed=true
for node in "${VALIDATORS[@]}"; do
  node_rpc "$node" perm_addNodesToAllowlist "[[\"$enode\"]]" >/dev/null
done
quiet docker compose --profile outsider restart --timeout 5 outsider
wait_until 90 "control: the outsider joins once it is listed" height_at_least outsider 1
pass "control: the same node connects and syncs once the validators list it"

unlist_outsider
wait_until 30 "the outsider is disconnected after removal" peers_are outsider 0
pass "removing it from the lists disconnects it"
