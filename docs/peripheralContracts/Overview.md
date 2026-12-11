# Peripheral-contract design: Overview

*Nov 16, 2026. Comparison with the alternative: `docs/Overview.md`. Full detail: `docs/peripheralContracts/Design.md`.*

*Status, Nov 17, 2026: P1–P5 are implemented, with unit, invariant and fork tests (mock EVK; 5 fork tests at pinned Arbitrum block 525105000). The contracts are not audited, and there is no EVK harness yet (POP-33). Nov 30: code split into `capability/` and `hardening/`, with P1 and P2 composed of feature modules; no behaviour change except P2's new per-escrow `skim` block. Dec 7: P1 and P2 run live on real EVK vaults on test instance C (POP-98); under D19 none ships at launch, P1 comes next, P2 is parked, P3–P5 are not planned. **Dec 10: D19 amended: P1 ships at launch on every hub, gated on its audit (POP-100).***

## What it is

The zero-contract design (same hubs, issuers, price keeper and liquidity policy) **plus five small Poppie contracts**. They plug into slots the existing contracts already expose, so the audited oracle and the Euler contracts stay unchanged. Each contract is optional, holds no funds, and can be removed.

The contracts come in two tiers (definitions in `docs/Overview.md`, "What peripheral contracts actually add"):

- **Capability:** cannot happen without Poppie Solidity, even with honest keys and correct off-chain code. Code: `src/peripheral/capability/`.
- **Hardening:** honest keys and correct off-chain code already give it; the contract bounds a compromised key or an off-chain mistake. Code: `src/peripheral/hardening/`.

| Contract | Tier | What it adds |
| --- | --- | --- |
| P1 hub guard | Capability | Hourly borrow limit; enforced origination fee; sanctions on direct hub callers; optional per-account debt cap. Also carries the renewable pause and flash-loan switch, which a stock hook would otherwise give |
| P2 escrow guard | Capability | Sanctions on direct deposits; optional account freeze; issuer maintenance windows (marginal). Also carries the deposit pause and the `skim` block for Reality escrows, which stock EVK settings would otherwise give |
| P3 oracle admin guard | Hardening | Bounds a compromised Oracle Safe: small price fixes instant, large ones delayed or second-approved |
| P4 keeper forwarder | Hardening | Bounds a stolen keeper key: several keeper keys; a cap, per configurable window, on how many prices the keepers can pause |
| P5 router governor | Hardening | Bounds a compromised ops Safe on routes: new listings instant, changes to existing routes delayed |

**Plan (D19, amended 2026-12-10):** P1 at launch on every hub (hourly borrow limit; fee module at 0 bps; guardian pause; flash off), gated on its audit; the hardening tier is not planned. (Was, 2026-12-01: zero contracts at launch, then P1.) P2 is parked: its `skim` block is replicated by stock hook config, windows aren't needed, and freeze and screening are out of scope. Every item is sorted with the triage rubric in `docs/Overview.md`. P1's audit is proposed for Euler funding (`EulerAuditProposal.md`, POP-100).

## How risk is controlled

| Who | Can do | Limited by |
| --- | --- | --- |
| Price keepers (automated) | Push prices; pause up to N names per configurable window | Oracle move limits; P4 (or, without P4, a KMS-held keeper key, D14) |
| Guardian key (on call) | Pause borrowing and deposits; cancel queued oracle changes; revoke keepers | Can only tighten |
| Emergency and cap steward keys | As in the zero-contract design | Euler |
| Oracle multisig | Prices and oracle settings | ±X% of a per-window reference instant; larger moves delayed or second-approved after queuing (P3) |
| Ops multisig | Hubs, LTVs, caps, listings | Its signers; route overwrites delayed (P5); can remove the hooks |

**What bounds a loss:** an hourly borrow limit per hub, plus the same caps, LTV buffers, price checks and loss reserve as the zero-contract design. Repay and liquidation are never blocked by a Poppie contract.

## Pros

Capability tier (P1, P2):

- **Fast attacks are capped per hour** (P1), without daily cap raises or "cap reached" errors.
- **Sanctions on direct hub and escrow deposits and borrows.** Issuer tokens and USDC already block listed addresses; Earn depositors aren't screened by P1.
- **The origination fee is charged on every borrow,** not just through the SDK (revenue).
- **Issuer maintenance windows** are enforced where the issuer doesn't pause on-chain (marginal).
- Optional: an account freeze, if counsel requires one (P2); a per-account debt cap (P1, easy to dodge).

Hardening tier (P3, P4, P5), each with a stock alternative:

- **The oracle admin is fast and bounded** (P3). An honest plain Safe is already fast; P3 bounds a compromised Oracle Safe to ±X% per window without making every gap fix wait, as a timelock would.
- **A keeper pause budget** (P4). A keeper Safe with push-only Roles prevents keeper pauses entirely.
- **Instant listings with delayed overwrites** (P5). A router timelock delays both, with listings queued ahead.

## Cons

- About five contracts to audit (all are written).
- A bug in a Poppie hook can block borrowing or deposits until the hook is removed, which also removes its protection.
- Every borrow must be batched with the fee (the SDK does this).
- More keys to secure.
- The more Poppie can block, the more it may be expected to block (court orders, regulators).

## Costs

| Item | Estimate |
| --- | --- |
| New contract audit | About 5 contracts of roughly 100–300 lines, plus their Euler integration; cost not yet estimated (POP-50) |
| Engineering | Zero-contract work plus the 5 contracts; estimate: POP-50 |
| Launch delay | Estimate: POP-50. At launch only P1, whose audit (POP-100) is the gate |
| Running cost | Slightly more gas per borrow, deposit and price push |

## Still not possible

Seizing or returning funds; limiting issuer powers beyond caps; liquidating a name while its market is closed; catching an attacker before they're listed; stopping the ops multisig from changing vault settings or removing the hooks.

Open items: tracked in Linear (project Euler v2), which is the source of truth for open work.
