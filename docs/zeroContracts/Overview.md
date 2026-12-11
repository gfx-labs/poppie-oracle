# Zero-contract design: Overview

*Nov 16, 2026. Comparison with the alternative: `docs/Overview.md`. Full detail: `docs/zeroContracts/Design.md`.*

> **Baseline design, not the launch configuration.** Since 2026-12-10 (D19, amended) Poppie launches with this design **plus one Poppie contract, the P1 hub guard, on every hub** (hourly borrow limit, fee module at 0 bps, guardian pause), gated on P1's audit (POP-100). Everything else here applies to the launch. Where this page says "no Poppie contracts", read "no Poppie contracts except P1". If P1's audit doesn't land in time, this page is the fallback launch.

## What it is

USDC lending on Euler V2 (Arbitrum) against tokenized US stocks and ETFs. **Poppie writes no new contracts.** It redeploys its audited BSC price oracle unchanged and uses standard Euler and Safe contracts. Lenders deposit USDC into **one hub per issuer** (D20), directly or through a Euler Earn vault. **Launch is one hub, the Reality hub, with Reality rTokens only.** Inside a hub, each name gets its own LTV and cap by risk band. Each later issuer gets its own hub, so lenders in one hub bear only that issuer's failure.

## How risk is controlled

| Who | Can do | Limited by |
| --- | --- | --- |
| Price keeper (automated) | Push prices; pause a name's price | The oracle's per-update and per-window move limits. One key in Google Cloud KMS, used only by the keeper (D14) |
| Emergency key (on call) | Lower caps and LTVs, or freeze a vault, in seconds | Euler: can only tighten |
| Cap steward key (automated) | Routine cap changes | Euler: a bounded step per interval |
| Oracle multisig | Any price or oracle setting | Its signers: a plain Safe, as on BSC, with alerts on every admin call (D13; no timelock at launch) |
| Ops multisig | Hubs, LTVs, caps, listings | Its signers; alerts on every change (D12; no timelock at launch) |

**What bounds a loss** is set in advance: supply caps per name and per issuer sized to exit liquidity; borrow caps kept just above current borrowing and raised daily; LTV buffers sized for weekend gaps; blocking price checks; and a loss reserve. Repay and liquidation always stay open.

## Pros

- No new code to audit; launches sooner.
- No Poppie code in the borrowing path, so a Poppie bug can't block users.
- Integrators call Euler directly.
- Fewer keys and settings to secure.
- Any peripheral contract can be added later without touching the core.

## Cons

Cons with no zero-contract answer (a peripheral contract solves them):

- **Borrowing bursts are limited only by keeping caps tight**, which means daily cap raises and "cap reached" errors on busy days (P1 solves this, and is at launch under the amended D19).
- **The oracle multisig is fast and unbounded.** As a plain Safe (D13, as on BSC) it can set any price instantly. A timelock or P3 would bound it, but both are hardening and not planned at launch.

Cons that are off-chain only for callers who skip Poppie's app and SDK:

- Sanctions: issuer tokens and USDC already block listed addresses on-chain; direct hub deposits and borrows aren't screened.
- The origination fee: direct callers don't pay it (revenue, not risk).
- Issuer maintenance windows: the issuer's own pause reverts direct calls; windows it doesn't pause on-chain aren't enforced.

Other:

- No way to freeze, seize or return one account's funds.

Accepted at launch (hardening, handled off-chain): a stolen keeper key can wipe every price (KMS-held key, alerts, `setKeeper` runbook, D14), and `MS_OPS` can overwrite a route without notice (alerts, D12).

## Costs

| Item | Estimate |
| --- | --- |
| New contract audit | None |
| Engineering | Deployment scripts, keeper extension (prototyped), monitoring; estimate: POP-50 |
| Running cost | Keeper about 0.00009 ETH per run (71 names) |
| Operations | Daily cap raises; an on-call Oracle Safe rota for gap fixes |

## Main risks

1. **Thin exit liquidity.** Reality rTokens are the launch assets (D10). Their only pools are a few Uniswap v3 USDC pools of about $190k each. Reality's RFQ is reachable without registration through UniswapX, CoW, 0x and 1inch Fusion, at $12k–$96k per trade by name; registered redemption needs KYB and is ruled out (RE-10, RE-19, POP-70). Third parties liquidate; Poppie runs no liquidator. Each name is capped at a share of its exit depth. (xStocks, for later: Backed's inventory is the only buyer.)
2. **Issuer keys** can change multipliers instantly (and at Robinhood, burn tokens). The keeper blocks unexplained changes; per-issuer caps limit the rest.
3. **Ops multisig** holds all structural power, with no notice period unless a timelock is added, and signs often, so fatigue is a risk.

Open items: tracked in Linear (project Euler v2), which is the source of truth for open work.

## Rollout

| Phase | Scope | Gate |
| --- | --- | --- |
| 0 | Extended keeper; Euler and liquidation fork tests; P1 audit (POP-100) | Tests pass; issuer questions answered; P1 audit findings closed |
| 1 | Reality names only (count TBD, POP-70): one hub (Reality) with P1; Earn optional | Config check passes (P1 on the hub, stock skim block on every escrow); alerts live. Before phase 2: hub-list scripts and a two-hub fork test (POP-14) |
| 2 | Next issuer in its own hub (xStocks first candidate, POP-72) | Its issuer gate passes |
| 3 | Toward 500 names; split an issuer's hub by band only on a trigger | — |
