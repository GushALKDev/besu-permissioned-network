#!/usr/bin/env bash
# Shared helpers. Sourced by the other scripts. Works with bash 3.2 (macOS) and later.
# shellcheck disable=SC2034 # the variables are used by the scripts that source this file

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
NETWORK_DIR=$ROOT/.network
ACCOUNTS_DIR=$NETWORK_DIR/accounts
TOKEN_REPO=$ROOT/lib/evm-rwa-security-token
ALLOWLIST=$NETWORK_DIR/permissions_config.toml
export RPC_PORT=${RPC_PORT:-8545}
RPC_URL=http://127.0.0.1:$RPC_PORT
VALIDATORS=(validator-1 validator-2 validator-3 validator-4)
cd "$ROOT" || exit 1

log() { printf '%s\n' "$*"; }
pass() { printf 'PASS  %s\n' "$*"; }
fail() {
  printf 'FAIL  %s\n' "$*" >&2
  exit 1
}

# quiet <command...>: hides the output unless the command fails.
quiet() {
  local output
  output=$("$@" 2>&1) || {
    printf '%s\n' "$output" >&2
    return 1
  }
}

require_tools() {
  local tool
  for tool in docker jq cast openssl; do
    command -v "$tool" >/dev/null || fail "$tool is required"
  done
}

# wait_until <timeout seconds> <description> <command...>: polls until the command succeeds.
wait_until() {
  local timeout=$1 description=$2 start=$SECONDS
  shift 2
  until "$@" >/dev/null 2>&1; do
    ((SECONDS - start < timeout)) || fail "timeout after ${timeout}s: $description"
    sleep 0.5
  done
}

# hold_while <seconds> <description> <command...>: the command must succeed during the whole window.
hold_while() {
  local window=$1 description=$2 start=$SECONDS
  shift 2
  while ((SECONDS - start < window)); do
    "$@" || fail "$description"
    sleep 0.5
  done
}

# node_rpc <service> <method> [params JSON]: JSON-RPC on the loopback of the node's container. The
# image has no HTTP client, so bash speaks HTTP/1.0 itself. Prints .result, fails on an RPC error.
node_rpc() {
  local node=$1 body
  body=$(printf '{"jsonrpc":"2.0","id":1,"method":"%s","params":%s}' "$2" "${3:-[]}")
  # shellcheck disable=SC2016 # expanded by the bash inside the container
  docker compose exec -T "$node" bash -c '
    exec 3<>/dev/tcp/127.0.0.1/8545
    printf "POST / HTTP/1.0\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s" "${#1}" "$1" >&3
    cat <&3' _ "$body" </dev/null | sed '1,/^\r*$/d' | jq -er 'if .error then error(.error.message) else .result end'
}

# A failed call must not read as zero, so the RPC status is checked before the conversion.
node_number() {
  local hex
  hex=$(node_rpc "$1" "$2") || return 1
  printf '%d\n' "$hex"
}
height() { node_number "$1" eth_blockNumber; }
peer_count() { node_number "$1" net_peerCount; }
block_hash() { node_rpc "$1" eth_getBlockByNumber "[\"$(printf '0x%x' "$2")\",false]" | jq -er .hash; }

height_at_least() {
  local current
  current=$(height "$1") && ((current >= $2))
}
peers_at_least() {
  local current
  current=$(peer_count "$1") && ((current >= $2))
}
peers_are() {
  local current
  current=$(peer_count "$1") && ((current == $2))
}

node_field() { awk -v node="$1" -v field="$2" '$1 == node { print $field }' "$NETWORK_DIR/nodes.txt"; }
node_address() { node_field "$1" 2; }
node_enode() { printf 'enode://%s@%s:30303\n' "$(node_field "$1" 3)" "$(node_field "$1" 4)"; }

account_address() { cat "$ACCOUNTS_DIR/$1.address"; }

# seconds_for_blocks <service> <count>: how long the node takes to import that many more blocks.
seconds_for_blocks() {
  local start=$SECONDS target
  target=$(($(height "$1") + $2)) || return 1
  wait_until 180 "$1 reaches block $target" height_at_least "$1" "$target"
  echo $((SECONDS - start))
}

# send_tx <account> <cast send arguments...>: signs with the account's keystore, at gas price zero.
send_tx() {
  local account=$1
  shift
  cast send --rpc-url "$RPC_URL" --keystore "$ACCOUNTS_DIR/$account" --password-file "$ACCOUNTS_DIR/password" \
    --legacy --gas-price 0 --json "$@"
}

# The precondition of every check and drill: five nodes, fully meshed, producing blocks.
require_healthy_network() {
  local node start
  for node in "${VALIDATORS[@]}" rpc; do
    wait_until 90 "$node has 4 peers" peers_at_least "$node" 4
  done
  start=$(height rpc)
  for node in "${VALIDATORS[@]}" rpc; do
    wait_until 90 "$node imports new blocks" height_at_least "$node" $((start + 2))
  done
}
