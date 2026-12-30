#!/usr/bin/env bash
# Drill: one of four validators crashes. Quorum is 3, so blocks must keep coming.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools
require_healthy_network
trap 'quiet docker compose up -d' EXIT

healthy=$(seconds_for_blocks rpc 8)
quiet docker compose kill validator-4
degraded=$(seconds_for_blocks rpc 8)
pass "8 blocks took ${degraded}s with 3 of 4 validators, ${healthy}s with all four"

[[ $(send_tx prospect "$(account_address investor-1)" --value 0 | jq -r .status) == 0x1 ]] ||
  fail "a transaction was not mined with one validator down"
pass "a transaction is mined with one validator down"

quiet docker compose up -d validator-4
require_healthy_network
pass "the validator is back and in sync"
