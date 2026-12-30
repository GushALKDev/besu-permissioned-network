# Runbook

Run every command from the root of the repository. `scripts/node-rpc.sh <node> <method> [params]` calls
a node through the loopback of its own container. Validators have the ETH, NET, QBFT and PERM APIs
there. The RPC node has only ETH and NET.

## Start and stop

```bash
scripts/up.sh             # start, and generate keys on the first run
docker compose stop       # stop and keep keys and chain data; start again with scripts/up.sh
scripts/down.sh           # delete everything, including the keys
```

Health check: the height grows and each node has 4 peers.

```bash
scripts/node-rpc.sh validator-1 eth_blockNumber
scripts/node-rpc.sh validator-1 net_peerCount
```

## Add or remove an account

1. Edit `accounts-allowlist` in `.network/permissions_config.toml`.
2. Run `scripts/apply-allowlist.sh`. It copies the file to the five nodes, reloads the validators and
   restarts the RPC node, so clients lose access for a few seconds.

Change every node. A list that differs on one node gives results that depend on which node receives or
proposes the transaction.

## Add or remove a node

Setup creates an identity for a sixth node, `outsider`. The example uses it.

1. Get its public key from `.network/nodes.txt`. The enode is `enode://<public key>@<ip>:30303`.
2. Add the enode to `nodes-allowlist` in `.network/permissions_config.toml` and run
   `scripts/apply-allowlist.sh`.
3. Start it: `docker compose up -d outsider`. It dials the nodes in `static-nodes.json`.
4. To make the other nodes dial it too, add the enode to `.network/config/static-nodes.json`. They read
   that file when they start.

Besu 26.12.1 checks only the IP and port of an entry, so do not leave the address of a removed or stopped
node in the list if somebody else could use it.

To remove it, stop the node, take the enode out of both files and run `scripts/apply-allowlist.sh`. A
connected node is disconnected when the validators reload the list. If it is a validator, vote it out
first.

## Add or remove a validator

The node must already be connected and in sync. More than half of the current validators must vote:
3 of 4. Use `true` to add and `false` to remove.

```bash
ADDRESS=$(awk '$1 == "outsider" { print $2 }' .network/nodes.txt)
for n in 1 2 3; do
  scripts/node-rpc.sh validator-$n qbft_proposeValidatorVote "[\"$ADDRESS\", true]"
done
scripts/node-rpc.sh validator-1 qbft_getValidatorsByBlockNumber '["latest"]'   # repeat until it changes
for n in 1 2 3; do
  scripts/node-rpc.sh validator-$n qbft_discardValidatorVote "[\"$ADDRESS\"]"
done
```

Each validator publishes its vote in a block it proposes, so the change takes a few blocks. Discard the
votes afterwards, or they are sent again later. Check the quorum before you change the set: 5 validators
need 4 online and still tolerate only 1 failure.

## One validator is down

The network continues, but it has no margin left: one more failure stops it. Read the logs with
`docker compose logs --tail 100 validator-4` and start it with `docker compose up -d validator-4`. If its
data is lost, restore it from backup.

## The quorum is lost

Symptom: the height does not change, and the logs of the remaining validators show `Moved to round N`.

1. Bring back enough validators to have 3 of 4.
2. If the outage was longer than a few seconds, restart all of them together:
   `docker compose restart validator-1 validator-2 validator-3 validator-4`. This resets the round
   timeout, which doubles after every failed round.
3. Check that the height grows.

No confirmed block is lost. Transactions that were only in the memory of a restarted node are, so
clients must check for the receipt and send again. If the validators cannot come back, voting is not
possible. Besu can replace the set with a `transitions` entry in the genesis of every node. That
procedure is documented by Besu and was not tested here.

## Back up and restore a validator

`scripts/drill-restore.sh` runs this procedure. Back up **the node key**, the allowlist file and the
genesis. The key is the only item that cannot be recreated. The chain data is optional: it comes back
from the other nodes, and a copy only shortens the sync. The backup contains a private key, so encrypt
it and restrict access. The drill does not encrypt it.

```bash
# Back up
docker compose stop validator-1
docker compose run --rm -T --entrypoint tar setup -C /volumes/validator-1 -cf - \
  key permissions_config.toml > validator-1.tar

# Restore into an empty volume
docker compose run --rm -T --entrypoint tar setup -C /volumes/validator-1 -xpf - < validator-1.tar
docker compose run --rm -T --entrypoint chown setup -R besu:besu /volumes/validator-1
docker compose up -d validator-1
```

**Never run two nodes with the same validator key.** Both would sign for the same validator, and they
can sign different messages for the same height and round. The others see a validator that contradicts
itself, which is a Byzantine fault. It uses up the one fault that four validators tolerate, and with a
second faulty validator two different blocks could be accepted at one height. Before a restore, make
sure the old node is stopped and cannot start again. For the same reason, do not keep an active standby
with a copy of the key.
