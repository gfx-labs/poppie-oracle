# Arbitrum v2: emergency key rotation runbook (POP-110)

Use this runbook when a key is suspected compromised, or to move an authority to a new key or contract. It covers the Arbitrum v2 roles in `docs/zeroContracts/Design.md` (D12, D13, D14). BSC has its own runbook (`liteUi/emergency-runbook.md`).

> [!WARNING]
> Every step below is an on-chain write and is **human-only**. Simulate each batch on a fork (or a Tenderly VNet) before signing. Do not paste private keys into a shell: sign with the Safe or with GCP KMS (`--gcp`, see `script/arbitrum/signer.sh`).

## Conventions

```sh
export R=$ARB_RPC                       # Arbitrum One RPC
export ORACLE=0x...  ADAPTER=0x...  ROUTER=0x...  HUB=0x...   # oracle.address, oracle.adapter, router, hubs[0].address in deployments/arbitrum-prod.json
export ORACLE_SAFE=0x...  MS_OPS=0x...
```

- **Safe calls:** build calldata with `cast calldata`, then propose it from the owning Safe (Safe{Wallet} or the transaction service). Signers check the decoded call and the simulation before signing.
- **Check:** every step ends with a read that must show the new value. Do not move to the next step until it does.

## Order of operations

Rotate from the top of the trust chain down. A new keeper is pointless while an attacker still holds the admin that can replace it.

1. Safe owners (if a Safe signer is compromised)
2. Oracle and adapter admin
3. Router governance and vault governor
4. Keeper (EOA or keeper account)
5. Re-seed prices if the keeper paused anything

## 1. Replace a Safe owner

Run on the affected Safe (Oracle Safe or `MS_OPS`), signed by the remaining honest owners.

```sh
cast call $SAFE "getOwners()(address[])" --rpc-url $R
cast call $SAFE "getThreshold()(uint256)" --rpc-url $R
# prevOwner = the owner listed just before oldOwner in getOwners(), or 0x...01 (SENTINEL) if oldOwner is first
cast calldata "swapOwner(address,address,address)" $PREV_OWNER $OLD_OWNER $NEW_OWNER
# or, to grow first and remove later:
cast calldata "addOwnerWithThreshold(address,uint256)" $NEW_OWNER $THRESHOLD
cast calldata "removeOwner(address,address,uint256)" $PREV_OWNER $OLD_OWNER $THRESHOLD
```

