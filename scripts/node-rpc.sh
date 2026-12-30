#!/usr/bin/env bash
# Calls JSON-RPC on one node, through the loopback of its container. Used by docs/RUNBOOK.md.
# Usage: node-rpc.sh <service> <method> [params as JSON]
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
[[ $# -ge 2 ]] || fail "usage: node-rpc.sh <service> <method> [params as JSON]"
node_rpc "$@"
