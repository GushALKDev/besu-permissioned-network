#!/usr/bin/env bash
# Token scenario on the permissioned network. It shows that the two controls are independent: the
# network allowlist decides who may send transactions, the token decides who may hold the asset.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools
[[ -e $NETWORK_DIR/contracts.json ]] || fail "deploy the token first: scripts/deploy-token.sh"

contract() { jq -er ".$1" "$NETWORK_DIR/contracts.json"; }
token=$(contract SecurityToken)
registry=$(contract IdentityRegistry)
lockup=$(contract LockupModule)
investor_1=$(account_address investor-1)
investor_2=$(account_address investor-2)
prospect=$(account_address prospect)

call() { cast call --rpc-url "$RPC_URL" "$@"; }
status_of() { jq -r .status; }
must_send() { [[ $(send_tx "$@" | status_of) == 0x1 ]] || fail "transaction from $1 failed: $3"; }
# Whole tokens. Every amount below is a whole number of tokens.
balance() {
  local wei
  wei=$(call "$token" "balanceOf(address)(uint256)" "$1") || return 1
  cast from-wei "${wei%% *}" | cut -d. -f1
}
units() { cast to-wei "$1"; }

# Registering the same investor again only refreshes the record, so the scenario can run repeatedly.
expiry=$(($(cast block latest --field timestamp --rpc-url "$RPC_URL") + 365 * 86400))
register="registerIdentity(address,uint16,bool,uint64)"
must_send agent "$registry" "$register" "$investor_1" 724 true "$expiry"
must_send agent "$registry" "$register" "$investor_2" 276 true "$expiry"
pass "the agent registers two investors"

before_1=$(balance "$investor_1")
must_send issuer "$token" "mint(address,uint256)" "$investor_1" "$(units 1000)"
[[ $(balance "$investor_1") == $((before_1 + 1000)) ]] || fail "wrong balance after the mint"
pass "the issuer mints 1000 tokens to investor 1"

# Deploy.s.sol sets a 365 day lockup. The agent shortens it through the module's own setter.
must_send agent "$lockup" "setLockupPeriod(uint64)" "$((365 * 86400))"
amount=$(units 250)
can_transfer() { call "$token" "canTransfer(address,address,uint256)(bool)" "$investor_1" "$1" "$amount"; }
[[ $(can_transfer "$investor_2") == false ]] || fail "the 365 day lockup should block the transfer"
must_send agent "$lockup" "setLockupPeriod(uint64)" 1
[[ $(can_transfer "$investor_2") == true ]] || fail "the transfer should be allowed after shortening the lockup"
pass "the lockup blocks the transfer at 365 days and allows it once the agent sets 1 second"

before_2=$(balance "$investor_2")
must_send investor-1 "$token" "transfer(address,uint256)" "$investor_2" "$amount"
[[ $(balance "$investor_2") == $((before_2 + 250)) ]] || fail "wrong balance after the transfer"
pass "investor 1 transfers 250 tokens to investor 2"

# The prospect is in the network allowlist but not in the token's identity registry.
must_send prospect "$token" "approve(address,uint256)" "$investor_1" 0
pass "network control: the prospect is allowlisted, its transaction is mined"

error="RecipientNotVerified(address)"
if output=$(call --from "$investor_1" "$token" "transfer(address,uint256)" "$prospect" "$amount" 2>&1); then
  fail "the token accepted an unverified recipient"
fi
[[ $output == *"$(cast sig "$error")"* ]] || fail "unexpected revert reason: $output"
# An explicit gas limit skips the estimation, so the revert also happens on chain.
receipt=$(send_tx investor-1 "$token" "transfer(address,uint256)" "$prospect" "$amount" --gas-limit 500000) || true
[[ $(status_of <<<"$receipt") == 0x0 ]] || fail "the transfer to the prospect should be mined and reverted"
[[ $(balance "$prospect") == 0 ]] || fail "the prospect holds tokens"
pass "token control: a transfer to the same prospect reverts with $error"

log "The same account passes the network control and fails the token control."
