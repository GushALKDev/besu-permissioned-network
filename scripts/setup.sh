#!/usr/bin/env bash
# Generates everything the network needs under .network/ and in the node volumes. Called by up.sh.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools

[[ ! -e $NETWORK_DIR ]] || fail ".network already exists. Run scripts/down.sh first."
umask 077
mkdir -p "$NETWORK_DIR/config" "$ACCOUNTS_DIR"
# Read by the container user, which is not the host user.
chmod 755 "$NETWORK_DIR" "$NETWORK_DIR/config"

log "Generating accounts"
# The unlisted account is generated too, but it is left out of the allowlist below.
listed=(issuer agent custodian investor-1 investor-2 prospect)
openssl rand -hex 32 >"$ACCOUNTS_DIR/password"
for account in "${listed[@]}" unlisted; do
  CAST_PASSWORD=$(cat "$ACCOUNTS_DIR/password") cast wallet new "$ACCOUNTS_DIR" "$account" >/dev/null
  cast wallet address --keystore "$ACCOUNTS_DIR/$account" --password-file "$ACCOUNTS_DIR/password" \
    >"$ACCOUNTS_DIR/$account.address"
done

log "Generating node keys"
docker compose run --rm -T setup >"$NETWORK_DIR/setup.out" 2>"$NETWORK_DIR/setup.log" ||
  fail "key generation failed, see .network/setup.log. Run scripts/down.sh before trying again."

# nodes.txt: "<node> <address> <public key> <ip>". The addresses come from compose.yaml.
docker compose --profile outsider config --format json >"$NETWORK_DIR/compose.json"
grep -v '^extraData ' "$NETWORK_DIR/setup.out" | while read -r node address public_key; do
  ip=$(jq -er --arg node "$node" '.services[$node].networks.chain.ipv4_address' "$NETWORK_DIR/compose.json")
  echo "$node $address $public_key $ip"
done >"$NETWORK_DIR/nodes.txt"

log "Writing genesis, static nodes and allowlists"
extra_data=$(awk '$1 == "extraData" { print $2 }' "$NETWORK_DIR/setup.out")
jq --arg extra "$extra_data" '. + {extraData: $extra}' config/genesis.template.json \
  >"$NETWORK_DIR/config/genesis.json"

enodes=()
for node in "${VALIDATORS[@]}" rpc; do
  enodes+=("$(node_enode "$node")")
done
jq -n '$ARGS.positional' --args "${enodes[@]}" >"$NETWORK_DIR/config/static-nodes.json"
chmod 644 "$NETWORK_DIR"/config/*.json

addresses=()
for account in "${listed[@]}"; do
  addresses+=("$(account_address "$account")")
done
{
  printf 'accounts-allowlist=%s\n' "$(jq -nc '$ARGS.positional' --args "${addresses[@]}")"
  printf 'nodes-allowlist=%s\n' "$(jq -c . "$NETWORK_DIR/config/static-nodes.json")"
} >"$ALLOWLIST"

# One identical copy per node volume. Besu rewrites this file when the PERM API is used, so it cannot
# be a shared read-only mount.
# shellcheck disable=SC2016 # expanded inside the container
docker compose run --rm -T --entrypoint bash setup -c '
  cat >/tmp/list
  for volume in /volumes/*; do
    install -o besu -g besu -m 600 /tmp/list "$volume/permissions_config.toml"
  done' <"$ALLOWLIST" 2>>"$NETWORK_DIR/setup.log"
