# Post-quantum Safe owners: design note (POP-110)

## Why this matters more than the keeper

The keeper account (`src/peripheral/pq/KeeperAccount.sol`) can move to a quantum-safe verifier with one `setVerifier` call. That call, `setKeeper`, `adminSetPrice` and every governance change are made by Safes (the Oracle Safe and `MS_OPS`). Each Safe owner today is a secp256k1 EOA, and its public key is on-chain after its first signature. A quantum attacker would forge two of three owner signatures and take the admin directly. **A post-quantum keeper adds nothing while the admin is ECDSA.**

## Design

Safe accepts contract owners: it checks their signatures with EIP-1271 (`isValidSignature(bytes32, bytes)`, a "contract signature" with `v = 0`). So each human owner can become a small owner contract:

- `PQOwner` holds one ML-DSA-44 public key (stored as code, as `HybridVerifier` does) and an `IPQVerifier`.
- `isValidSignature(hash, sig)` returns the EIP-1271 magic value only if `sig` is a valid ML-DSA-44 signature of `hash` (pure mode, empty context) under that key. A hybrid variant would also require the owner's existing ECDSA signature.
- Replacing an owner EOA with its `PQOwner` is a normal `swapOwner` (see `RotationRunbook.md`, step 1). Threshold and modules are unchanged.
- The same `IPQVerifier` serves the keeper account and the owners, so one audited verifier unblocks both.

The ML-DSA keys belong to people, not services, so they must live on a signer device that can produce ML-DSA-44 signatures (not GCP KMS).

## Rules

1. **Order.** Migrate the Safe owners before, or together with, switching the keeper account to a PQ verifier. Never after.
2. **Verifier swaps are admin power.** Whoever can call `KeeperAccount.setVerifier` or `setKeeper` controls the keeper. A PQ keeper is only as strong as the Safe above it.
3. **Hybrid first.** Use hybrid owners (ECDSA and ML-DSA) until the PQ verifier and signer tooling have been reviewed and run for a while. That keeps today's security if the new code has a bug.
4. **No forced timeline.** Nothing here ships before its external dependencies exist.

## Blocked on (external)

- An audited ML-DSA-44 verifier on Arbitrum (precompile, Stylus or library).
- Safe{Wallet} and the transaction service supporting signing flows for PQ-verifying owner contracts.
- Hardware wallets or signer devices that produce ML-DSA-44 signatures.

## Adoption triggers

Start the migration when all three blockers above are resolved. Reconsider the Oracle Safe timelock (D13) when it starts: a delay gives time to react if owner keys are forged before every owner has moved.
