#!/usr/bin/env bash
# Runs inside the setup container. Writes one new key into each node volume and prints only public
# data: "<node> <address> <public key>" per node, then "extraData <hex>".
# Setup never writes a private node key to the host. A backup does: see scripts/drill-restore.sh.
set -euo pipefail

nodes=(validator-1 validator-2 validator-3 validator-4 rpc outsider)
besu=/opt/besu/bin/besu

for node in "${nodes[@]}"; do
  if [[ -e "/volumes/$node/key" ]]; then
    echo "$node already has a key, refusing to replace it" >&2
    exit 1
  fi
done

sed "1s/.*/{ \"blockchain\": { \"nodes\": { \"generate\": true, \"count\": ${#nodes[@]} } }, \"genesis\": {/; \$s/.*/} }/" \
  /setup/genesis.template.json >/tmp/generate.json
"$besu" operator generate-blockchain-config \
  --config-file=/tmp/generate.json --to=/tmp/generated --private-key-file-name=key >&2

# The directories are named by address, so the glob gives the validators in ascending order.
addresses=()
for dir in /tmp/generated/keys/0x*; do
  addresses+=("$(basename "$dir")")
done

for i in "${!nodes[@]}"; do
  node=${nodes[$i]}
  source=/tmp/generated/keys/${addresses[$i]}
  install -m 600 "$source/key" "/volumes/$node/key"
  chown -R besu:besu "/volumes/$node"
  echo "$node ${addresses[$i]} $(sed 's/^0x//' "$source/key.pub")"
done

# Besu's own genesis lists all six keys as validators. Only the first four are.
printf '["%s","%s","%s","%s"]' "${addresses[@]:0:4}" >/tmp/validators.json
"$besu" rlp encode --type=QBFT_EXTRA_DATA --from=/tmp/validators.json --to=/tmp/extra-data >&2
echo "extraData $(tr -d '\n' </tmp/extra-data)"
