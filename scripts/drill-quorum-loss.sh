#!/usr/bin/env bash
# Drill: two of four validators crash. Two is below the quorum of 3, so the chain must stop. It is
# recovered twice after the same outage: starting only the two that crashed, then restarting all four.
# Usage: drill-quorum-loss.sh [outage seconds, default 20]
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools
trap 'quiet docker compose up -d' EXIT
outage=${1:-20}
settle=4 # a block in flight when the validators crash may still land
((outage > settle)) || fail "the outage must be longer than ${settle}s"

halted_at() { [[ $(height rpc) == "$1" ]]; }

# outage_and_recovery <label> <docker compose arguments...>: sets $recovery to the seconds from the
# recovery command to the first new block.
outage_and_recovery() {
  local label=$1 crashed halted started
  shift
  require_healthy_network
  quiet docker compose kill validator-3 validator-4
  crashed=$SECONDS
  sleep "$settle"
  halted=$(height rpc)
  hold_while $((outage - (SECONDS - crashed))) "a block was produced without a quorum" halted_at "$halted"
  pass "two validators down: the chain stays at block $halted until the outage reaches ${outage}s"

  started=$SECONDS
  quiet docker compose "$@"
  # The round timeout doubles, so the wait grows with the outage. See docs/ARCHITECTURE.md.
  wait_until $((outage * 4 + 120)) "block production resumes" height_at_least rpc $((halted + 1))
  recovery=$((SECONDS - started))
  pass "$label: blocks resume ${recovery}s after the recovery command"
}

outage_and_recovery "starting only the two crashed validators" start validator-3 validator-4
outage_and_recovery "restarting all four validators" restart "${VALIDATORS[@]}"
require_healthy_network
