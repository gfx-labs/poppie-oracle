# Proposal: Euler funds the audit of the hub guard (P1) and adopts it into its periphery

*2026-12-01; updated 2026-12-10. Linear: POP-100. Discussions with Euler are under way.*

> **Now on the launch critical path (D19, amended 2026-12-10).** Poppie launches with P1 on every hub, so P1's audit is a launch gate, not a nice-to-have. Euler funding and adopting it is the preferred route. **Fallback if Euler declines or its timing doesn't fit:** Poppie funds the audit of the same scope, or launches the zero-contract baseline (Euler's `HookTargetGuardian` in the hub slot) and installs P1 once audited.

## The idea

Poppie asks Euler to fund the audit of P1 `HubGuard`, the only Poppie contract in the capability tier (`docs/Overview.md`, "Triage rubric"). In return, Euler can add P1 to its public periphery (`evk-periphery`) as an official hook target that any EVK vault can use.

## Does it make sense?

**Mostly yes.** P1 is small, it fills a gap in Euler's stack, and nothing in it is specific to Poppie. Some work is needed before pitching it (below).

**For:**

- **It fills a gap.** Euler already ships small single-purpose hook targets in `evk-periphery/src/HookTarget`: `HookTargetGuardian` (time-limited pause), `HookTargetAccessControl`, `HookTargetAccessControlKeyring`, `HookTargetMarketStatus` (tokenized-stock market hours, from Chainlink Data Streams), `HookTargetStakeDelegator` and `HookTargetTermsOfUse`. None limits borrow velocity or enforces an origination fee.
- **Any curator can use it.** A per-window borrow limit bounds a forged-collateral or bad-price exploit to one window's borrows: the April 2026 incident of about $230M borrowed in minutes against forged collateral is the pitch. The fee module gives curators revenue that direct callers can't skip.
- **Nothing Poppie-specific.** It works per hub (one deployment serves many vaults, like `HookTargetGuardian`), reads only EVK and EVC state, and the sanctions list is the standard Chainalysis oracle interface. It never touches the Poppie oracle.
- **Euler is already building for tokenized stocks.** `HookTargetMarketStatus` exists for them.
- **Small.** About 220 nLOC for the core, about 297 with the optional modules and interfaces.
- **Licensed `GPL-2.0-or-later`**, like the rest of `evk-periphery`.

**Against, or to resolve first:**

- **One hook target per vault.** P1 takes the slot that `HookTargetGuardian` (D15) or `HookTargetMarketStatus` would use. P1 already includes a guardian pause for that reason. Euler may prefer either separate single-purpose targets plus a generic hook multiplexer, or P1 as a "composite" target. Ask which.
- **Testing.** P1 and P2 now follow Euler's conventions (below), but most tests still use mock vaults. Live evidence on real EVK vaults: P1 on test instance C's hub since 2026-12-03, and stage S1, the launch configuration (P1 on the hub, stock skim block on every escrow, no P2), with its checklist including a liquidation (POP-98). Testing on EVK's `EVaultTestBase` is POP-33 work that should happen before the audit either way.
- **It sits in the borrow path.** A bug can block borrowing on every vault that uses it. Repay and liquidation are never hooked by design: `checkVaultStatus` returns first thing when the batch did not borrow, and unknown selectors hit an empty fallback. Those invariants are exactly what an audit must confirm.
- **The fee needs the borrower to batch a fee borrow.** That shapes integrator UX, and Euler may not want it in a generic stack. It's a separate module and can be left out of the proposal.
- **Timing and control.** If Euler owns the code, release timing follows Euler's process. P1 is now at launch (D19, amended), so Euler's timing gates Poppie's launch: agree a date, or use the fallback above.

## Audit scope and size

nLOC = non-blank, non-comment lines, counted 2026-12-02 after the port to Euler's conventions (below).

| Part | Files | nLOC | In the proposal |
| --- | --- | --- | --- |
| `HubGuard` (entry points, `setHub`) | 1 | 77 | Yes |
| `HubGuardStorage` (config, batch state) | 1 | 52 | Yes |
| `HubBorrowLimit` (per-window net borrow limit) | 1 | 24 | Yes |
| `HubGuardianPause` (renewable pause, flash switch; replaces `HookTargetGuardian` in the slot) | 1 | 26 | Yes |
| `HubOriginationFee` (fee borrow in the same batch) | 1 | 14 | Yes, as an option |
| `HubDebtCap` (per-account debt cap) | 1 | 22 | Optional (weak: split across sub-accounts) |
| `HubScreening` (Chainalysis list and denylist on direct callers) | 1 | 28 | Optional |
| `GuardAccessControl` (roles, EVC-aware callers; shared with P2) | 1 | 27 | Yes |
| Interfaces (`IEVaultHook`, `ISanctionsList`) | 2 | 27 | Yes |
| **P1 total, new code** | **10** | **~297** | |
| P2 `EscrowGuard` and its modules (windows, deposit pause, screening, freeze, skim block) | 7 | 220 | Offered, not needed by Poppie at launch (parked) |
| Local copies of Euler code (`BaseHookTarget`, trimmed `EVCUtil`) | 2 | 76 | No: replaced by upstream imports on adoption |

Not proposed: P3–P5 (~395 nLOC, hardening, specific to the Poppie oracle).

The integration surface counts too: EVK hook semantics (behaviours (a)–(p) in POP-33), EVC batches, and Earn deposits through the hook. This is a small engagement by nLOC. Get quotes from firms Euler already uses rather than estimating cost here.

## Euler conventions (done 2026-12-02)

P1 and P2 now follow `evk-periphery`'s hook targets:

- `GPL-2.0-or-later`, `pragma ^0.8.0`, `@custom:security-contact security@euler.xyz` and `@author` NatSpec; no Poppie-specific references in the contract docs.
- **Roles:** OpenZeppelin `AccessControl` with `DEFAULT_ADMIN_ROLE`, `GUARDIAN_ROLE` (the name `HookTargetGuardian` uses), `DENYLISTER_ROLE`, and `SCHEDULER_ROLE` (P2). As in `SelectorAccessControl`, `grantRole`, `revokeRole` and `renounceRole` are allowed only for an EVC account owner (no sub-accounts, operators, or calls during checks or collateral control), and role holders may act through EVC batches.
- **`BaseHookTarget` behaviour:** `isHookTarget()` returns the magic value only to vaults from the recognized EVault factory, and the appended caller is read only for those vaults. Anyone else is checked as `msg.sender`, so a direct call can't forge the account.
- **Constructors take addresses** (`evc`, `eVaultFactory`, `sanctions`, bounds, `admin`); other roles are granted after deployment.
- **Two deliberate differences, both one-line swaps under Euler's build:** `AccessControl` rather than `AccessControlEnumerable` (OpenZeppelin 5.6's `EnumerableSet` needs `mcopy`, and this repo builds for shanghai), and local copies of `BaseHookTarget` and `EVCUtil` (`src/peripheral/capability/euler/`) because EVK isn't a dependency of this repo yet.
- Tests: the 217 existing peripheral tests pass on the new code, plus 6 new ones against a real `EthereumVaultConnector` (role administration through the EVC, sub-account rejection, role holders acting through the EVC, zero checks). The Arbitrum fork test installs P1 on a real factory hub and Euler Earn still accepts it.

## Before pitching

1. Add EVK to the repo and run P1's invariants on `EVaultTestBase`: repay, liquidation and seizure never blocked, limit rollover, fee batching (POP-33).
2. ~~Port to Euler conventions~~ done (above). Still to agree with Euler: one composite target, or separate targets plus a multiplexer.
3. Write a one-page spec: the threat it bounds, the parameters, and a worked example of the per-window limit.
4. Pitch to Euler with this document and the spec (owner: human, POP-100).
5. Agree the audit timing against Poppie's launch date, since P1 now gates launch.
6. Decide screening before the scope is frozen: `borrow` always screens the borrower and receiver, with no off switch. Either keep it (documented), or add a flag before the audit (POP-55).
