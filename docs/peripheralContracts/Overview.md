# Peripheral-contract design: Overview

*Nov 16, 2026. Comparison with the alternative: `docs/Overview.md`. Full detail: `docs/peripheralContracts/Design.md`.*

*Status, Nov 17, 2026: P1–P5 are implemented, with unit, invariant and fork tests (mock EVK; 5 fork tests at pinned Arbitrum block 525105000). EVK integration is unverified and the contracts are not audited.*

## What it is

The zero-contract design (same hubs, issuers, price keeper and liquidity policy) **plus five small Poppie contracts**. They plug into slots the existing contracts already expose, so the audited oracle and the Euler contracts stay unchanged. Each contract is optional, holds no funds, and can be removed.

| Contract | What it adds | Group (see `docs/Overview.md`) |
| --- | --- | --- |
| P1 hub guard | Hourly borrow limit; renewable pause; sanctions blocking; enforced origination fee | 1 (borrow limit); 3 (sanctions, fee); 4 (pause) |
| P2 escrow guard | Issuer maintenance windows and sanctions enforced on-chain; optional account freeze | 3 (sanctions, windows; marginal); optional (freeze) |
| P3 oracle admin guard | Small price fixes instant, large ones delayed or second-approved | 1 (fast gap fixes); 2 (bounds a compromised Oracle Safe) |
| P4 keeper forwarder | Several keeper keys; a cap, per configurable window, on how many prices the keepers can pause | 4 (keeper Safe with push-only Roles) |
| P5 router governor | New listings instant; changes to existing price routes delayed | 4 (router timelock) |

Groups: **1** solves a problem with no zero-contract answer; **2** bounds a compromised key; **3** moves a check Poppie already makes off-chain on-chain; **4** zero-contract already covers it with stock contracts. Only groups 1 and 2 justify building a contract; the recommendation is P1, then P3 if gap data supports it.

## How risk is controlled

| Who | Can do | Limited by |
| --- | --- | --- |
| Price keepers (automated) | Push prices; pause up to N names per configurable window | Oracle move limits; P4 (or, without P4, a keeper Safe whose Roles allow only pushes) |
| Guardian key (on call) | Pause borrowing and deposits; cancel queued oracle changes; revoke keepers | Can only tighten |
| Emergency and cap steward keys | As in the zero-contract design | Euler |
| Oracle multisig | Prices and oracle settings | ±X% of a per-window reference instant; larger moves delayed or second-approved after queuing (P3) |
| Ops multisig | Hubs, LTVs, caps, listings | Its signers; route overwrites delayed (P5); can remove the hooks |

**What bounds a loss:** an hourly borrow limit per hub, plus the same caps, LTV buffers, price checks and loss reserve as the zero-contract design. Repay and liquidation are never blocked by a Poppie contract.

## Pros

Problems with no zero-contract answer (groups 1 and 2):

- **Fast attacks are capped per hour** (P1), without daily cap raises or "cap reached" errors.
- **The oracle admin is fast and bounded** (P3). Zero-contract must choose: a plain Safe (fast, unbounded) or a timelock (bounded, every gap fix waits). P3 lands small fixes instantly, large ones on a second Safe's approval, and bounds a compromised Oracle Safe to ±X% per window.

Hardening of checks Poppie already makes off-chain (group 3):

- Sanctions on direct hub and escrow deposits and borrows. Issuer tokens and USDC already block listed addresses; Earn depositors aren't screened by P1.
- The origination fee is charged on every borrow, not just through the SDK (revenue).
- Issuer maintenance windows are enforced where the issuer doesn't pause on-chain (marginal).

Also available, but covered by stock contracts (group 4): a keeper pause budget (P4; a keeper Safe with push-only Roles prevents keeper pauses entirely), instant listings with delayed overwrites (P5; a router timelock with listings queued ahead), and renewable pauses (Euler's `HookTargetGuardian` gives fixed-time pauses).

Optional: an account freeze, if counsel requires one (P2).

## Cons

- About five contracts to write, test and audit.
- A bug in a Poppie hook can block borrowing or deposits until the hook is removed, which also removes its protection.
- Every borrow must be batched with the fee (the SDK does this).
- More keys to secure.
- The more Poppie can block, the more it may be expected to block (court orders, regulators).

## Costs

| Item | Estimate |
| --- | --- |
| New contract audit | About 5 contracts of roughly 100–300 lines, plus their Euler integration; cost not yet estimated (POP-50) |
| Engineering | Zero-contract work plus the 5 contracts; estimate: POP-50 |
| Launch delay | Estimate: POP-50; none if the contracts are added after a zero-contract launch |
| Running cost | Slightly more gas per borrow, deposit and price push |

## Still not possible

Seizing or returning funds; limiting issuer powers beyond caps; liquidating a name while its market is closed; catching an attacker before they're listed; stopping the ops multisig from changing vault settings or removing the hooks.

Open items: tracked in Linear, project Euler v2 (Poppie).
