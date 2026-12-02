# Proposal: Euler funds the audit of the hub guard (P1) and adopts it into its periphery

*2026-12-01. Linear: POP-100. Assessment only; nothing has been sent to Euler.*

## The idea

Poppie asks Euler to fund the audit of P1 `HubGuard`, the only Poppie contract in the capability tier (`docs/Overview.md`, "Triage rubric"). In return, Euler can add P1 to its public periphery (`evk-periphery`) as an official hook target that any EVK vault can use.

## Does it make sense?

**Mostly yes.** P1 is small, it fills a gap in Euler's stack, and nothing in it is specific to Poppie. Some work is needed before pitching it (below).

**For:**

- **It fills a gap.** Euler already ships small single-purpose hook targets in `evk-periphery/src/HookTarget`: `HookTargetGuardian` (time-limited pause), `HookTargetAccessControl`, `HookTargetAccessControlKeyring`, `HookTargetMarketStatus` (tokenized-stock market hours, from Chainlink Data Streams), `HookTargetStakeDelegator` and `HookTargetTermsOfUse`. None limits borrow velocity or enforces an origination fee.
- **Any curator can use it.** A per-window borrow limit bounds a forged-collateral or bad-price exploit to one window's borrows: the April 2026 incident of about $230M borrowed in minutes against forged collateral is the pitch. The fee module gives curators revenue that direct callers can't skip.
- **Nothing Poppie-specific.** It works per hub (one deployment serves many vaults, like `HookTargetGuardian`), reads only EVK and EVC state, and the sanctions list is the standard Chainalysis oracle interface. It never touches the Poppie oracle.
- **Euler is already building for tokenized stocks.** `HookTargetMarketStatus` exists for them.
- **Small.** About 230 nLOC for the core, about 312 with the optional modules and interfaces.
- **MIT licence**, which can be included in Euler's GPL-2.0-or-later periphery.

**Against, or to resolve first:**

- **One hook target per vault.** P1 takes the slot that `HookTargetGuardian` (D15) or `HookTargetMarketStatus` would use. P1 already includes a guardian pause for that reason. Euler may prefer either separate single-purpose targets plus a generic hook multiplexer, or P1 as a "composite" target. Ask which.
- **Conventions differ.** Euler uses `AccessControlEnumerable` roles, `pragma ^0.8.0`, GPL headers and EVK's own test base. P1 uses its own three roles, `0.8.24`, and is tested only on mocks (217 tests across P1–P5). Porting to Euler's conventions and testing on `EVaultTestBase` is POP-33 work that should happen before the audit either way.
- **It sits in the borrow path.** A bug can block borrowing on every vault that uses it. Repay and liquidation are never hooked by design: `checkVaultStatus` returns first thing when the batch did not borrow, and unknown selectors hit an empty fallback. Those invariants are exactly what an audit must confirm.
- **The fee needs the borrower to batch a fee borrow.** That shapes integrator UX, and Euler may not want it in a generic stack. It's a separate module and can be left out of the proposal.
- **Timing and control.** If Euler owns the code, release timing follows Euler's process. Poppie doesn't need P1 at launch (D19), so this costs little.

## Audit scope and size

nLOC = non-blank, non-comment lines, counted on the working tree 2026-12-01.

| Part | Files | nLOC | In the proposal |
| --- | --- | --- | --- |
| `HubGuard` (entry points, roles, `setHub`) | 1 | 95 | Yes |
| `HubGuardStorage` (config, batch state, roles, EVC caller) | 1 | 71 | Yes |
| `HubBorrowLimit` (per-window net borrow limit) | 1 | 24 | Yes |
| `HubGuardianPause` (renewable pause, flash switch; replaces `HookTargetGuardian` in the slot) | 1 | 26 | Yes |
| `HubOriginationFee` (fee borrow in the same batch) | 1 | 14 | Yes, as an option |
| `HubDebtCap` (per-account debt cap) | 1 | 22 | Optional (weak: split across sub-accounts) |
| `HubScreening` (Chainalysis list and denylist on direct callers) | 1 | 28 | Optional (Poppie: out of scope, POP-55) |
| Interfaces (`IEVaultHook`, `IEVCSubset`, `ISanctionsList`) | 3 | 32 | Yes |
| **Total** | **10** | **~312** | |

Not proposed:

- **P2 `EscrowGuard`, ~300 nLOC, parked.** Its skim block is replicated by stock hook config; windows aren't needed; freeze and screening are out of scope.
- **P3–P5, ~395 nLOC, hardening.** P3 and P4 are specific to the Poppie oracle.

The integration surface counts too: EVK hook semantics (behaviours (a)–(p) in POP-33), EVC batches, and Earn deposits through the hook. This is a small engagement by nLOC. Get quotes from firms Euler already uses rather than estimating cost here.

## Before pitching

1. Add EVK to the repo and run P1's invariants on `EVaultTestBase`: repay, liquidation and seizure never blocked, limit rollover, fee batching (POP-33).
2. Port to Euler conventions, or agree which to keep: roles, pragma, licence header, and whether it's one composite target or separate targets plus a multiplexer.
3. Write a one-page spec: the threat it bounds, the parameters, and a worked example of the per-window limit.
4. Pitch to Euler with this document and the spec (owner: human, POP-100).
