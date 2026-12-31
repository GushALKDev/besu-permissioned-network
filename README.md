# besu-permissioned-network

A permissioned Hyperledger Besu network (QBFT) in Docker, with an existing ERC-3643 security token
deployed on it and failure drills that check their own result.

**This is a proof of concept. It is not ready for production.** All nodes run on one machine, the keys
are plain files in Docker volumes, and one person operates every node. The known limits are listed in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#10-known-limits).

```mermaid
flowchart LR
  client["Client<br/>cast, forge"] -->|"JSON-RPC<br/>127.0.0.1:8545"| rpc

  subgraph net["Docker network 172.30.41.0/24"]
    rpc["rpc<br/>does not validate"]
    subgraph qbft["QBFT validators, quorum 3 of 4"]
      v1["validator-1"]
      v2["validator-2"]
      v3["validator-3"]
      v4["validator-4"]
      v1 --- v2 --- v3 --- v4 --- v1
      v1 --- v3
      v2 --- v4
    end
    rpc ---|"P2P"| qbft
    outsider["outsider<br/>not in the node allowlist"] -.-x|"refused"| qbft
  end
```

| Component | Version |
| --- | --- |
| Besu | 26.12.1, pinned by tag and digest in [compose.yaml](compose.yaml) |
| Token | [evm-rwa-security-token](https://github.com/GushALKDev/evm-rwa-security-token) at `ba84e3f`, a git submodule |
| Foundry | 1.7.1 |

## Requirements

Docker with Compose v2, Foundry (`forge` and `cast`), `jq`, `openssl` and bash. The network
uses port 8545 on 127.0.0.1 (set `RPC_PORT` to change it), the subnet 172.30.41.0/24 and about 2 GB of
memory. Tested on macOS with Docker 23.0.5 (arm64) and on Ubuntu 24.04 (x64) in GitHub Actions.

## Run it

```bash
git clone --recurse-submodules https://github.com/GushALKDev/besu-permissioned-network
cd besu-permissioned-network

scripts/up.sh                        # generate keys and genesis, start, wait for blocks

scripts/check-permissions.sh
scripts/deploy-token.sh
scripts/scenario.sh

scripts/drill-one-validator-down.sh
scripts/drill-quorum-loss.sh         # optional argument: outage in seconds, default 20
scripts/drill-restore.sh
scripts/drill-rpc-down.sh

scripts/down.sh                      # remove containers, volumes, keys and generated files
```

Every script exits with a non-zero status if a check fails. The drills restart nodes, so run them one
at a time. `down.sh` deletes the keys: the next `up.sh` creates a new network.

## What each check proves

| Script | What it proves |
| --- | --- |
| `check-permissions.sh` | The five nodes hold the same lists. An unlisted account is rejected by the RPC node and by a validator. An unlisted sixth node, at an unlisted address, gets no peers and no blocks. Each rejection has a control: the same request works once the account or node is listed. |
| `deploy-token.sh` | The unmodified deployment script of the token repository runs on this network, with separate issuer, agent and custodian accounts. |
| `scenario.sh` | Two investors are registered, tokens are minted and a valid transfer goes through. A transfer to an unverified recipient reverts. |
| `drill-one-validator-down.sh` | With 3 of 4 validators the network keeps producing blocks, more slowly, and still mines transactions. |
| `drill-quorum-loss.sh` | With 2 of 4 validators the network stops. It resumes when they return. The script times the recovery with and without restarting all the validators. |
| `drill-restore.sh` | A validator whose volume was destroyed is rebuilt from its key and allowlist, syncs from its peers, proposes blocks and has the same block hash as the others. |
| `drill-rpc-down.sh` | Without the RPC node the validators keep producing blocks, but clients have no access. |

## Two controls, not one

The network allowlist decides **who may send transactions**. The token decides **who may hold the
asset**. They are independent, and `scenario.sh` shows it with one account, the prospect:

| Account | Network allowlist | Token identity registry | Result |
| --- | --- | --- | --- |
| investor 1, investor 2 | listed | verified | may send transactions and hold tokens |
| prospect | listed | not verified | its transactions are mined, a transfer to it reverts with `RecipientNotVerified` |
| unlisted | not listed | not verified | its transactions are rejected before they reach a block |

The node allowlist has a limit worth knowing: Besu 26.12.1 matches the address, not the node key. See
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#4-permissioning).

## Measured results

One run from a clean clone on 2026-12-30: macOS, Docker 23.0.5 with 5 CPUs and 8 GB, one host, blocks
every 2 s, a chain of about 100 blocks. Times are in whole seconds and include the start of the Besu
process. They are not a benchmark.

| Measurement | Result | Script |
| --- | --- | --- |
| 8 blocks with four validators | 15 s | `drill-one-validator-down.sh` |
| 8 blocks with three validators | 24 s | `drill-one-validator-down.sh` |
| Restored validator syncs 72 blocks | 11 s after it starts | `drill-restore.sh` |
| Restored validator proposes a block | 14 s after it starts | `drill-restore.sh` |
| Restarted RPC node answers and has caught up | 8 s after it starts | `drill-rpc-down.sh` |

Recovery from a quorum loss varies more, so this table has every run made that day. The last value of
each row is from the run above.

| Outage | Start only the two crashed validators | Restart all four | Script |
| --- | --- | --- | --- |
| 20 s | 36, 35, 35, 69 s | 17, 13, 21, 10 s | `drill-quorum-loss.sh` |
| 45 s | 69, 69, 74 s | 11, 16, 15 s | `drill-quorum-loss.sh 45` |

The first column moves in steps, because the round timeout doubles. The reason is in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#3-consensus-and-fault-tolerance).

## Documents

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): decisions, limits and next steps.
- [docs/RUNBOOK.md](docs/RUNBOOK.md): how to operate the network.

## License

MIT. See [LICENSE](LICENSE).
