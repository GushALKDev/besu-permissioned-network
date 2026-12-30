#!/usr/bin/env bash
# Drill: the only RPC node crashes. Consensus does not depend on it, clients do.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools
require_healthy_network
trap 'quiet docker compose up -d' EXIT

rpc_answers() { cast block-number --rpc-url "$RPC_URL" >/dev/null 2>&1; }

rpc_answers || fail "the RPC node should answer before the drill"
quiet docker compose kill rpc
! rpc_answers || fail "the RPC endpoint still answers"
pass "clients lose access: $RPC_URL does not answer"

elapsed=$(seconds_for_blocks validator-1 5)
pass "the validators produce 5 more blocks in ${elapsed}s without the RPC node"

started=$SECONDS
target=$(height validator-1)
quiet docker compose up -d rpc
wait_until 90 "the RPC node catches up" height_at_least rpc "$target"
rpc_answers || fail "the RPC endpoint does not answer"
pass "the RPC node answers and has caught up $((SECONDS - started))s after it starts"
require_healthy_network
