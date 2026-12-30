#!/usr/bin/env bash
# Drill: validator-1 loses its volume and is rebuilt from a backup of its key and allowlist. The chain
# data is not in the backup: it comes back from the other nodes.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools
require_healthy_network

node=validator-1
volume=$(docker compose config --format json | jq -er ".volumes[\"$node\"].name")
backup=$NETWORK_DIR/backups/$node.tar
umask 077
mkdir -p "$NETWORK_DIR/backups"

# in_volumes <command...>: runs in a one-shot container that mounts every node volume.
in_volumes() { docker compose run --rm -T --entrypoint "$1" setup "${@:2}" 2>>"$NETWORK_DIR/setup.log"; }

# The validator stays stopped until the restore ends, so its key never signs from two places.
quiet docker compose stop "$node"
in_volumes tar -C "/volumes/$node" -cf - key permissions_config.toml </dev/null >"$backup"
[[ $(tar -tf "$backup" | sort | xargs) == "key permissions_config.toml" ]] || fail "incomplete backup"
pass "backup of the key and the allowlist: $(wc -c <"$backup" | xargs) bytes"

quiet docker compose rm --force "$node"
quiet docker volume rm "$volume"
[[ -z $(in_volumes ls -A "/volumes/$node" </dev/null) ]] || fail "the volume was not destroyed"
pass "the volume of $node is destroyed"

in_volumes tar -C "/volumes/$node" -xpf - <"$backup"
in_volumes chown -R besu:besu "/volumes/$node" </dev/null
started=$SECONDS
target=$(height rpc)
quiet docker compose up -d "$node"
wait_until 180 "$node syncs to block $target" height_at_least "$node" "$target"
pass "$node syncs $target blocks from its peers, $((SECONDS - started))s after it starts"

# In QBFT the miner field is the validator that proposed and signed the block.
address=$(node_address "$node")
proposed=$((target + 1))
proposed_by_node() {
  local miner
  miner=$(node_rpc validator-2 eth_getBlockByNumber "[\"$(printf '0x%x' "$proposed")\",false]" | jq -er .miner) || return 1
  [[ $miner == "$address" ]] || { proposed=$((proposed + 1)) && return 1; }
}
wait_until 120 "$node proposes a block" proposed_by_node
pass "$node signs again: it proposed block $proposed, $((SECONDS - started))s after it starts"

expected=$(block_hash validator-2 "$proposed")
for other in "${VALIDATORS[@]}" rpc; do
  wait_until 30 "$other has block $proposed" height_at_least "$other" "$proposed"
  [[ $(block_hash "$other" "$proposed") == "$expected" ]] || fail "$other has another hash at block $proposed"
done
pass "the five nodes have the same hash at block $proposed: $expected"
require_healthy_network
