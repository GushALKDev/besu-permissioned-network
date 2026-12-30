# Architecture

This document explains the decisions behind the network, what they give and what they do not. Every
measured number comes from the run described in the [README](../README.md#measured-results).

## 1. Topology

Four QBFT validators and one RPC node that does not validate, on a Docker network with fixed addresses.

- **Validators and RPC are separate roles.** Client traffic cannot slow down or crash a validator
  directly, and a validator exposes no service except P2P.
- **Only the RPC node publishes a port**, on 127.0.0.1. It has the ETH and NET namespaces only.
- **Validators answer RPC on the loopback of their own container.** An operator reaches it with
  `docker compose exec`. It has two administrative namespaces: `PERM` reloads the allowlists, and `QBFT`
  reads the validator set and votes on it. `ADMIN` is not enabled anywhere.
- **Static nodes, no discovery.** The members are known, so there is nothing to discover. Each node dials
  a fixed list and the UDP discovery port is not used.

## 2. Genesis

| Value | Setting | Why |
| --- | --- | --- |
| `chainId` | 20261230 | Not used by a public chain in the chainid.network list on 2026-12-30. It is part of every signature, so a transaction cannot be replayed on another chain. |
| Forks | Berlin, London, Shanghai and Cancun from block 0 | Foundry 1.7.1 compiles the token for Cancun. The compiled code uses `PUSH0`, from Shanghai, and no Cancun opcode. The chain still matches the compiler target, so a later build does not fail. |
| `blockperiodseconds` | 2 | Quick feedback for clients. It also makes empty blocks, which use some disk. |
| `requesttimeoutseconds` | 4 | Twice the block period, the starting point that the Besu docs give for tuning. |
| `epochlength` | 30000 | Besu default. Pending validator votes are cleared at this interval. |
| `gasLimit` | 30,000,000 | Enough for the token deployment. It bounds the work in one block, which matters more when gas is free. |
| `zeroBaseFee`, `baseFeePerGas` | true, 0 | Free gas. Every node also sets `--min-gas-price=0`. |
| `mixHash`, `difficulty` | fixed | Values that Besu requires for QBFT. |
| `extraData` | generated | RLP list of the four initial validators. |
| `alloc` | empty | No account has a balance, because no account needs one. |

Free gas removes the cost of spam. What remains is the account allowlist and the block gas limit.

## 3. Consensus and fault tolerance

QBFT was chosen because it has immediate finality: a block with a quorum of signatures is not
reorganised. An application can act on the first receipt. The price is availability: without a quorum
the network stops instead of forking. For a register of securities, stopping is the better failure.

With N validators, the quorum is `ceil(2N / 3)`. The network tolerates `f = floor((N - 1) / 3)`
validators that lie, and keeps producing blocks while at most `N - quorum` are offline.

| N | Quorum | May be offline | May be malicious |
| --- | --- | --- | --- |
| 4 | 3 | 1 | 1 |
| 5 | 4 | 1 | 1 |
| 6 | 4 | 2 | 1 |
| 7 | 5 | 2 | 2 |

Four is the minimum that tolerates one malicious validator. These are the same faults, not separate
budgets: with one of four offline, there is no margin for a second problem.

**One validator down.** Blocks continue but slow down. When it is the turn of the missing validator, the
others wait for the 4 s round timeout before the next one proposes. Measured: 8 blocks in 23 s, not 15 s.

**Quorum lost.** Each failed round doubles the timeout: 4, 8, 16, 32 s. Restarted validators begin again
at round 0, while the survivors are already in a later round. Three validators must meet in the same
round. After a 20 s outage that is round 3, which a restarted validator reaches after 4 + 8 + 16 = 28 s,
plus its start time. After 45 s it is round 4, reached after 60 s. So the recovery time grows with the
outage: 35 s and 69 s measured. Restarting all the validators puts them at round 0 together and removes
that wait: 21 s and 16 s measured.

## 4. Permissioning

| Option | State |
| --- | --- |
| Allowlist file on each node (local permissioning) | Supported. Used here. |
| Permissioning plugin | Supported. You write it against the Besu plugin API. It suits rules that come from a central or on-chain source. |
| Smart contract permissioning | Removed in Besu 25.6.0. Many tutorials still use it. |

The five nodes hold the same file, with five nodes and six accounts. The limits matter more than the
feature:

- **Each node enforces the list on itself. It is not a consensus rule.** A node checks an account when a
  transaction arrives by RPC or P2P and when it builds a block. It does not check blocks built by others.
  One validator with a different list can include a transaction from an unlisted account, and the rest
  accept that block.
- **It controls access to nodes you run.** A member can still give the data to somebody outside.
- **Nothing keeps the lists equal.** `scripts/apply-allowlist.sh` does it here. Between organisations it
  needs an agreed process and a check for differences.
- **The node list matches the public key, IP and port.** A member that changes address must be listed again.
- **It is coarse.** It says who may send, not which contract or function they may call.

## 5. Network permissions and token compliance

| | Network allowlist | Token (ERC-3643) |
| --- | --- | --- |
| Question | Who may send transactions? | Who may hold the asset? |
| Enforced by | Each node, on itself | The contract, on every node that executes the block |
| Is it consensus? | No | Yes |
| Managed by | Node operators | Issuer and agent, by transaction |
| Leaves a record on chain | No | Yes |

Neither replaces the other. In the scenario, the prospect is in the network allowlist and its transaction
is mined. A transfer to that same account reverts, because the identity registry does not know it. The
opposite also exists: a verified investor can hold tokens without being in the network allowlist, for
example if a custodian operates for them. The asset rules live in the token because they must hold even
if one operator has a wrong list.

## 6. Key management

| Key | Here | In production |
| --- | --- | --- |
| Validator node key: signs blocks and P2P sessions | Generated in a container, stored as a plain file in the node's volume | In an HSM through a Besu security module plugin, so it cannot be copied |
| Issuer, agent, custodian, investors | Encrypted keystores in `.network/`, with the password in a file next to them | In an external signer or custody system, one per role, with approval rules |

The keystore password only avoids keys on a command line. It does not protect them from someone who can
read the directory. Besu holds no account keys, so every transaction arrives signed. Issuer, agent and
custodian are separate accounts because the token gives them different powers: mint, manage identities
and rules, recover a balance.

## 7. Integration with external systems

External systems use JSON-RPC and nothing else. The usual pattern is a small service between the business
system and the RPC node. It asks the signer for a signature, sends the raw transaction, waits for the
receipt and reads events.

- **Finality.** One block is enough. There is no need to wait for confirmations.
- **Retries.** Sending the same signed transaction twice is safe, because the nonce makes it unique.
  Signing a new one on each retry is not. The service must keep the hash and the nonce.
- **Silent drops.** A validator with a gas price floor above zero never mines a free transaction, and the
  sender gets no error. Clients need a timeout on the receipt.
- **Access.** This RPC port has no TLS and no authentication, which is acceptable only on loopback. Besu
  supports TLS and JWT, or a proxy can provide them.

## 8. High availability and disaster recovery

**RPC.** The single RPC node is a single point of failure for clients, not for consensus. When it stops,
the chain continues and nobody can use it. A real deployment needs at least two RPC nodes behind a load
balancer with a health check on block height.

**Sites.** The network survives the loss of a site only if that site holds at most `N - quorum`
validators.

| Validators | Quorum | Max per site | Layout that survives | Layout that does not |
| --- | --- | --- | --- | --- |
| 4 | 3 | 1 | 4 sites: 1+1+1+1 | 3 sites: 2+1+1, losing the 2 leaves 2 |
| 7 | 5 | 2 | 4 sites: 2+2+2+1 | 3 sites: 3+2+2, losing the 3 leaves 4 |

- **Two sites are never enough.** One of them holds at least half of the validators, and the other half
  is not a quorum. This differs from an active and passive database pair.
- **With only three sites**, six validators as 2+2+2 survive: losing 2 leaves 4, which is the quorum. They
  still tolerate only one malicious validator, and no other failure during the site loss.
- Sites add latency to each round, so `requesttimeoutseconds` has to be tuned again.
- The same arithmetic applies to organisations. If one of them runs more than `N - quorum` validators, it
  can stop the network alone.

**RPO** (data that may be lost) is zero for final blocks while one healthy node survives, because every
node has the full chain. It is not zero for transactions that were accepted but not mined: they are in
memory only. If all sites are lost, RPO is the age of the last chain backup.

**RTO** (time until service returns) depends on what failed. The measured times are for this small chain
on one machine:

| Failure | Service lost | Time to recover |
| --- | --- | --- |
| One validator | None. 8 blocks took 23 s instead of 15 s | Not needed for service |
| Validator data lost, key in the backup | None | 13 s to sync, 18 s to propose a block |
| Quorum lost for 45 s | All writes. Reads still work | 69 s, or 16 s restarting all four |
| RPC node | All client access | 9 s |

Two warnings. These times start when the operator acts, so detection and decision come on top. A rebuilt
validator replays the whole chain, so its time grows with the chain. A copy of the data or snap sync
shortens it.

## 9. Privacy

Every node stores every transaction, so each member sees all balances and transfers. Tessera, the old
private transaction manager, was removed in Besu 25.6.0. The options now are:

- **Keep private data off chain** and store only hashes or references. This is the simplest. Amounts and
  addresses of on-chain transfers remain visible.
- **A separate network** for each group that must not share data. It costs one set of validators each.
- **Paladin**, a separate open source project that the Besu docs describe. It runs next to each node and
  offers notarised tokens, zero-knowledge tokens and private contracts. It adds components to operate, and
  its tokens are not this ERC-3643 contract.

## 10. Known limits

- All the nodes run on one host with one operator. The drills stop processes. They do not test network
  partitions, slow links, full disks or malicious validators.
- The drills use a short chain, so the restore time says little about a large one.
- Keys are plain files and the backup in the restore drill is not encrypted.
- The RPC endpoint has no TLS, authentication or rate limit. There is one RPC node.
- There is no monitoring. Someone has to notice that a validator is down.
- With static nodes, a lost link is redialled about once a minute. Two nodes that dial each other at the
  same time can drop both connections and wait for the next attempt.

## 11. Next steps

- Two or more RPC nodes with a load balancer, TLS and authentication.
- Validator keys in an HSM and an external signer for the accounts.
- Metrics and alerts: block height, peers, round changes, differences between allowlists.
- Validators on separate sites, first with network partition tests.
- Kubernetes and Terraform for deployment, a block explorer, performance tests.
- A payment token and delivery versus payment.
- A permissioning plugin, if the allowlists need one shared source.
