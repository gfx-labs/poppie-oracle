# P1 hub guard: specification

P1 `HubGuard` is the one Poppie contract at launch (D19): the hook target of every hub. It adds an hourly borrow limit per hub, which nothing off-chain can enforce, and carries the guardian pause and the flash-loan switch that a stock hook would otherwise give. It also has an origination-fee module (0 bps at launch), borrower screening and an optional per-account debt cap. The rest of the design is `Design.md`; launch values are in `../production/Parameters.md`, section 7.

**Status:** implemented and tested; audit pending (POP-100). Live on test instance C's hub since 2026-12-03 (`../evidence/TestInstanceC.md`).

## Where a contract can plug in

| Plug-in point | How it works | Verified |
| --- | --- | --- |
| **EVK vault hook** | Each vault has one `hookTarget` and a bitmask of hooked operations (`OP_DEPOSIT` … `OP_VAULT_STATUS_CHECK`). Before a hooked operation, EVK calls the target with the original calldata plus the authenticated caller (20 bytes) appended. If the target reverts, the operation reverts. Operations not in the mask never call it | EVK `422bf24`, `Base.sol` `invokeHookTarget`, `Constants.sol` |
| **Vault status check hook** | `OP_VAULT_STATUS_CHECK` runs at the end of every EVC batch that touched the vault, after all operations. A hook here sees the batch's final state | Same |
| **Vault views from a hook** | During a hooked operation the vault is locked against reentry, but the hook target is exempt for view functions (`nonReentrantView`). So a hook can read `totalBorrows`, `cash` and caps | `Base.sol` |
| **EVC batch** | A user batch can include calls to any contract; account and vault checks run once, at the end | EVC |

**One hook target per vault.** All hub logic must live in one contract. P1 therefore replaces Euler's `HookTargetGuardian` in the hub slot (D15).

## Rules P1 follows

1. **Never block repay or liquidation.** `OP_REPAY`, `OP_REPAY_WITH_SHARES` and `OP_LIQUIDATE` are never hooked. The status-check hook passes when no borrow happened in the batch.
2. **No custody.** P1 holds no user funds and cannot move them.
3. **No upgrades.** Immutable code; parameters only through roles.
4. **`MS_OPS` can always remove the hook** (`setHookConfig`). A buggy hook is fixed by uninstalling it, at the cost of losing its protection.
5. **Bounded roles:** hot keys can only tighten.

## Features

Hooked operations: `OP_BORROW`, `OP_FLASHLOAN` and `OP_VAULT_STATUS_CHECK` (ops 20544, the launch mask in `deployments/arbitrum-prod.json`), plus `OP_DEPOSIT`, `OP_MINT` and `OP_SKIM` if lenders are screened (ops 20579, as on instance C). Whether launch screens lenders is a counsel item (POP-120).

| Feature | Behaviour | Launch setting |
| --- | --- | --- |
| **Borrow rate limit** | On `OP_BORROW`, records the hub's `totalBorrows` before the batch's first borrow (per-batch state, cleared at the status check). On the status check, if a borrow happened, adds the batch's net borrows (the change in `totalBorrows` across the batch, so repays in the same batch net off) to the current window's total and requires it ≤ the hub's limit. The window is fixed and restarts at the first batch after it expires, so up to twice the limit can land across a boundary. Batches with no borrow always pass. A borrow reverts (`StatusCheckNotHooked`) if `OP_VAULT_STATUS_CHECK` is not hooked | Window 1 h; limit per hub (POP-118) |
| **Guardian pause** | A `GUARDIAN_ROLE` holder pauses borrows and flash loans for a set time. A pause can only extend an existing one, each bounded by the immutable `maxPauseDuration`, with no cooldown. Only `MS_OPS` (`DEFAULT_ADMIN_ROLE`) unpauses | `maxPauseDuration` 7 days; guardians: freeze service and Emergency Safe |
| **Screening** | On `OP_BORROW`: the account's EVC owner and the `receiver` must not be on the Chainalysis list or P1's denylist; there is no off switch. On `OP_DEPOSIT`, `OP_MINT` and `OP_SKIM`, when hooked: the same for the caller's EVC owner and the `receiver`. Earn depositors and hub share transfers are never screened | Chainalysis oracle `0x40C5…C8fb` (immutable); denylister unassigned |
| **Origination fee** | Each batch with a borrow must also borrow `fee = amount × rate` to the hub's fee receiver (rounded up per borrow; any borrow to the fee receiver counts as paid). The status check requires paid ≥ owed. Borrows of `type(uint256).max` ("all cash") are rejected | 0 bps (D16); fee receiver may be zero; `MAX_FEE_BPS` 100 (immutable) |
| **Flash-loan policy** | Off, on or paused; no flash-loan fee. `OP_FLASHLOAN` must stay in the hook mask, or flash loans are on regardless of the setting | Off |
| **Account debt cap** | Debt of each borrowing sub-account (via `debtOf`) ≤ a set amount, checked at the status check only for accounts that borrowed in that batch. Per sub-account, not per EVC owner, so easy to split around | Off (0) |

