# KeeperAccount: post-quantum keeper slot (implemented, not deployed)

Launch uses a plain KMS keeper key (D14). `KeeperAccount` is a small smart account that can take the oracle's `keeper` slot later, so the keeper's signing scheme can move from ECDSA to a post-quantum or hybrid scheme without changing the keeper address. It is built and tested, not audited and not deployed. Adoption is tracked in POP-110.

## How it works

- `src/peripheral/pq/KeeperAccount.sol` holds the `keeper` slot. Authority comes from a signature checked by a swappable verifier (`IKeeperVerifier`), not from `msg.sender`. Any address may submit a signed call and pay its gas; the submitter has no authority.
- `execute(data, nonce, deadline, signature)` runs `keeperPushPrices` or `pauseAssets` against the oracle and nothing else. The digest is EIP-712 (`PoppieKeeperAccount`, version 1) over the call hash, a sequential nonce and a deadline.
- Verifiers: `ECDSAVerifier` (one secp256k1 signer), `HybridVerifier` (ECDSA plus an ML-DSA-44 key checked by an `IPQVerifier`, both required) and `PrecompilePQVerifier` (calls an ML-DSA verifier precompile).
- The admin (the Oracle Safe) swaps the verifier with `setVerifier` and moves admin with `transferAdmin` / `acceptAdmin`.
- Tests: `test-peripheral/unit/KeeperAccount.t.sol` and the signing vector `test-peripheral/fixtures/keeper_account_vector.json`.

## Operating it

- **Move the slot:** the Oracle Safe calls `oracle.setKeeper(account)`. Before that, check `oracle()`, `admin()` (the Oracle Safe) and `verifier()` on the account. Afterwards a push signed by the authority key and submitted by any address lands, and `nonce()` increments.
- **Rotate the authority key or scheme:** deploy the new verifier, then the Oracle Safe calls `setVerifier`. The keeper address does not change. A push signed with the old key then reverts `BadSignature()`.
- **Emergency stop:** the Oracle Safe calls `setKeeper` to a KMS keeper key (`../production/Operations.md`, R4). That revokes the account at once.

## Limit

Whoever can call `setVerifier` or `setKeeper` controls the keeper. A post-quantum keeper adds nothing while the Oracle Safe's owners sign with ECDSA, so the Safe owners must move first or together.
