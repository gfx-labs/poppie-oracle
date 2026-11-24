# Zero-contract design: Overview

*Nov 16, 2026. Comparison with the alternative: `docs/Overview.md`. Full detail: `docs/zeroContracts/Design.md`.*

## What it is

USDC lending on Euler V2 (Arbitrum) against tokenized US stocks and ETFs. **Poppie writes no new contracts.** It redeploys its audited BSC price oracle unchanged and uses standard Euler and Safe contracts. Lenders deposit into two pooled vaults (Prime and Yield), which lend through four hubs: one for blue chips, and three for riskier names by risk band.

## How risk is controlled

| Who | Can do | Limited by |
| --- | --- | --- |
| Price keeper (automated) | Push prices; pause a name's price | The oracle's per-update and per-window move limits. Preferred (D14): keeper keys behind a Safe with Zodiac Roles that allow only price pushes, so a stolen key can't pause any price |
| Emergency key (on call) | Lower caps and LTVs, or freeze a vault, in seconds | Euler: can only tighten |
| Cap steward key (automated) | Routine cap changes | Euler: a bounded step per interval |
| Oracle multisig | Any price or oracle setting | **Nothing** as a plain Safe; behind a timelock (recommended), every action waits for the delay |
| Ops multisig | Hubs, LTVs, caps, listings | Its signers; optionally a 1-day delay on loosening, and a router timelock (listings queued ahead) |

**What bounds a loss** is set in advance: supply caps per name and per issuer sized to exit liquidity; borrow caps kept just above current borrowing and raised daily; LTV buffers sized for weekend gaps; blocking price checks; and a loss reserve. Repay and liquidation always stay open.

## Pros

- No new code to audit; launches sooner.
- No Poppie code in the borrowing path, so a Poppie bug can't block users.
- Integrators call Euler directly.
- Fewer keys and settings to secure.
- Any peripheral contract can be added later without touching the core.

## Cons

Cons with no zero-contract answer (a peripheral contract solves them):

- **Borrowing bursts are limited only by keeping caps tight**, which means daily cap raises and "cap reached" errors on busy days (P1 solves this).
- **The oracle multisig is either fast or bounded, not both.** As a plain Safe it can set any price instantly. Behind a timelock (recommended) it is bounded, but every gap fix beyond the breaker and every re-seed waits for the delay, so those names stay stale longer (P3 solves this).

Cons that are off-chain only for callers who skip Poppie's app and SDK:

- Sanctions: issuer tokens and USDC already block listed addresses on-chain; direct hub deposits and borrows aren't screened.
- The origination fee: direct callers don't pay it (revenue, not risk).
- Issuer maintenance windows: the issuer's own pause reverts direct calls; windows it doesn't pause on-chain aren't enforced.

Other:

- No way to freeze, seize or return one account's funds.

Not cons once stock contracts are used: a stolen keeper key wiping every price (keeper Roles allow only pushes, D14), and route overwrites without notice (router timelock).

## Costs

| Item | Estimate |
| --- | --- |
| New contract audit | None |
| Engineering | Deployment scripts, keeper extension (prototyped), monitoring; estimate: POP-50 |
| Running cost | Keeper about 0.00009 ETH per run (71 names) |
| Operations | Daily cap raises; an on-call rota for oracle fixes, which wait for the timelock; listings queued ahead of the router timelock |

## Main risks

1. **Thin exit liquidity.** The only buyer for xStocks on Arbitrum is Backed's own inventory: up to $1M per trade on majors in market hours, about $10k on smaller names overnight, none at weekends. Third parties liquidate; Poppie runs no liquidator. Each name is capped at 10–20% of its exit depth.
2. **Issuer keys** can change multipliers instantly (and at Robinhood, burn tokens). The keeper blocks unexplained changes; per-issuer caps limit the rest.
3. **Ops multisig** holds all structural power, with no notice period unless a timelock is added, and signs often, so fatigue is a risk.

Open items: tracked in Linear, project Euler v2 (Poppie).

## Rollout

| Phase | Scope | Gate |
| --- | --- | --- |
| 0 | Extended keeper; Euler and liquidation fork tests | Tests pass; issuer questions answered |
| 1 | About 100 names: 4 hubs, 2 lender vaults | Config check passes; alerts live |
| 2 | Toward 500 names | — |