**State:** per hub, the window length and start, the net borrows counted in the window, the limit, the fee rate and receiver, the flash mode and the pause expiry; separately, the debt cap (`debtCap[hub]`). Per batch, in plain storage cleared at the status check: the borrowed flag, the borrows before, owed and paid.

**Configuration:** constructor arguments are immutable (EVC, eVault factory, sanctions oracle, `MAX_FEE_BPS`, `maxPauseDuration`, admin). Per-hub settings go through `setHub(hub, limit, window, feeBps, feeReceiver, flashMode)`: `window` must be non-zero, and the fee receiver may be zero when the fee is zero. **Configure the hub in P1 before installing the hook:** on a hub P1 does not know, every hooked operation reverts `NotHub`.

**Roles:** OpenZeppelin `AccessControl` in Euler's style. `DEFAULT_ADMIN_ROLE` (`MS_OPS`) grants and revokes `GUARDIAN_ROLE` and `DENYLISTER_ROLE`. Role administration is refused from EVC sub-accounts and operators; role holders may act through EVC batches.

**Euler conventions:** `GPL-2.0-or-later`, `@custom:security-contact` and `@author` NatSpec, constructors that take addresses, and `BaseHookTarget` behaviour (`isHookTarget()` answers only vaults from the recognised EVault factory, and the appended caller is read only for those vaults). Two deliberate differences, each a one-line swap under Euler's build: `AccessControl` rather than `AccessControlEnumerable` (OpenZeppelin 5.6's `EnumerableSet` needs `mcopy`, and this repo builds for shanghai), and local copies of `BaseHookTarget` and `EVCUtil` because EVK is not a dependency of this repo.

## Code map and audit scope

nLOC = non-blank, non-comment lines, counted 2026-12-02.

| Part | File | nLOC |
| --- | --- | --- |
| Entry points, `setHub` | `src/peripheral/capability/HubGuard.sol` | 77 |
| Config, batch state, roles | `src/peripheral/capability/hub/HubGuardStorage.sol` | 52 |
| Per-window net borrow limit | `src/peripheral/capability/hub/HubBorrowLimit.sol` | 24 |
| Renewable pause, flash switch | `src/peripheral/capability/hub/HubGuardianPause.sol` | 26 |
| Fee borrow in the same batch | `src/peripheral/capability/hub/HubOriginationFee.sol` | 14 |
| Per-account debt cap | `src/peripheral/capability/hub/HubDebtCap.sol` | 22 |
| Chainalysis list and denylist | `src/peripheral/capability/hub/HubScreening.sol` | 28 |
| Roles, EVC-aware callers | `src/peripheral/capability/euler/GuardAccessControl.sol` | 27 |
| Interfaces | `src/peripheral/interfaces/IEVaultHook.sol`, `ISanctionsList.sol` | 27 |
| **P1 total** | **10 files** | **~297** |
| Local copies of Euler code (not in scope; replaced by upstream imports on adoption) | `src/peripheral/capability/euler/BaseHookTarget.sol`, `EVCUtil.sol` | 76 |

The integration surface is in scope too: EVK hook semantics, EVC batches, and the invariants that repay, liquidation and seizure are never blocked.

**Tests:** `FOUNDRY_PROFILE=peripheral forge test` (`test-peripheral/`): unit and invariant tests on mocks, tests against a real `EthereumVaultConnector`, and Arbitrum fork tests (`HubGuardSanctionsFork.t.sol` against the real Chainalysis list; `EulerForkChecks.t.sol` installs P1 on a hub from Euler's factory). `test-peripheral/guard.sh` checks that the audited `src/` files are identical to `v1-bsc`. Live evidence: P1 on instance C's hub, including a third-party liquidation with P1 installed (`../evidence/TestInstanceC.md`, `../evidence/TenderlyAnalysis.md`, section 5).

## P2 escrow guard (parked)

P2 `EscrowGuard` (`src/peripheral/capability/EscrowGuard.sol`, modules in `capability/escrow/`, about 220 nLOC) is a hook for escrows: depositor screening, an optional account freeze, issuer pause windows, a deposit pause and a `skim` block. It is parked (D19): the stock hook config `(address(0), OP_SKIM)` gives the `skim` block, the other features are not needed at launch, and an account freeze is out of scope (D17). It ran on instance C's escrows until 2026-12-11. `CheckConfig` checks it only when a manifest has a `p2` block.