**Check:** `getOwners()` no longer lists the old owner; `getThreshold()` is unchanged (the Safe's recommended threshold: `docs/production/Operations.md`, section 2).

If the threshold of honest owners can no longer be met, the Safe is lost: go straight to step 2 from the other Safe only if it holds the role; otherwise the role cannot be recovered on-chain.

## 2. Move the oracle and adapter admin

Two-step. Step one is signed by the current admin; step two by the new admin. The oracle's admin is the Oracle Safe; the adapter's is `MS_OPS` (`zeroContracts/Design.md`, "Poppie contracts: three address slots").

```sh
cast calldata "transferAdmin(address)" $NEW_ADMIN      # to $ORACLE from the Oracle Safe; to $ADAPTER from MS_OPS
cast calldata "acceptAdmin()"                          # to $ORACLE, then to $ADAPTER, from $NEW_ADMIN
```

**Check:**
```sh
cast call $ORACLE  "admin()(address)" --rpc-url $R      # == $NEW_ADMIN
cast call $ORACLE  "pendingAdmin()(address)" --rpc-url $R  # == 0x0
cast call $ADAPTER "admin()(address)" --rpc-url $R      # == $NEW_ADMIN
```

A pending transfer to a wrong address is cancelled by calling `transferAdmin` again with the right one before it is accepted.

## 3. Router governance and vault governor (`MS_OPS`)

```sh
cast calldata "transferGovernance(address)" $NEW_GOV          # to $ROUTER, from MS_OPS (one step)
cast calldata "setGovernorAdmin(address)" $NEW_GOV            # to each hub and escrow vault, from the current governorAdmin
# if vaults sit behind GovernorAccessControlEmergency, re-grant its roles instead:
cast calldata "grantRole(bytes32,address)" $ROLE $NEW_HOLDER  # then revokeRole(bytes32,address) for the old holder
```

**Check:** `cast call $ROUTER "governor()(address)"`, and `cast call $VAULT "governorAdmin()(address)"` for the hub and every escrow in `deployments/arbitrum-prod.json`. For the emergency governor, `hasRole(bytes32,address)` for every role and holder.

## 4. Replace the keeper

### 4a. Keeper is a plain KMS EOA (launch configuration, D14)

1. Use the **standby keeper key created at setup** (`docs/production/Operations.md`, section 2). Creating a new key version during an incident is blocked by the production deny policy on `cryptoKeyVersions.create` (oracleSystem `infra/README.md`) unless an org admin lifts it first. The old version is never destroyed: key-version destroy is denied by policy.
2. Get its address: `POPPIE_KMS_KEY_NAME=<version> go run ./cmd/keeper-address` (oracleSystem). Fund it with ETH for gas.
3. Stop the keeper service (pause the Cloud Scheduler job) so the old and new key do not race nonces.
4. From the Oracle Safe:
   ```sh
   cast calldata "setKeeper(address)" $NEW_KEEPER     # to $ORACLE
   ```
5. Point the service at the new key (`POPPIE_KMS_KEY_NAME`) and resume the scheduler.

**Check:** `cast call $ORACLE "keeper()(address)"` equals `$NEW_KEEPER`, a `KeeperUpdated` event was emitted, and the next run's `PricesRefreshed` transaction is sent from it.

### 4b. Move the keeper slot from the EOA to the keeper account (planned, POP-110)

Prerequisites: `KeeperAccount` and its verifier are audited and deployed, with `admin` = Oracle Safe. The keeper service signs authorisations with `signer.AuthoritySigner` and submits `execute` from its gas key.

```sh
cast call $ACCOUNT "oracle()(address)" --rpc-url $R      # == $ORACLE
cast call $ACCOUNT "admin()(address)" --rpc-url $R       # == $ORACLE_SAFE
cast call $ACCOUNT "verifier()(address)" --rpc-url $R    # the reviewed verifier
cast calldata "setKeeper(address)" $ACCOUNT              # to $ORACLE, from the Oracle Safe
```

**Check:** `keeper()` equals `$ACCOUNT`; a push signed by the authority key and submitted by any address lands, and the account's `nonce()` increments.

### 4c. Rotate the authority key or scheme on the keeper account

The keeper address does not change.

1. Deploy the new verifier (`ECDSAVerifier(newSigner)` or `HybridVerifier(ecdsaSigner, pqVerifier, pqPublicKey)`). Check its constructor arguments against `cmd/authority-smoke` output for the KMS keys.
2. From the Oracle Safe: `cast calldata "setVerifier(address)" $NEW_VERIFIER` to `$ACCOUNT`.
3. Switch the keeper service to the new authority key (`POPPIE_AUTHORITY_KMS_KEY_NAME`, `POPPIE_AUTHORITY_ALG`).

**Check:** `verifier()` equals `$NEW_VERIFIER`; a push signed with the old key reverts with `BadSignature()`; one signed with the new key lands.

**Emergency stop:** if the authority key is compromised and a new verifier is not ready, the Oracle Safe calls `setKeeper` to a fresh KMS EOA (4a). That revokes the account at once.

## 5. Re-seed prices after a keeper pause

A pause wipes each asset's price. For every paused asset, from the Oracle Safe:

```sh
cast calldata "adminSetPrice(address,uint128)" $ASSET $PRICE_1E18
```

Then let the keeper push. About 12M gas covers every listed name (Design.md). Check `getAssetConfig(asset)` shows the new `lastPrice` and that the keeper's next push lands without tripping the breaker.

## After any rotation

- Update `roles` in `deployments/arbitrum-prod.json` and the monitor's expected addresses.
- Confirm alerts fired for each admin call (POP-78), and record the incident.
- If keys were held anywhere outside KMS or a Safe, rotate them too.
