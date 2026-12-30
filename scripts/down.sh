#!/usr/bin/env bash
# Removes the containers, the volumes with the node keys and chain data, and .network/.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

quiet docker compose --profile outsider --profile setup down --volumes --remove-orphans
rm -rf "$NETWORK_DIR"
