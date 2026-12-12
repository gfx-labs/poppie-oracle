# Poppie v2 on Arbitrum: Design (zero-contract baseline)

> **Launch configuration (D19, amended 2026-12-10): this design plus one Poppie contract, the P1 hub guard, on every hub** (`docs/peripheralContracts/Design.md`, P1). P1 carries the hourly borrow limit, the fee module at 0 bps and the guardian pause, and takes the hub hook slot instead of Euler's `HookTargetGuardian` (D15). Launch is gated on P1's audit (POP-100). Everything else in this document applies to the launch. Sections that describe the zero-contract baseline as such ("What this design cannot do", "What not writing contracts saves", the zero-contract enforcement column) remain as the fallback if P1 is not ready.

*Nov 16, 2026. This is the baseline design. Poppie deploys no new contracts: the audited v1 `PoppieEulerOracle` and `PoppieEulerAdapter` (tag `v1-bsc`) are redeployed unchanged, and everything else is stock Euler and Safe. The peripheral-contract design (`docs/peripheralContracts/Design.md`) is this design plus five small Poppie contracts, and documents only what differs. Executive comparison: `docs/Overview.md`.*

*Evidence is cited by finding ID: XS (`docs/issuerResearch/xStocks.md`), RH (`Robinhood.md`), RE (`Reality.md`), DN and ON (`Dinari-Ondo.md`), KEEP-2 to KEEP-30 (`docs/evaluation/Keeper.md`), and A, B, DIV, PATH, PAUSE, KEEP-1 (`docs/evaluation/Contracts.md`).*

## Summary

- **What:** USDC lending on Euler V2 (Arbitrum) against tokenized equities, starting with Reality rTokens at launch (count and caps TBD, POP-70) toward 500.
- **Contracts:** the v1 oracle and adapter, plus stock Euler (EVK, EulerRouter, Earn, `GovernorAccessControlEmergency`, `CapRiskSteward`) and Safes. Timelocks are hardening and are not used at launch (D12, D13; same as BSC, whose oracle admin is a 2-of-3 Safe with no timelock). **At launch, one Poppie contract: the P1 hub guard on every hub (D19, amended 2026-12-10).**
- **Hubs: one USDC hub per issuer (D20, decided 2026-12-11).** Launch is one hub, the Reality hub, listing Reality rTokens only. Each later issuer gets its own hub. Within a hub, names are tiered by per-name LTVs and caps, not by separate hubs. See "Hubs".
- **Prices:** a keeper extended from the BSC keeper pushes one USD price per asset, used for both borrowing and liquidation, after blocking checks on the stock price and the issuer multiplier (D11).
- **Risk:** losses are bounded by limits set in advance (supply caps, borrow-cap headroom, LTV buffers, the loss reserve). Tightening is instant through a hot key; loosening needs `MS_OPS`, apart from bounded cap raises by the cap steward.
- **Primary launch issuer: Reality rTokens (D10, decided 2026-12-01).** The main open risk is Reality's exit liquidity: four Uniswap pools of about $190k each, plus Reality's RFQ through UniswapX, CoW, 0x and 1inch Fusion at $12k–$96k per trade (no registration; no fill seen yet). Registered redemption needs KYB and is ruled out (RE-10, RE-19, POP-70). Launch caps are not set yet (POP-43).

| Choice | Gain | Cost |
| --- | --- | --- |
| Reuse the existing oracle | No new oracle code to audit | One price for borrowing and liquidation; pause wipes price state; one admin and one keeper address |
| Stock Euler contracts, governed by a Safe through Euler's emergency governor | Nothing new to audit; no Poppie code in the borrow path; instant tightening by a hot key; bounded cap raises without signing | Coarse on-chain limits; no per-account controls; no borrow rate limit; Oracle Safe unbounded or fully delayed; users trust `MS_OPS`'s signers |
| One hub per issuer; one hub (Reality) at launch | A lender's loss from one issuer failing stays in that issuer's hub; liquidation discount and rates fit the issuer's exit route; one hub to configure and monitor at launch | Lenders in a hub share every one of that issuer's names; USDC splits across hubs as issuers are added; a borrower needs one sub-account per issuer |
| Reinvesting issuers only | No dividend handling | Smaller listable set |

Euler allows at most 10 collaterals per account, so large portfolios need several sub-accounts. All numbers are proposed starting values.

## How to read the controls

| Label | Meaning |
| --- | --- |
| **[v1]** | Enforced by `PoppieEulerOracle` or `PoppieEulerAdapter` |
| **[Euler]** | Enforced by stock Euler code (EVK, EulerRouter, evk-periphery, Earn) |
| **[Safe]** | Enforced only by a Safe's signer threshold |
| **[Policy]** | Enforced only by Poppie's back end or runbooks. Not visible to or enforceable by the chain |

Anything labelled **[Policy]** is a promise, not a guarantee, and must be published as such.

Three Safes are used:

- **Oracle Safe**: holds the oracle admin.
- **`MS_OPS`**: 3-of-5; governs the hubs, escrows, router, adapter and Earn.
- **Reserve Safe**: holds the loss reserve.

## How it works

### Lenders

```mermaid
flowchart LR
  L["Lender<br/>USDC"] -- deposit --> E["Euler Earn<br/>(optional at launch)<br/>keeps perf. fee"]
  L -. "or deposit directly" .-> H
  E -- allocate --> H["Hubs<br/>one per issuer<br/>(Reality at launch)<br/>keep interestFee"]
  H -- lend --> B["Borrowers<br/>pay interest"]
  B -. interest .-> H
  H -. interest .-> E
  E -. yield .-> L
```

### Borrowers

```mermaid
flowchart LR
  W["0 Wrap if the token rebases<br/>issuer wrapper"] --> D["1 Deposit<br/>into escrow vault"]
  D --> EN["2 Enable on EVC<br/>escrow shares count<br/>as collateral"]
  EN --> BO["3 Borrow USDC<br/>hub.borrow"]
  BO --> HC["4 Health check<br/>one price per asset<br/>fail: borrow reverts"]
  HC --> LO["Loan open"]
  LO -- repay --> R["Repay, withdraw<br/>position closed"]
  LO -- "health below<br/>liquidation LTV" --> LQ["Liquidation<br/>liquidator repays the debt<br/>and takes stock at a discount"]
```

There is one health figure per account. "Can borrow" and "liquidatable" differ only by the borrow LTV versus the liquidation LTV.

### Prices and risk settings

```mermaid
flowchart LR
  subgraph Prices
    M["Market data<br/>+ issuer multipliers"] --> X["Keeper gates<br/>stock price vs 2nd source<br/>multiplier vs issuer API"] --> K["Keeper key<br/>pre-simulates, pushes"] --> O["PoppieEulerOracle"] --> AD["PoppieEulerAdapter"] --> RT["EulerRouter"] --> HB["Hubs"]
  end
  RE["Risk engine<br/>proposes changes"] --> OPS["MS_OPS Safe<br/>decoded, simulated review"] --> V["Vaults<br/>LTVs and caps"]
  OS["Oracle Safe"] --> O
  OPS --> RT
  OPS --> AD
```

## Asset classes

| | Blue chip | Long tail |
| --- | --- | --- |
| Criteria | Index ETF or top-50 US stock; daily volume ≥ $500M; on-chain exit depth ≥ $1M at ≤ 2% slippage; 90-day volatility ≤ 45% | All other listed names |
| Max borrow / liquidation LTV | 70% / 75% **[Policy]** | Set by band **[Policy]** |
| Max supply cap | 20% of exit depth **[Policy]** | 10% of exit depth **[Policy]** |
| Listed in | Its issuer's hub | Its issuer's hub |

Class and band are **per-name LTV and cap tiers inside an issuer's hub**, not separate hubs. Their ceilings are not stored on-chain. Euler enforces only that borrow LTV ≤ liquidation LTV, and that lowering a liquidation LTV can ramp while raising one is instant **[Euler]**.

| Band (long tail) | Profile (90-day volatility) | Max borrow / liquidation LTV **[Policy]** |
| --- | --- | --- |
| M1 | ≤ 60%, deep liquidity | 50% / 58% |
| M2 | 60–90% | 45% / 52% |
| M3 | > 90%, or thin liquidity | 35% / 42% |

Names change class or band by policy: promoted after 30 days meeting the criteria, demoted after 5 days failing one. Each change is one `MS_OPS` batch on the name's hub **[Policy]**.

**Reality at launch:** no Reality name meets the blue-chip criteria today. The pools lose 4.5–6.5% on a $5k sale, and the RFQ allows $12k–$96k per trade (`docs/arbitrumTest/TenderlyAnalysis.md`). So every launch name is long tail, banded by volatility, with caps sized from the RFQ limit (see "Thin liquidity and liquidations").

## Hubs

**Decided (D20, 2026-12-11): one USDC hub per issuer.** Launch has one hub, the **Reality hub**, listing Reality rTokens only. Each issuer added later (xStocks, Robinhood, Dinari, Ondo; POP-72) gets its own hub. Its escrows are collateral only in that hub. Replaces the earlier Prime hub plus band hubs M1–M3 (`docs/legacy/`).

### Why per issuer, not per band

- **The issuer is the largest correlated risk.** A stolen minter key, an unbacked token, a beacon upgrade or a freeze hits every name of one issuer at once (R1, `L_issuer`). With one hub per issuer, lenders in one hub bear only that issuer's failure, and R1 for an issuer is bounded by its hub's borrowable cash.
- **The exit route is per issuer.** Every Reality name exits through Reality's RFQ and the same payout float; xStocks names would exit through Backed's inventory. Liquidation economics, and so the hub's maximum liquidation discount (a hub-wide setting in EVK), group by issuer, not by volatility.
- **The asset count is no reason to split.** EVK sets LTVs and caps per collateral, so one hub can tier every name. 300 and 500 collaterals in one hub were measured (B9: `setLTV` batches fit; `LTVList()` 135k / 225k gas). The limit is off-chain: `VaultLens.getVaultInfoFull` passes 50M gas near 500 collaterals.
- **Separate band hubs would add costs without reducing risk at Reality's caps.** USDC would be spread across thin hubs, blue chips would be listed in every hub, and each hub would add config, checks, monitoring and governance. Lender risk is bounded by caps (tens of $k per name, from the RFQ limits) and `L_event`, not by the number of hubs.

### Costs accepted

- **One sub-account per issuer.** An EVC account has one controller, so a borrower can't borrow against two issuers' tokens in one sub-account. The same stock from two issuers (rAAPL and AAPLx) sits in two hubs. The app and SDK open one sub-account per issuer. Euler's limit of 10 collaterals per account also applies within each hub.
- **USDC splits across hubs** once there is a second issuer. Euler Earn routes lender USDC across the issuer hubs then.
- **Per-hub work:** each hub needs its IRM, fee receiver, P1 `setHub`, caps, governor wiring, config check and monitor coverage. The scripts take the hub list as input (see "Before the second hub").

### Hub settings (per hub; values: POP-43)

| Setting | Reality hub (launch) | Enforced by |
| --- | --- | --- |
| Max liquidation discount | Covers the weakest listed name's exit: RFQ slippage plus holding seized stock over a weekend. Placeholder up to 20% | **[Euler]** |
| Interest fee | TBD (proposed range 15–25%) | **[Euler]**: 10–100% is always allowed |
| Rate floor (IRM base rate) | TBD (proposed range 3–5%) | **[Euler]**: Kink IRM parameters |
| Borrow cap and P1 hourly limit | Sized from `L_event` (R2) | **[Euler]**, **[Poppie]** P1 |
| Flash loans | Off at launch (P1, D19 amended). In the zero-contract baseline: on and free, so third-party liquidators need no capital where the exit is atomic (see "Flash loans and fees") | P1 / **[Euler]** |

Exposure rules per hub, enforced through supply caps **[Policy]**:

- no correlated group (sector, or names that gap together) exceeds 30% of the hub's collateral value at cap;
- per-stock caps, so the same stock from two issuers is capped in total across hubs.

### When to split an issuer's hub

Split an issuer's hub by band only when it hits a real limit, recorded in the monitor (POP-78):

- the hub's debt approaches `L_event`, and a tighter hourly limit or cap headroom would block normal borrowing;
- a correlated group stays above 30% of the hub's exposure and can't be capped down;
- some names need a much larger liquidation discount than the rest, so one hub-wide discount overpays liquidators on the others;
- about 400 collaterals in one hub, before the lens and listing-gas limits (B9).

### Before the second hub

A second hub must not be the first time the scripts see one. Planned in POP-14:

- **Scripts take a hub list.** Deploy, grants, listing and config-check scripts read a hub list (issuer, hub, IRM, fee receiver, P1 settings, names), not one hard-coded `HUB`. Launch runs it with one entry. The config check asserts, for each hub: P1 is the hook with the expected ops and `setHub` is configured; the fee receiver is set; every escrow listed in it belongs to its issuer; **no escrow is collateral in more than one hub**.
- **Two-hub fork test.** On an Arbitrum fork: one oracle, adapter, router and P1 shared by two hubs (Reality and a second issuer; xStocks wrappers, or a second Reality-style set for the test). Check:
  - the config check passes with N = 2;
  - each hub's P1 limit and pause are independent;
  - a sub-account can't hold both hubs as controllers;
  - a liquidation in one hub, and bad debt left there, don't change the other hub's share price;
  - an Earn vault allocates to and withdraws from both hubs.

### Revenue

- **Interest fee and rate floor:** per hub (table above). Proposed starting values were 10–25% and 2–5% by risk; the Reality hub's values are set in POP-43.
- **Euler's protocol share:** EVK sends up to 50% of the interest fee to Euler's protocol receiver (`ProtocolConfig`). On Arbitrum it is 0% today (read on a fork 2026-11-23), but Euler can raise it up to the 50% cap. A hub with no fee receiver sends 100% of the interest fee to Euler, so every hub must have `setFeeReceiver` set.
- **Earn:** optional at launch, with one hub. Lenders can deposit straight into the Reality hub. One Earn vault over the Reality hub would let lenders keep a single deposit when issuer hubs are added. Whether to launch with it, and its performance fee, is a product decision (POP-43). With several hubs, Earn allocation limits per hub are set by policy **[Policy]**.
- **Origination fee:** see "Flash loans and fees".

### Loss reserve

Hubs run with `CFG_DONT_SOCIALIZE_DEBT` **[Euler]**, so debt left on an account with no collateral stays there. The reserve Safe repays it with `repay(amount, account)` **[Safe]**.

- **Funding:** part of Poppie's interest fee (hub `feeReceiver`).
- **Fallback:** if bad debt exceeds the reserve, `MS_OPS` turns loss-sharing back on (`setConfigFlags`).

Repay quickly: until the reserve repays, the hub's share price overstates its assets.

## Issuers

At launch Reality rTokens are the primary assets (D10). Reality pays dividends outside the token, to the depositor (RE-9), so they never reach the escrow (D4 amended). Every other issuer listed must reinvest dividends.

| Issuer | Mechanism | Held in the escrow vault | Priced asset |
| --- | --- | --- | --- |
| xStocks | `balanceOf` rebases on multiplier changes (splits, reinvested dividends, optional management fee) | The V2 wrapper (`wrapperAddressV2`). Never the legacy wrapper. See `docs/issuerResearch/xStocks.md` | The wrapper share |
| Dinari | Balances rebase on splits; cash dividends (USD+) to KYC-registered holders | Wrapped dShare, if its issues are resolved. See `docs/issuerResearch/Dinari-Ondo.md` | The wrapper share |
| Ondo GM | Static balances, dividends reinvested | The token | The token. **Not on Arbitrum**: the BSC token addresses have no code there |
| Robinhood | Static raw balances (ERC-8056); `uiMultiplier()` carries splits and reinvested dividends | The token. See `docs/issuerResearch/Robinhood.md` | The token. **Robinhood Chain only today**; Arbitrum expected |
| Reality | Static raw balances (ERC-8056) since 2026-10-17, rebased before; cash (USDT0) and stock (rToken) dividends paid separately to the depositor via Merkl; withheld for unsupported protocols | The token. See `docs/issuerResearch/Reality.md` | The token. **On Arbitrum; primary launch issuer** (D10) |
| Others | Not researched (POP-72) | — | — |

- **No issuer wrapper:** for a rebasing token without one, an unmodified OpenZeppelin `ERC4626` (`decimalsOffset = 0`, with a seed deposit) is the fallback (D3).
- **Not listed at launch:** tokens that pay cash dividends into the holder's balance or the escrow (D4). Reality's dividends bypass the escrow (paid to the depositor through Merkl, withheld until Merkl supports Poppie's escrows, RE-9), so D4 doesn't exclude them. `skim` is disabled on every Reality escrow with the stock hook config `(address(0), OP_SKIM)`.

**Why the wrapper:** an EVK vault tracks its own cash. Tokens that arrive without a deposit can be taken by anyone through `skim`, and a reverse split leaves the vault owing more than it holds. A wrapper's share count never changes on its own.

**Pricing rule: the wrapper share is the oracle base** (for rebasing tokens; ERC-8056 tokens are their own base).

- **The rule:** configure a direct `wrapper → USD → adapter` route, and never register the wrapper as a resolved vault.
- **Why:** resolving to the rebasing token makes collateral value jump the moment the multiplier activates, while the stored price is still old (PATH-2).
- **Enforcement:** a config-check script checks this before every listing **[Policy]**.

**Keeper pricing:** price per wrapper share = equity price × equity per share, using the multiplier in effect at the push block. For xStocks, equity per share is `wrapper.convertToAssets(1e18) / 1e18`, which equals the token's `getCurrentMultiplier()`. For Robinhood, price per token = equity price × `uiMultiplier() / 1e18`.

Per-issuer mechanics, controls, liquidity, keeper rules, listing rules and reference addresses: `docs/issuerResearch/xStocks.md`, `Robinhood.md`, `Reality.md`, `Dinari-Ondo.md`. One-page comparison: `docs/issuerResearch/Issuer-Overview.md`.

### All issuers

**Issuer risk:** an issuer or custodian failure hits all its tokens at once. Exposure per issuer, and per underlying stock across issuers, is capped through supply caps **[Policy]**.

**Listing checks per issuer:**

- admin powers (pause, freeze, seize, burn from any holder);
- transfer restrictions, including who may receive seized collateral;
- whether the wrapper and escrow addresses must be allowlisted;
- whether token or wrapper contracts are upgradeable.

## Risk management

Risk management is the primary goal of this design. This chapter lists what can go wrong, which levers bound each risk, how fast each lever acts and who holds it, and what this design cannot do. The metrics (R1–R10) are defined below. The levers the peripheral design adds are in `docs/peripheralContracts/Design.md`.

### Principles

1. **Losses are bounded by what is set in advance, not by how fast we react.** The Kelp/Aave attacker borrowed about $230M within minutes; a Safe takes minutes to hours to sign. So supply caps, borrow-cap headroom and LTVs, set before an incident, are the real bound. Response levers only stop it from growing.
2. **Tightening is fast; loosening is slow.** Keys that can only tighten may be hot and act in seconds. Anything that raises exposure needs `MS_OPS`, or a bounded steward.
3. **Repay and liquidation stay open.** Every lever below except the vault-wide disable leaves them working, so a freeze never traps a borrower or blocks the hub from recovering.
4. **Anything labelled [Policy] is a promise, not a guarantee.**

### Risk appetite

Set by Poppie: the largest loss from one issuer's collateral turning out unbacked (`L_issuer`), the largest loss from one fast event (`L_event`), the largest account's share of a hub's debt (`C_account`), and the time to freeze (`T_freeze`). Caps, borrow-cap headroom and the loss reserve are sized from them (R1–R3, R7–R8 below). Values: POP-43.

### Risk register

| Risk | Levers in this design | What bounds the loss | What remains |
| --- | --- | --- | --- |
| **Unbacked or forged collateral**: an issuer minter key is stolen, an issuer upgrade goes wrong, or a bridged token is exploited (the Kelp route) | No bridged tokens at launch **[Policy]**; supply caps per name and per issuer (R1) **[Euler]**; hub borrow cap kept a set headroom above borrows (R2) **[Euler]**; alerts on issuer mints, upgrades and supply jumps; emergency freeze of caps or borrow LTV | The smaller of R1 and R2 | Up to that bound is lost before anyone acts; the reserve covers it (R3) |
| **Wrong price within the oracle's bounds** (keeper bug, bad feed, wrong multiplier) | Keeper's blocking gates (D11) **[Policy]**; per-push breaker and cumulative cap **[v1]**; borrow headroom (R2); emergency freeze | Breaker and cumulative cap per name; R2 across hubs | A wrong price inside the breaker goes live until the next push or a freeze |
| **Issuer multiplier error** (HONx, SOXX) | Keeper's multiplier gate: unexplained changes are not pushed (KEEP-11) **[Policy]** | The price stays at the last good value | Wrapper balances already reflect the error; the name goes stale until fixed |
| **Oracle Safe compromised** | Signer hygiene; alerts on every admin call; option to put the oracle admin behind a timelock (D13) | **None** if the admin is a Safe: any price, instantly. With a timelock: nothing lands before the delay | Unbounded (Safe) or slow corrections (timelock). R2 limits how much can be borrowed against a forged price |
| **Keeper key stolen** | Breaker and cumulative cap **[v1]**; Oracle Safe revokes with `setKeeper`; the key lives in Google Cloud KMS, is used only by the keeper service, and its IAM is limited to that service (D14) | Breaker per push, cumulative cap per window | Wrong prices within the breaker until revoked; it can pause **every** asset, wiping every price (recovery is about 12M gas of `adminSetPrice`). Hardening, Medium (denial of service): handled off-chain (KMS IAM, alerts, `setKeeper` runbook) |
| **`MS_OPS` compromised** | Signer hygiene; decoded, simulated review; alerts on every governance change; Euler's emergency governor, with optional timelocks (D12) | Without a timelock, nothing: any LTV, route or hook, instantly. With a timelock: visible for the delay and cancellable | Users trust its signers |
| **Liquidations fail** (thin exit, weekends) | Caps sized to exit depth per priced session, LTV buffers, discounts, session gating, loss reserve (see "Thin liquidity and liquidations") **[Policy]** | Exit depth × cap share per name (R5) | Bad debt above the reserve is socialized (`MS_OPS` turns loss-sharing on) |
| **Gap through the breaker** (Monday open, earnings) | Price goes stale (borrow, withdraw and liquidation freeze for holders); LTV buffers; pre-built `adminSetPrice` batches | LTV buffer per class | Stale names can't be liquidated until the Oracle Safe signs |
| **Issuer burns from, freezes or pauses an escrow** | Per-issuer caps; alerts; `pauseAssets`; LTV cuts | R1 for that issuer | Escrow cash is overstated after a burn; the last depositors can't withdraw |
| **Stolen funds or sanctioned users** | Issuer-token and USDC screening; app and SDK screening (see "Sanctions") | Nothing on-chain beyond the issuer and USDC lists | Direct contract callers are not screened by Poppie; funds can't be frozen or returned |
| **Lender run** | Kink IRM; Earn allocation; utilization alerts (R6) | Utilization above the kink makes borrowing expensive | Lenders wait for repayments or liquidations |
| **USDC depeg or a Circle blacklist of a hub** | Alerts; borrow-cap freeze | — | Route is a fixed rate; a blacklisted hub's USDC is frozen |
| **Arbitrum sequencer outage** | Keeper waits after a restart (KEEP-17) | — | Liquidations resume on the first push |
| **Bug in Euler, Safe or the v1 contracts** | Audits by their authors; caps | R1, R2 | Outside Poppie's control |

### Levers to restrict capital

| Lever | Who holds it | Speed | Stops | Leaves working | Enforced by |
| --- | --- | --- | --- | --- | --- |
| Escrow supply cap down to current supply | Emergency key, or `MS_OPS` | Seconds (key), minutes to hours (Safe) | New collateral in one name | Withdraw, liquidation | **[Euler]** |
| Hub borrow cap down to current borrows | Emergency key, or `MS_OPS` | Same | All new borrowing in one hub | Repay, liquidation | **[Euler]** |
| Borrow LTV lowered for a name | Emergency key, or `MS_OPS` | Same | Borrowing power against that name; at 0, every indebted account using it freezes | Repay, liquidation | **[Euler]** |
| Borrow-cap headroom (cap = borrows + headroom, raised daily) | Cap steward key, within a bounded factor | Daily | Bursts larger than the headroom | Everything | **[Euler]** `CapRiskSteward` |
| Pause borrows and flash loans on a hub, renewable up to `maxPauseDuration` | Guardian on the P1 hub guard (D15; only the admin unpauses) | Seconds | Borrowing and flash loans | Repay, liquidation, deposits | **[P1]** (baseline without P1: Euler's `HookTargetGuardian`, fixed time with a cooldown) |
| Hourly borrow limit per hub | `MS_OPS`, via P1 `setHub` | Always on | Borrow bursts above the limit within a window | Everything else | **[P1]** |
| Disable all operations on a vault | Emergency key (hook role), or `MS_OPS` | Seconds (key) | Everything, including repay and liquidation | Nothing | **[Euler]**; catastrophe only |
| `pauseAssets` | Oracle admin (plain Safe, D13) or the keeper key (KMS, D14) | Seconds (keeper key) or as fast as the Oracle Safe signs | Pricing of a name; wipes its price | — | **[v1]** |
| Liquidation-LTV cut with a ramp | `MS_OPS` | Hours | Winds a name down | — | **[Euler]** |
| Earn allocation to a hub to 0 | `MS_OPS` (curator) | Minutes to hours | New lender USDC into a hub | Existing deposits | **[Euler]** |
| Stop listing an issuer; delist | `MS_OPS` | Hours to days | New exposure | — | **[Policy]** |

The emergency key holds Euler's emergency roles on `GovernorAccessControlEmergency`: it can only lower caps, lower borrow LTVs (liquidation LTV untouched), or disable a vault. It cannot raise anything (D12).

### What this design cannot do

*Baseline without P1. At launch P1 closes "Limit borrowing per hour" below and enforces screening on `borrow` (D19, amended).*

Poppie writes no contracts. That leaves three kinds of gap. `docs/Overview.md`, "What peripheral contracts actually add", maps each to a contract.

**No zero-contract answer** (a peripheral contract solves it):

- **Limit borrowing per hour.** The only rate limit is borrow-cap headroom, which costs daily cap raises and "cap reached" errors on busy days (P1);
- **An oracle admin that is both fast and bounded.** The Oracle Safe either sets any price instantly, or every admin action waits for a timelock, including gap corrections beyond the breaker and re-seeds, which the keeper can't push in one step (P3);
- **Freeze one account's funds**, for a court order or a regulator (optional P2; legal decision, POP-55);
- **Cap one account's debt** (P1's cap is easy to dodge with several accounts).

**Enforced off-chain only, for callers who skip Poppie's app and SDK:**

- **Sanctions** on direct hub deposits and borrows. Issuer tokens and USDC already block listed addresses on-chain;
- **The origination fee.** The SDK charges it; direct callers don't pay;
- **Issuer pause windows** the issuer doesn't enforce on-chain. Where the issuer pauses its token, direct calls revert anyway.

**Hardening left out at launch** (Overview, "Triage rubric"; each is graded by the worst a compromised key can do without it):

- **Keeper pauses** (Medium, denial of service). A keeper Safe with push-only Zodiac Roles would stop a stolen key pausing prices. Not planned: the keeper key lives in Google Cloud KMS (D14), and recovery is `setKeeper` plus `adminSetPrice`;
- **Route overwrites** (High, theft). A router timelock would delay them. Not at launch: `MS_OPS` governs the router directly, with alerts on every change (D12).

No design can **seize or return** funds.

### What not writing contracts saves

*Baseline only. At launch P1 adds audit scope (~297 nLOC, POP-100), sits in the borrow path, and adds a guardian key.*

- **No new audit scope.** The only Poppie code on-chain is the audited oracle and adapter. Euler's governor, steward and guardian are Euler-written (audit coverage at our pin: POP-50).
- **No new liveness risk.** No Poppie hook sits in the borrow or deposit path, so a Poppie bug can't block borrowing, deposits or withdrawals.
- **Simpler integration.** Integrators call EVK directly; no batch is required for a borrow.
- **Less gas** per borrow and deposit, and per push.
- **Fewer keys and parameters** to secure and tune.
- **Faster to launch**, and nothing to upgrade or migrate later.

### Risk metrics

Both designs track the same metrics; the last two columns show what enforces each.

| # | Metric | Formula | Target | Zero-contract enforcement | Peripheral enforcement |
| --- | --- | --- | --- | --- | --- |
| R1 | Unbacked-collateral loss, per issuer | Σ over the issuer's names of (escrow supply cap × price × highest borrow LTV), capped at the borrowable cash of the hubs that list them | ≤ L_issuer | Supply caps **[Policy]** | Same |
| R2 | Loss before Poppie can respond | Σ over hubs of the USDC that can be borrowed before a response lands: (borrow cap − current borrows) in the zero-contract design; (⌈response time ÷ window⌉ + 1) × the hourly borrow limit in the peripheral design (the +1: a fixed window allows up to twice the limit across a window boundary, A13) | ≤ L_event | Borrow-cap headroom, kept tight and raised daily by Euler's `CapRiskSteward` | Hourly borrow limit in the hub guard (P1) |
| R3 | Reserve coverage | Loss reserve ÷ max(R1 for the largest issuer, R2) | ≥ 1 | Policy and alert | Same |
| R4 | Bridged-token exposure | Value of collateral that is a bridged representation of the issuer's token | 0 at launch | Listing rule **[Policy]** | Same |
| R5 | Liquidatable debt vs exit depth | Per name and session: debt of accounts below liquidation LTV ÷ exit depth in that session | ≤ 1, alert above 0.5 | Caps sized to exit depth; alert | Same |
| R6 | Lender liquidity | Hub utilization; USDC Earn lenders can withdraw now | Utilization below the IRM kink most of the time | Interest-rate model; alert | Same |
| R7 | Account concentration | Largest single owner's share of a hub's debt (sub-accounts grouped by EVC owner) | ≤ C_account | Alert only | Optional debt cap per account in the hub guard (easy to split across addresses) |
| R8 | Time to freeze | Time from alert to a borrow freeze landing on-chain | ≤ T_freeze | Drilled; an emergency key on Euler's emergency governor makes it seconds | Guardian pause in the hub guard: seconds |
| R9 | Sanctions matches | Deposits, borrows or receivers on the Chainalysis list or Poppie's denylist | 0 | App and SDK screening; monitoring | Hook screening on borrow and deposit, plus the same |
| R10 | Oracle admin exposure | Largest price move the oracle admin can make without delay | Bounded | None: the Oracle Safe can set any price, unless its admin is a timelock, which delays every admin action (D13) | Oracle admin guard (P3): ±X% instant, larger moves delayed |

`L_issuer`, `L_event`, `C_account` and `T_freeze` are Poppie's risk appetite (see "Risk appetite"; values: POP-43), as dollars or a share of lender deposits, together with the target size of the loss reserve.

#### Worked example (illustrative)

Caps are sized to exit depth in the weakest priced session (blue chip 20%, long tail 10%). With Backed's stated sizes (up to $1M per trade on majors in market hours; about $10k on long-tail names overnight):

- **Blue chip priced only in market hours:** cap ≈ 20% × $1M = $200k of collateral; at 70% borrow LTV, about $140k of borrowing per name.
- **Long-tail name priced overnight:** cap ≈ 10% × $10k = $1k. That is too small to be worth listing, so long-tail names should be priced only in sessions where Backed quotes larger sizes. Per-session sizing: POP-70.
- **R1 for xStocks** with 20 blue chips at $200k: about $2.8M of borrowing if every xStocks token were unbacked at once.
- **R2** in the zero-contract design is the sum of borrow-cap headroom across hubs (one per issuer; one at launch). Keeping each hub's headroom at, say, $250k bounds a fast attack to $250k per issuer hub, at the cost of a daily cap raise.

**Data and alerts:**

- R1, R2, R5, R6 and R7 come from EVK lens reads plus oracle prices; compute them in the v2 monitor every run.
- R8 is measured in drills; record each drill.
- R9 comes from screening logs and the Chainalysis oracle on Arbitrum (`0x40C57923924B5c5c5455c48D93317139ADDaC8fb`, the same list xStocks tokens use).
- Alert when any metric is above 80% of its target; page above 100%.

#### Why these metrics: the Kelp/Aave case

From news coverage (April–May 2026; the court filings were not read):

- On 18 April 2026 an attacker broke KelpDAO's LayerZero bridge for rsETH and released about $292M of rsETH with nothing behind it. Reports say compromised RPC nodes were used.
- The attacker posted that rsETH on Aave as collateral and borrowed about $230M of real ETH from Aave's lenders. Up to $13B left DeFi in the following days.
- Arbitrum's Security Council froze 30,766 ETH (about $71M) held by the attacker. Arbitrum DAO voted to move it to a recovery multisig.
- On 1 May, holders of $877M in terrorism judgments against North Korea filed a restraining notice, arguing the ETH was North Korean (Lazarus) property. Aave argued the attribution is unproven and that the funds belong to the users who lost them. Around 8 May a New York federal judge let the transfer proceed, with the claim following the funds.

What it shows for Poppie:

1. **Collateral can look real and not be.** Poppie's prices come from the stock price, so an unbacked token prices like a real one. Routes: a stolen issuer minter key, an issuer upgrade, or a bridged token.
2. **The loss happens in minutes.** A Safe takes minutes to hours to sign. What bounds the loss is what was set in advance: caps and borrow headroom.
3. **Stolen funds bring legal claims.** Recovered or frozen funds can be contested in court for months.
4. **Signer compromise is the other large route.** Lazarus took $1.5B from Bybit in 2025 by deceiving its Safe signers.

### Sanctions

**On-chain today, with no Poppie code:**

- xStocks tokens and V2 wrappers check Chainalysis's on-chain list (`0x40C5…C8fb` on Arbitrum) for every sender, receiver and spender, and on wrap and unwrap. A listed address can't deposit or withdraw xStocks.
- Robinhood's registry blocks listed addresses (`BLOCKER_ROLE`).
- Circle's USDC blacklist blocks a listed address from receiving borrowed USDC or repaying. If Circle blacklisted a hub, its USDC would freeze.

**Poppie can:** screen addresses, including borrow receivers, in the app and SDK before building any transaction; geo-block the app; publish terms; monitor listed addresses' on-chain activity (R9); tighten caps or LTVs for everyone in response.

**Poppie can't:** stop a listed address that calls the contracts directly, except where the issuer token or USDC blocks it; freeze or return one account's funds; catch an attacker before they are listed (lists lag, often by days); stop a listed account being liquidated.

Legal review of this approach, and of the response to claims like the one Aave faced over the Kelp funds: POP-55.

## Thin liquidity and liquidations

*Everything in this section is **[Policy]**.*

**The risk.** Exit liquidity for tokenized stocks on Arbitrum is thin, comes almost entirely from the issuer's own inventory, and stops at weekends. Poppie runs no liquidator and has no backstop buyer. If liquidators can't or won't sell seized collateral fast enough, positions go underwater and the hub takes bad debt.

**How the design caps it:**

| Lever | Rule |
| --- | --- |
| Listing gate | List a name only if a route open to third parties exists (issuer RFQ via an aggregator such as UniswapX, CoW, 0x, 1inch Fusion or Enso, or DEX depth), with observed sell fills. Reality: the RFQ must be active for the name (public limits API), and no publicly traded partnerships, which Reality never trades (rUSO, RE-19, RE-21) |
| Supply caps | Each name's escrow cap ≤ a share of its exit depth in the **weakest session in which it is priced** (blue chip 20%, long tail 10%). For xStocks: Backed's quoted size per session. For Reality: the published per-trade RFQ limit ($96k / $48k / $24k / $12k, `script/arbitrum/reality-api-snapshot.py`) plus pool depth; per trade, not per day, so a liquidator can split a sale. Reality says the RFQ is hedge-based and absorbs repeated trades (RE-21), but the USDC comes from a payout EOA ($249k 30-day low), so a burst is bounded by that float until its refill speed is known (POP-43) |
| Sessions | Don't price a name in a session where its exit is too thin; it goes stale instead, which also pauses liquidations |
| LTV buffers | The gap between liquidation LTV and 100% must cover a weekend or overnight gap plus the discount (liquidation LTV: blue chip 75%, bands 42–58%; per name) |
| Liquidation discount | Per hub, so per issuer (D20). Large enough to pay a third party for slippage and for holding seized stock until the next quote, including over a weekend, for the hub's weakest listed name (placeholder up to 20%) |
| Concentration | Per hub, one correlated group ≤ 30% of the hub's collateral value at cap; per-stock caps across issuer hubs |
| Loss reserve | Bad debt stays on the account (`CFG_DONT_SOCIALIZE_DEBT`) and the reserve Safe repays it |
| Monitoring | Alert on positions that stay liquidatable, on exit routes disappearing, and on any bad debt (see Monitoring) |
| Response | If liquidations lag: freeze the name's supply cap, ramp its liquidation LTV down, and pause new listings from that issuer until exit improves |

## Prices and closed markets

### What the oracle enforces [v1]

| Control | Behaviour |
| --- | --- |
| Per-push circuit breaker | Per asset, 0–10000 bps against the last price. Strict `>`: a move of exactly the threshold passes |
| Cumulative deviation cap | Per asset, 1–10000 bps against an anchor that rotates to the accepted price each `anchorWindow` |
| Staleness | Reads revert after `maxPriceAge` (per-asset override, else global) |
| Pause | Keeper or admin; wipes price state; recovery needs `adminSetPrice` plus a keeper push |
| `adminSetPrice` | Any non-zero price, instantly; resets the anchor |
| Batches | One bad entry reverts the whole push. The keeper simulates the guards off-chain and drops failures, as the BSC keeper does **[Policy]** |

- One price serves both borrowing and liquidation.
- A move above the breaker, or above +100% at any setting, can only be applied by the Oracle Safe with `adminSetPrice`.
- A wrong keeper push within the bounds goes live immediately. The keeper is trusted; its blocking cross-checks are the defence **[Policy]**.

**Proposed thresholds:** blue chips: breaker 20%, cumulative cap 30%. Long tail: breaker 30% to 40%, cumulative cap 40% to 50%, by band. Calibration with gap data: POP-43.

### Keeper: an iteration of the BSC keeper

*Everything in this section is **[Policy]**.*

v2 reuses the BSC keeper and extends it. What the BSC keeper does today, from its source:

| Area | BSC keeper today | v2 |
| --- | --- | --- |
| Schedule | Push every 30 min (:15, :45); read-only monitor 5 min later; one run at a time (run lock) | Keep |
| Price | Chainlink Data Streams `midPrice` (stock price); freshest of the regular, extended and overnight feeds that is open and under 10 min old; otherwise skip and let the price go stale. Feeds fetched one at a time; schema guessed from report length | Keep. Fetch 8 feeds at a time and read the schema from the feed ID (KEEP-15). Coverage limits listings: 71 xStocks names on Arbitrum, 8 of them regular hours only (KEEP-4) |
| Multiplier | Ondo GM API (token price ÷ stock price), falling back to Ondo's on-chain SyntheticSharesOracle. The two are never compared | Read the issuer's multiplier on-chain at one pinned block, and check it against the issuer's API (see "Price sources and cross-check"). Call Backed's API only for names with a pending or changed multiplier, or no stored multiplier, since one call per name is too slow at 500 names (KEEP-6; prototyped: a normal 71-name run makes no such calls). Keep the last accepted multiplier per name between runs (KEEP-7) |
| Multiplier changes | Applied as they arrive; no corporate-action check, no limit | Apply only changes that match a known corporate action (see Corporate actions and the per-issuer rules) |
| Guards | Off-chain simulation of the breaker and cumulative cap drops failing assets; a reverting batch is retried once without the asset named in the revert, but the retry does not run for guard reverts (KEEP-22) | Keep, with the retry fixed and anchor rotation modelled. Chunk batches for 500 assets |
| Dropped assets | Logged as a warning; retried every 30 min against the same stored price; the monitor raises an error while the next price would be rejected | Page when a name is skipped on two consecutive runs during a priced session, and at once when the chain rejects it (KEEP-21). Planned skips never page and reset the count: market closed, a session no second source covers, a pending split, activation within 5 min (KEEP-12) |
| Second source | Alpha Vantage, alert-only: final price (after multiplier) vs Alpha Vantage's stock quote, 15%; missing data ignored | Blocking gate on the stock price, before the multiplier (see "Price sources and cross-check") |
| Issuer halts | Ondo status API: an active `ASSET_PAUSED` makes the keeper call `pauseAssets`, wiping the price; if the API fails, pricing continues | Never pause the oracle for an issuer pause; skip any name whose token or wrapper is paused on-chain (see "Issuer pause windows"). `pauseAssets` stays for emergencies |
| Failure handling | Three failed runs in a row trip a halt latch; pushes stop until a person clears it. One asset's multiplier fetch error fails the whole run | Keep the latch for run-level failures only: RPC, signer, no chunk landing, keeper-address mismatch, low keeper balance, unreadable keeper state. Any per-name failure skips only that name (KEEP-8) |
| Signing and RPC | KMS HSM key; reads need a majority of several RPC endpoints | Keep. Add a timeout per signature: the KMS client retries an outage for up to 60 s per call (KEEP-9; POP-77) |
| Alerting | Structured logs; any ERROR log alerts by email and Discord | Keep; add the alerts in Monitoring |
| Sequencer | — | No push while Arbitrum's sequencer is down, or within a grace period after it restarts (20 min placeholder; KEEP-17, POP-77) |

A reference implementation of this keeper is oracleSystem branch `v2` (KEEP-2 to KEEP-30: xStocks and Reality, fork scenarios, a VNet split rehearsal). It was reviewed against this section on 2026-11-16 and the differences fixed (KEEP-21). Since 2026-12-04 it also runs hosted against live test instance C with live Data Streams (POP-98). **It is internal test tooling, not the production build; the production keeper's owner, repo and design are undecided (POP-77).** This section specifies what any production keeper must do.

### Price sources and cross-check

*Everything in this section is **[Policy]**.*

**BSC today:**
- The keeper compares the final price with Alpha Vantage's stock quote and logs an error above 15%.
- It never blocks a push, and it skips any asset with no Alpha Vantage quote.
- It reads a `price` field that Alpha Vantage's bulk endpoint doesn't appear to return (the endpoint returns `close` and `extended_hours_quote`), so it may compare nothing (KEEP-3).
- Because the comparison is made after the multiplier, a multiplier error (such as a halving) does trigger the alert. But every legitimate multiplier also counts as deviation, so the threshold must stay wide.

**v2 rule (D11):**
- **Primary:** Chainlink Data Streams stock price × the issuer multiplier read on-chain at the push block.
- **Stock price gate (blocking):**
  - Compare the Data Streams stock price with an independent quote of the same stock, before applying the multiplier.
  - Above the tolerance: skip that asset and alert. Never push the second source's price.
  - The second-source quote must carry a timestamp and be fresh; a stale quote counts as no data.
- **Multiplier gate (blocking):**
  - The on-chain multiplier must match the issuer's published value (Backed's multiplier endpoint, Robinhood's `/corporate-actions`), within rounding.
  - Any change must match a known corporate action (Corporate actions, item 3).
  - On a mismatch: skip and alert.
- **Tolerance:** per session, tighter in regular hours than in extended and overnight sessions. Comparing stock to stock, without the multiplier, lets it be far tighter than BSC's 15%. Calibrate it from shadow recordings of the chosen vendors, and a replay of Data Streams against them, before launch; BSC's Alpha Vantage history may be empty (KEEP-3). First research data (Yahoo vs Nasdaq, KEEP-18): 99% of pairs agree within 0.17% in regular hours but only within 1.4% in extended hours, worst case 6.6%. So regular hours can be tight (about 2%), while extended-hours tolerances should depend on the name's liquidity. The prototype uses 2% and 3% as placeholders (calibration: POP-84). Neither source quotes overnight.
- **No second-source data:**
  - The gate fails closed: no fresh, agreeing quote means no push for that name, and the price goes stale after `maxPriceAge`.
  - So the keeper prices a name only in sessions a configured second source covers. Alpha Vantage covers 04:00–20:00 ET, so **overnight is not priced** until a source that covers it is added. An uncovered session is a planned skip: the name goes stale and nothing pages.
- **Outages:** use two second sources (the BSC keeper already has code for Polygon as well as Alpha Vantage). Push if at least one fresh source agrees and none disagrees. Page when every second source is unavailable during a priced session; at `maxPriceAge` 1 h, every name goes stale within the hour.
- **Split days:** no exception. If one source switches to split-adjusted prices before the other, the gate blocks and alerts, and the name goes stale briefly. Both sources usually switch together at the ex-date open, so the stock price gate passes. Only the multiplier gate can then catch the gap: the keeper skips a name while Backed shows a pending `Split` or `ReverseSplit` (fork-tested, KEEP-10).

**What each gate catches:**
- **Stock price gate:** a wrong or stale feed, a decoding error (BSC once read a timestamp as NFLX's price; the on-chain breaker caught it), wrong symbol mappings, and decimals errors inside the breaker bounds.
- **Multiplier gate:** issuer multiplier errors such as HONx, rHON and SOXX applied a day early (XS-13, RE-4, RH-6).
- **Neither:** an error shared by both stock sources, or an issuer error that the issuer's API also reports.

**Vendors:** not yet chosen (POP-84).

**Primary coverage (KEEP-4):** Chainlink's Arbitrum catalog has at least one Data Streams feed for 71 of the 1,195 xStocks names with a USD underlying: 63 with a v11 regular-hours feed (61 of them in all three sessions), and 8 with only a v8 feed, priced in regular hours only. So Data Streams alone cannot reach phase 1's ~100 names. Pyth covers 771 of these names (Hermes now needs an API key). 293 more names have EUR, GBP or HKD underlyings and would also need FX. Phase 1 scope: POP-70; coverage vendors: POP-84.

### Closed markets

**Rule:** the keeper pushes whenever a reliable market price exists and passes the cross-checks, including the 24/5 overnight session if both the primary and a second source cover it. Otherwise it stops, and the price goes stale after `maxPriceAge`. That covers weekends, holidays and halts.

While a name is stale, for any account holding it as collateral:

| Operation | Result |
| --- | --- |
| Borrow | Reverts |
| Withdraw | Reverts if the account has debt (EVK verification: POP-33) |
| Liquidation | Reverts |
| Repay | Works |
| Add other collateral | Works |
| Deposits of that name | Work, but give no borrowing power until the price is fresh |

**Resume:** the first push within the breaker resumes the name, with no admin step. A gap beyond the breaker needs `adminSetPrice` from the Oracle Safe.

Size LTV buffers for weekend gaps, and size caps so third-party liquidators can absorb the Monday open. Liquidation discounts must also cover a liquidator holding seized stock until Backed quotes again; Backed gives no executable quotes at weekends.

### Corporate actions

*Everything in this section is **[Policy]**.*

1. **Before the event:** drive this from market data (company announcements and ex-dates), not from the issuer's multiplier schedule: Backed's notice can be 15 minutes, too short for a Safe. Freeze the name's escrow supply cap. Cut its borrow LTV only if needed: a cut freezes every indebted account that relies on that name (see "Pauses").
2. **Breaker:** while a split of ratio r is pending, keep that name's breaker below the move a mis-push would cause, 1 − 1/r. For example, below 33% for a 3:2 split.
3. **Multiplier changes:** for any xStocks or Robinhood multiplier change, whether a split or a reinvested dividend (for Robinhood, read `newUIMultiplier()` and `effectiveAt()`, and see `docs/issuerResearch/Robinhood.md` for its keeper rules):
   - read the activation time on-chain (`newMultiplierActivationTime`, `newMultiplier`); it varies, e.g. 23:55 and 13:45 UTC on SPYx. Poll these rather than rely on `multiplierUpdates` or events: 87% of xStocks tokens on Arbitrum run an older implementation with no history and no `MultiplierScheduled` events (KEEP-5). For xStocks, fetch Backed's multiplier endpoint for the `reason` whenever a change is pending; notice can be as short as 15 minutes, so this is automated in the keeper;
   - react to replaced schedules (a pending value or time that changes, or `MultiplierScheduleOverridden` on the newer implementation);
   - **splits:** don't push while a split is pending on-chain (from scheduling to activation), so the name goes stale briefly rather than mispriced. Skip any name whose activation falls within 5 minutes of the read block (KEEP-12);
   - **reinvested dividends:** accept the dip of about the dividend size until activation; it undervalues collateral and stays below the breaker. Calendar entries must give the ratio net of withholding; the keeper matches the ratio it is given (AAPLx's 2026-11-12 step matched AAPL's dividend net of 30% US withholding, KEEP-19). Backed activates them overnight (01:30 UTC in that case), so the calendar entry must exist before the overnight session;
   - **spin-offs (xStocks):** so far Backed has folded the spin-off's value into the parent's multiplier (CMCSAx +4.7% after the Versant spin-off, XS-11); no second token was delivered. Accept a rise of about the spin-off's value on or after the distribution date;
   - reject any multiplier change that doesn't match a known corporate action (alert, don't push). For xStocks, that includes any `Administrative` reason and any on-chain schedule with no API entry. A HONx-style halving (−50%) would pass a 5000 bps breaker, as used on BSC, though not this plan's proposed 20% blue-chip breaker (XS-13). Backed's API reported the same values, so only the corporate-action calendar catches this (KEEP-11);
   - **the calendar:** a market-data source of splits, dividends and spin-offs, with ex-dates and ratios, plus a reviewed file for manual approvals. Every reinvested dividend changes the multiplier, so without a feed each one stops pricing until someone adds it. Vendor: POP-84 (KEEP-14).
   - **Reality** (if listed; D10), where the multiplier carries splits only and changes the moment Reality's Safe executes a registry action, with no on-chain schedule (RE-1, RE-2):
     - price before the effective time as usual. The multiplier and the equity quote are read at one block and agree, and the pushed price per raw token stays correct when the split executes;
     - hold the name (`split_pending`) from the effective time until executed, and after execution until the equity source quotes the post-split side (`split_regime_pending`). Never compute a price through the gap; pages only if still held 2 h after the ex-date open (KEEP-24);
     - accept a step only if exactly one executed registry action and one unused calendar split explain it; anything else pages (rHON, KEEP-25). Check steps only, never the multiplier's level: Reality's multiplier need not equal the cumulative split factor (rHON 0.25 vs HON 0.5, KEEP-30). Before listing a name, run the open-action sweep; an open action that repeats an executed ratio would apply the step twice if executed (RE-19). Beacon upgrades, registry replacement and `rebaseIndex ≠ 1e18` halt the names (KEEP-26);
     - dividends (cash in USDT0, stock in rTokens) never touch the multiplier: the ex-date drop is an ordinary price move through the gates and breaker, and it never recovers. Size LTV buffers above the largest expected dividend, warn ahead when one exceeds the breaker (KEEP-27), and disable `skim` on Reality escrows (`setHookConfig(address(0), OP_SKIM)`), so a dividend paid to the escrow address can't be taken;
4. **Large moves:** reverse splits, or gaps beyond the breaker, go through a pre-built `adminSetPrice` batch.
5. **Mergers, delistings and token migrations** (and any spin-off not handled through the multiplier): Backed handles these case by case and says users are made whole, with notice that depends on when Backed learns of the event. No mechanism or minimum notice is committed. On-chain, no merger or delisting with outside holders has completed yet; when Backed drops a token, the old contract stays live and nothing is burned or converted (XS-12). Kenvue (KVUEx, being acquired by Kimberly-Clark) is the first pending case: the API already shows it as redemption-only and halted. **Payouts do not reach V2 wrapper holders:** Backed requires holders to unwrap, and offers a way to sell the token (Atomic RFQ through protocols, or other ways). Poppie's escrows hold wrapper shares, so every position in the name must be closed or liquidated, and the wrapper redeemed, before the event. Robinhood's API lists these event types but marks none active, and their payout to contract holders is undocumented. So, for any such event, from either issuer, announced or detected from market data:
   - treat the name as a wind-down: freeze its escrow supply cap and ramp its liquidation LTV down, early enough that positions are closed or liquidated before Backed's unwrap deadline;
   - don't wait for notice from Backed. Early signals: a deal announcement in market data; the name losing `Issuance` from `allowedOperations`, or `isTradingHalted`, in Backed's API (KVUEx, QRVOx and WBDx showed these before their events).
6. **Reopen:** restore caps and LTVs only once both the multiplier or balance and the price reflect the action.

## Flash loans and fees

Flash loans of hub USDC are off at launch: P1 holds the hub's flash-loan hook and starts with `flashMode` off (D19, amended). `MS_OPS` can turn them on with `setHub` so third-party liquidators need no capital where the exit is atomic (a DEX pool, or an RFQ fill in the transaction).

- **Origination fee (SDK only at launch, D16):** P1's fee module is deployed at 0 bps, so at launch the fee is charged only as below; `MS_OPS` can enforce it on every borrow later with `setHub`. Poppie's app and SDK add a second borrow in the same EVC batch, `hub.borrow(fee, feeReceiver)`, next to the user's `hub.borrow(amount, receiver)`. The fee becomes part of the user's debt, so a first-time borrower needs no USDC up front, and no Poppie contract holds funds. Nothing enforces it: direct callers, other front ends and aggregators pay no fee. Plan revenue on the interest fee and rate floor; treat the origination fee as extra.

## Issuer pause windows

Issuers pause assets on-chain for scheduled operations. Example: Ondo pauses with reason `ASSET_PAUSED` for 20 minutes (00:52–01:12 UTC, weekdays) to apply its daily dividend share-multiplier update. xStocks publishes no pause schedule; its multipliers activate without a pause.

- **App and SDK [Policy]:** where an issuer publishes windows, the back end loads them and the app disables deposit and withdraw for that name during a window plus a few minutes' buffer, with a banner; the SDK throws a typed error. Borrow, repay and liquidation are unaffected.
- **On-chain:** the issuer's own pause enforces the freeze, since token transfers revert. Poppie does not block direct contract calls.
- **Pricing:** the keeper reads each token's and wrapper's pause flag at the pinned block and skips any paused name. It applies the issuer's new multiplier from its activation time. Daily dividend changes are far below the breaker.
- **No oracle pause:** unlike the BSC keeper, which calls `pauseAssets` when Ondo reports `ASSET_PAUSED`, the v2 keeper never pauses the oracle for an issuer pause: a pause wipes the price and needs the Oracle Safe to re-seed it (PAUSE-1).
- **Notify:** an issuer pause skips the name and pages on the second consecutive run (about 30 minutes), whether scheduled or not, because the keeper has no schedule input. Ondo's 20-minute window would therefore not page; a longer scheduled window would. A schedule-aware keeper that only logs pauses inside a known window is needed once an issuer with longer published windows is listed (POP-77).

## Contracts Poppie deploys on Arbitrum

One Poppie-written contract is deployed at launch: the P1 hub guard (D19 amended 2026-12-10; audit gate POP-100). The oracle and adapter are the existing audited v1 contracts. Euler's governance contracts are used as published at the `evk-periphery` pin (audit coverage at that pin: POP-50). The zero-contract baseline (no P1) is the fallback if P1's audit is not ready.

| Contract | Code | Count | Controlled by |
| --- | --- | --- | --- |
| `PoppieEulerOracle` | Existing, audited | 1 | `admin`: Oracle Safe. `keeper`: keeper key |
| `PoppieEulerAdapter` | Existing, audited | 1 | `admin`: `MS_OPS` |
| USDC/USD fixed-rate oracle | Euler `FixedRateOracle` | 1 | Immutable |
| EulerRouter | Euler | 1 | Governor: `MS_OPS` (no timelock at launch, D12) |
| Kink IRMs | Euler IRM factory | 1 per hub (1 at launch) | Set by `MS_OPS` |
| Hubs (borrow vaults) | EVK | 1 per issuer (D20); 1 at launch: Reality | `governorAdmin`: Euler's emergency governor (D12); roles held by `MS_OPS` |
| Escrow vaults | EVK factory, escrow config | 1 per asset | `governorAdmin`: Euler's emergency governor (D12) |
| Fallback wrappers | Unmodified OZ `ERC4626` | Only where no issuer wrapper exists | Immutable |
| Euler Earn vaults | Euler Earn `b2fd6e6` | 0 or 1 at launch (product decision, POP-43); allocates across issuer hubs later | Owner and curator: `MS_OPS` |
| Emergency governor | Euler `GovernorAccessControlEmergency` (D12) | 1, as `governorAdmin` of every vault | Roles: `MS_OPS` (or its timelock), emergency key |
| Cap steward | Euler `CapRiskSteward` | 1 | Cap steward key, within its factor |
| Timelocks (not at launch; hardening, D12) | OZ `TimelockController`, via Euler's factory | 0 | Proposer: `MS_OPS` |
| Oracle timelock (not at launch; hardening, D13) | OZ `TimelockController` | 0 | — |
| Hub guard (D15, D19 amended) | Poppie P1 `HubGuard` (audit: POP-100) | 1, hook target of every hub | Admin: `MS_OPS`; guardian key; denylister |
| Keeper key (D14) | Google Cloud KMS key | 1 | Used only by the keeper service; IAM limited to it. No keeper Safe or Zodiac Roles |
| Oracle Safe, `MS_OPS`, reserve Safe | Safe | 3 | Their signers |

Euler core contracts (EVC, factories, lenses, `ProtocolConfig`) are used at Euler's Arbitrum addresses. The oracle and adapter are compiled with their original settings (solc 0.8.24, `shanghai`) and verified byte-for-byte.

## Governance

Governance has three layers:

1. **Poppie contracts:** three address slots on the oracle and adapter, plus P1's roles (admin `MS_OPS`, `GUARDIAN_ROLE`, `DENYLISTER_ROLE`; see `peripheralContracts/Design.md`).
2. **Stock Euler contracts:** each vault's governor is Euler's `GovernorAccessControlEmergency` (decided, D12), which splits `MS_OPS`'s powers from tighten-only emergency roles and a bounded cap steward.
3. **Back-end keys:** the keeper, plus keys that can only tighten or raise caps within bounds.

### 1. Poppie contracts: three address slots [v1]

The oracle and adapter have no role system. Each slot holds one address, which may be a key or a contract, and that address has every power of the slot.

| Slot | Contract | Functions | Changed by | Holder |
| --- | --- | --- | --- | --- |
| `admin` | Oracle | `configureAssets`, `setAssetThresholds`, `adminSetPrice`, `setMaxPriceAge`, `setAssetMaxPriceAge`, `setAnchorWindow`, `setKeeper`, `pauseAssets`, `transferAdmin` | `transferAdmin`, then `acceptAdmin` | **Oracle Safe** (D13: a plain Safe, as on BSC; no timelock at launch). Kept separate from `MS_OPS` so a compromise of one does not give the other's powers |
| `keeper` | Oracle | `keeperPushPrices`, `pauseAssets` | `setKeeper` from the oracle admin (instant) | **Keeper key** in Google Cloud KMS, used only by the keeper (D14) |
| `admin` | Adapter | `registerBase`, `unregisterBase`, `transferAdmin` | `transferAdmin`, then `acceptAdmin` | **`MS_OPS`**, as part of listing |

**One oracle instance.** One oracle and one adapter handle 500 assets: a 500-asset push measured 3.55M gas (A7). The trade-off is blast radius: one admin and one keeper cover every name.

**The Oracle Safe is the largest unbounded trust point.** As a Safe it can, instantly and without bounds, write any price, widen thresholds, disable staleness and replace the keeper. With no new contracts there are only two settings (D13):

| Option | Bound | Cost |
| --- | --- | --- |
| A. Safe | None. Hardware wallets, independent calldata checks, alerts on every admin event | — |
| B. Timelock (proposer: Oracle Safe; canceller: a second Safe) | Nothing lands before the delay; any call can be cancelled | Every `adminSetPrice`, including gaps beyond the breaker and re-seeds after a pause, waits for the delay; those names stay stale longer. Emergency `pauseAssets` needs an instant holder: the keeper key (D14) or a separate on-call key |

**Decided for launch: option A (D13, 2026-12-01).** The timelock only bounds a compromised Oracle Safe (hardening, High) and makes every gap fix wait. BSC runs a plain 2-of-3 Safe with no timelock. Compromise is mitigated off-chain: signer hygiene, decoded and simulated review, alerts on every admin call. The one argument that could make a timelock a capability is a public, on-chain notice period for depositors and integrators, which off-chain code can't give; revisit if a partner (for example Euler's listing perspectives) requires it. P3 (peripheral design) stays an option for fast and bounded fixes.

### 2. Stock Euler governance

**Decided (D12):** every hub's and escrow's `governorAdmin` is Euler's `GovernorAccessControlEmergency` (`evk-periphery` `96b83f8`) rather than `MS_OPS` directly. It forwards governance calls by per-function role:

| Role | Holder | Allows |
| --- | --- | --- |
| Every governance function (setLTV, setCaps, setHookConfig, IRM, fees, flags, governor) | `MS_OPS`; or, through Euler's factory, a "wildcard" timelock proposed by `MS_OPS` (delay ≥ 1 day) | Everything, as today |
| `CAPS_EMERGENCY_ROLE` | Emergency key | Lower supply or borrow caps only, instantly |
| `LTV_EMERGENCY_ROLE` | Emergency key | Lower a borrow LTV only, instantly; liquidation LTV and its ramp untouched |
| `HOOK_EMERGENCY_ROLE` | Emergency key | Disable all operations on a vault, instantly (catastrophe only; blocks repay and liquidation) |
| `setCaps` | Euler's `CapRiskSteward`, driven by the cap steward key | Raise or lower caps within a factor that recharges over time (`MAX_ADJUST_FACTOR`, `CHARGE_INTERVAL`); set IRMs only from Euler's IRM factory |
| Admin of the governor itself | `MS_OPS`, or Euler's factory's admin timelock (delay ≥ the wildcard delay) | Grant and revoke roles |

Two settings for `MS_OPS`'s own calls (D12). **Launch: instant.** The timelock is hardening (High): it only bounds a compromised `MS_OPS`. The emergency roles and the cap steward stay, since they make tightening and cap raises faster (speed):

| Setting | Effect |
| --- | --- |
| **Instant** (governor deployed directly; `MS_OPS` holds the roles) | Listings, LTV raises and fixes are instant. Gains the emergency key and the steward only |
| **Timelocked** (Euler's factory; ≥ 1 day) | Every loosening change is public for the delay and cancellable. Listings and LTV raises wait for it; tightening stays instant through the emergency roles |

| Component | How its access is set | Holder |
| --- | --- | --- |
| EVK vault (hub, escrow) | `setGovernorAdmin` | Euler's emergency governor (D12) |
| EulerRouter | `transferGovernance` | `MS_OPS` (no timelock at launch, D12). A router timelock is hardening against a compromised `MS_OPS`; if added later, listings are queued ahead |
| Euler Earn | `transferOwnership`, `setCurator`, `setIsAllocator` | Owner and curator: `MS_OPS`. The curator can also allocate |
| Safe | Owners and threshold | As listed above |

Whoever holds the governance roles holds every setting of every hub and escrow. Verified from source at EVK `422bf24`:

- **LTVs:** any LTV within Euler's rules. It can also cut a liquidation LTV with no ramp, which liquidates accounts at once.
- **Caps:** any cap. A raw cap of 0 means unlimited in EVK, so "closed" means the lowest finite cap.
- **Hook config:** it can disable **all** operations on a vault, including repay and liquidation, and undo that with the same call. It can also install an arbitrary hook contract. Each vault has one hook slot.
- **Also:** interest rate models, interest fee, config flags, fee receiver, liquidation discount, and the vault's governor.
- **Router and adapter:** it can add, overwrite or delete any route, and register or remove any base.

A deployment script makes every assignment, and a check script reads them all back and diffs them against this section, before launch and after every change.

### 3. Back-end keys

| Key | On-chain power | Bounded by |
| --- | --- | --- |
| Keeper key(s) | Oracle `keeper` slot: push prices; pause assets only with a bare key | Breaker, cumulative cap and staleness **[v1]**. D14: one KMS key with IAM limited to the keeper service; no keeper Safe or Roles module, so the key can also `pauseAssets` |
| Emergency key | Lower caps, lower borrow LTVs, disable a vault | Euler's emergency roles: tighten only **[Euler]** |
| Cap steward key | Raise or lower caps within the steward's factor; set factory IRMs | `CapRiskSteward` **[Euler]** |
| Guardian key (D15) | Pause borrow and flash loans on a hub; extend a pause | P1: each pause at most `maxPauseDuration`, renewable, no cooldown; only the admin (`MS_OPS`) unpauses **[P1]** |
| Denylister key (P1) | Add or remove addresses on P1's borrow denylist | P1 `DENYLISTER_ROLE`; screening is out of scope at launch (POP-55), so this key may stay unassigned **[P1]** |
| Deployer key | None after deployment: creates escrows and makes seed deposits, then renounces everything | — |

The risk engine proposes; the cap steward key executes bounded cap raises, and `MS_OPS` signs everything else after decoded, simulated review **[Policy]**. The emergency and guardian keys are held by on-call staff and by the monitoring system, which can freeze automatically on a page-level alert.

### Pauses

| Need | Mechanism | Who | Instant | Side effects |
| --- | --- | --- | --- | --- |
| Stop new deposits of a name | Escrow supply cap set to current supply | Emergency key or `MS_OPS` | Yes (key) | Withdrawals and liquidations unaffected (EVK verification: POP-33) |
| Stop new borrowing against a name | Borrow LTV lowered (to 0 if needed) in its issuer's hub | Emergency key or `MS_OPS` | Yes (key) | At 0, every indebted account relying on that name freezes (no borrow, no withdraw) until it repays or adds collateral |
| Stop new borrowing in a hub | Hub borrow cap to current borrows; or the P1 guardian pause (D15) | Emergency key, guardian or `MS_OPS` | Yes | `AmountCap` rounding: POP-14. The guardian pause expires after at most `maxPauseDuration` unless renewed |
| Stop pricing a name (e.g. a wrong price or wrong base decimals) | Oracle `pauseAssets` | Oracle admin or keeper (emergencies only) | Yes | Accounts holding it freeze; recovery needs `adminSetPrice` + push |
| Fix a wrong route or base | Router `govSetConfig`, adapter `unregisterBase` | `MS_OPS` | Yes, unless timelocked | The name is unpriced, so accounts holding it freeze until it is re-routed |
| Block a name during issuer pause windows | App and SDK block deposit and withdraw | Back end | Scheduled | Direct contract calls are not blocked; the issuer's own pause enforces on-chain |
| Stop everything on a vault | Hook config: disable all operations | Emergency key or `MS_OPS` | Yes | Blocks repay and liquidation while active; undone by `MS_OPS`. Catastrophe only. On a hub it also **replaces P1 in the hook slot**; undoing it must re-install P1 with its ops (`setHookConfig(P1, ops)`), and the config check must confirm it |

Pauses other than the guardian's have no on-chain time limit; they last until reversed.

### If an address is compromised

- **Keeper key:**
  - can move each price by up to the breaker per push and the cumulative cap per window;
  - as a bare key, can pause **every** asset, wiping all prices and freezing the market. The key lives in Google Cloud KMS, used only by the keeper (D14); a stolen key is replaced with `setKeeper` and prices re-seeded with `adminSetPrice`;
  - is revoked with `setKeeper` from the oracle admin (D14: no keeper Safe; runbook `docs/pq/RotationRunbook.md` step 4a);
  - recovery from a full wipe is about 12M gas of `adminSetPrice` calls. Keep the batch pre-built and rehearsed.
- **Oracle Safe signers:** can set any price instantly (D13: a plain Safe, no timelock at launch).
- **`MS_OPS` signers:** can do anything to the hubs, escrows, router, adapter and Earn: change any LTV or cap, liquidate accounts by cutting liquidation LTVs, repoint any price route, install a hook that blocks withdrawals, or change rates and fees. Instantly, or after the timelock delay if D12 is timelocked.
- **Emergency key:** can freeze caps, lower borrow LTVs or disable vaults. That is a denial of service, not a theft; `MS_OPS` revokes the role and restores settings.
- **Cap steward key:** can raise caps by the steward's factor per charge interval. Bounded; `MS_OPS` revokes it.
- **Guardian key:** can keep borrowing and flash loans paused indefinitely by renewing (P1 has no cooldown); a denial of service, not a theft. `MS_OPS` unpauses and revokes the role.

### Risk limits and what enforces them

| Limit | Enforced by |
| --- | --- |
| LTV ceilings per class and band | **[Policy]** |
| LTV raises: ≤ 3 pts per change, once per asset per week | **[Policy]** |
| Liquidation-LTV cuts: ≤ 5 pts per call, ramp ≥ 72h | **[Policy]** |
| Cap ceilings from exit depth | **[Policy]** |
| Borrow-cap headroom above current borrows (R2) | **[Policy]**, kept by the cap steward key |
| Cap raises by the back end: bounded factor per interval | **[Euler]** `CapRiskSteward` |
| Emergency changes can only tighten | **[Euler]** `GovernorAccessControlEmergency` |
| Borrow LTV ≤ liquidation LTV | **[Euler]** |
| All other hub, escrow, router, adapter and Earn changes need `MS_OPS`'s threshold (and the timelock, if D12 is timelocked) | **[Safe]** / **[Euler]** |
| Escrows cannot be borrowed from | **[Euler]**: escrows have no oracle |

## Risk automation

The engine watches exit liquidity, volatility, earnings and corporate actions, market sessions, hub concentration, the USDC peg and the risk metrics (R1–R10). It proposes changes to `MS_OPS`. It may itself drive the cap steward key (bounded cap changes, including the daily borrow-cap headroom raise) and, on a page-level alert, the emergency key (tighten only).

| When | What it proposes |
| --- | --- |
| On a breach | Tightening |
| Daily | Target updates; borrow-cap headroom raise through the cap steward; other raises to `MS_OPS` |
| Before earnings or a corporate action | Supply-cap freeze; borrow-LTV cut if needed |

## Listing

1. The engine assigns the name a class, band and hub, after the issuer checks.
2. A deployer key creates the escrow vault from Euler's factory, makes the seed deposit and hands governance to Euler's emergency governor (D12).
3. The Oracle Safe calls `configureAssets` and `adminSetPrice`. From then on the keeper pushes the asset, so its price is fresh when the route goes live. `registerBase` needs the asset configured, not a live price.
4. An `MS_OPS` batch:
   - registers the base on the adapter;
   - adds the route and the escrow's resolved-vault entry;
   - sets launch LTVs at half the class ceiling;
   - sets finite launch caps.
5. `MS_OPS` steps it up over time **[Policy]**.

Before each batch, a config-check script verifies:

- routes point to the Poppie adapter;
- wrappers are never resolved vaults;
- escrows come from Euler's factory;
- caps are finite;
- the name's issuer pause schedule, if the issuer publishes one, is loaded and served to the app and SDK.

There is no on-chain notice period unless D12 is timelocked, in which case each listing waits for the delay. The config-check script and decoded, simulated review of every batch are the protection **[Policy]**.

## Monitoring

The alert catalogue (event, source, severity, threshold, automated response) is `docs/production/Monitor.md`; this section lists what must be watched.

- **Prices:**
  - stale prices during market hours (a keeper outage);
  - a name rejected on-chain (dropped from a reverted batch), at once;
  - stock-price or multiplier gate failures, and every second source being unavailable during a priced session (D11);
  - a name skipped twice in a row in a priced session for any unplanned reason, including the off-chain guard check. Planned skips (market closed, a session no second source covers, pending split, activation within 5 min) only log (KEEP-12);
  - multipliers accepted without keeper state (first run, or state lost), once per run (KEEP-7);
  - every `AdminPriceForced`.
- **Risk metrics:** R1–R10 above 80% of target (alert) or 100% (page), every run (see "Risk metrics").
- **Oracle admin:** any threshold, staleness, window or keeper change; any queued call (if D13 is a timelock).
- **Sanctions:** deposits, borrows or receivers on the Chainalysis list (R9).
- **Governance keys:** every emergency-role, cap-steward and guardian action; any role grant or revocation on the emergency governor; any queued timelock call.
- **Routes and governance:** any route, adapter base, hook, rate-model, fee or governor change; any route not pointing to the Poppie adapter; any resolved-vault entry for a wrapper.
- **Exposure:** hub exposure-rule breaches; every cap or LTV raise.
- **Liquidations:** any account liquidatable for longer than N minutes during a priced session (third parties aren't acting); the debt of liquidatable accounts against each name's exit depth.
- **Bad debt:** any account with debt and no collateral.
- **Issuers:**
  - freezes or blacklisting of Poppie's wrapper or escrow addresses;
  - proxy upgrades of issuer tokens and wrappers (xStocks: `Upgraded` on the token and wrapper ProxyAdmins);
  - liquidation exit routes: `AddressDisallowed` for Enso's executor on Backed's `AtomicSwap`, `AtomicSwap` paused or upgraded, and no sell quote from Enso or 0x for a priced name during a priced session (page);
  - token or wrapper pause (`PauseModeChange`): the keeper skips the name and pages on the second run (see "Issuer pause windows");
  - for issuers that publish pause windows: a schedule that changes or cannot be fetched;
  - changes to the multiplier updater, fee parameters or sanctions list;
  - every scheduled, overridden or applied multiplier change. Backed's notice is normally about 2 hours but can be 15 minutes, so watch the chain and poll Backed's multiplier endpoint. Page on an `Administrative` reason, an on-chain schedule with no API entry, or a change of more than 10% with no matching split or spin-off. Poll on-chain schedules (`newMultiplierActivationTime`), because 87% of tokens emit no schedule events (KEEP-5);
  - Arbitrum's current or pending multiplier differing from Ethereum's for the same name (page if over 1%);
  - a listed name losing `Issuance` from `allowedOperations`, or being marked `isTradingHalted`, in Backed's API (wind-down signal);
  - Robinhood: every `UIMultiplierUpdated`; any change with no matching `/corporate-actions` entry (page); `oraclePaused` set outside a known corporate action; any burn from a Poppie escrow (page); registry role changes, `Upgraded`, registry pause and blocklist entries for Poppie addresses;
  - wrapper `convertToAssets(1e18)` differing from the token's `getCurrentMultiplier()`; the keeper also skips that name and pages.
- **Earn:** any configuration change (caps, queues, curator, timelock).
- **USDC:** peg moves above 2%, since the USDC/USD route is a fixed rate.
- **Arbitrum sequencer:** downtime (the keeper logs it at ERROR). After a restart the keeper waits 20 minutes before pushing, so users can act before liquidations resume.

## Audits

| Track | Scope |
| --- | --- |
| Deployment and configuration | The grant scripts and check script; Safe thresholds; roles on Euler's emergency governor and cap steward; byte-for-byte verification of the oracle and adapter |
| P1 hub guard | ~297 nLOC plus its EVK hook integration; proposed for Euler funding (POP-100). Launch gate: findings closed |
| Off-chain systems | Keeper, corporate-action engine, alerting, pause-window sync to app and SDK |
| Economic | Class and band thresholds; breaker and cap sizing against real weekend, earnings and split gaps |

## Rollout

| Phase | Scope | Gate to next phase |
| --- | --- | --- |
| 0 | P1 audit (POP-100). Keeper extended from BSC (multiplier and stock-price gates, per-issuer rules, chunking): **reference implementation** in oracleSystem `v2` (internal test tooling, KEEP-2 to KEEP-30), running against test instance C; the production keeper (owner and repo undecided): POP-77. Fork test that a third party can liquidate through Enso (liquidate, unwrap, sell, repay): POP-70. EVK harness and Arbitrum fork tests of stale-price and cap behaviour: POP-33. Earn accepting the hubs, 300+ LTV entries in one hub, and the `ProtocolConfig` values are checked (`test-peripheral/fork/EulerForkChecks.t.sol`). (A real xStocks multiplier change through the router and adapter already passes: `eval/fork/`) | All pass; P1 audit findings closed; issuer questions answered; exit route confirmed per name |
| 1 (Reality only; count and caps per `docs/production/Parameters.md`) | One hub, the Reality hub, with P1; Reality rTokens only; Earn optional | Check script passes (P1 on the hub, stock skim block on every escrow); the `docs/production/Monitor.md` page-level alerts and D21 freeze live and tested; Reality exit route confirmed (POP-70). Before phase 2: the scripts take a hub list and the two-hub fork test passes (POP-14; see "Before the second hub") |
| 2 (next issuer) | A second issuer (xStocks first candidate, POP-72) in its own hub, P1 on it; Earn allocating across the issuer hubs | Its own issuer gate (exit route, issuer questions), as POP-70 is for Reality |
| 3 (→ 500 assets) | More names and issuers; split an issuer's hub by band only on a trigger (see "When to split an issuer's hub") | — |

## Decisions

The peripheral design overrides D5, D6, D8 and D13–D17. **D19 (amended 2026-12-10): launch with the P1 hub guard on every hub, gated on its audit; P2 parked; hardening not planned** (`docs/Overview.md`, POP-50, POP-100). Parameters (D16, D18), legal positions (D17) and data vendors are **recommendations for the production team**, with their method and evidence, in `docs/production/` (see `docs/README.md`, "How to read these docs").

| ID | Decision | Status |
| --- | --- | --- |
| D1 | Closed markets | Decided: one rule (push when a reliable price exists, else stale) |
| D2 | Revenue model | Interest fee, rate floor, Earn fees; Euler's `ProtocolConfig` share is 0% on Arbitrum today; every hub needs a fee receiver |
| D3 | Unmodified OZ `ERC4626` wrappers | Only where the issuer has none |
| D4 | Cash-dividend issuers | Decided: not at launch, where dividends land in the holder's balance or the escrow. Amended 2026-12-01: Reality's dividends are paid outside the escrow to the depositor (withheld until Merkl supports Poppie's escrows, RE-9), so Reality is listable; this needs depositor disclosure |
| D5 | Listing | Decided: by `MS_OPS`, instant (no router timelock at launch, D12) |
| D6 | `adminSetPrice` | Decided: Oracle Safe only, with an on-call signer rota |
| D7 | Oracle instances | Decided: one |
| D8 | Issuer pause windows | Decided: off-chain. App and SDK block deposit and withdraw during published windows; the issuer's on-chain pause enforces; the keeper skips paused names and pages on the second run |
| D9 | Liquidations | Decided: no onboarding with any issuer (legal), and no Poppie-run liquidator at launch. Liquidations are left to third parties, who can reach Backed's inventory through Enso, 0x or CoW without onboarding. Thin liquidity is managed with caps, discounts, buffers and the reserve (see "Thin liquidity and liquidations") | **Confirmed for Reality (2026-12-10):** registered redemption needs an API key plus KYB and due diligence, so it is ruled out. Third parties reach Reality's RFQ through UniswapX, CoW, 0x or 1inch Fusion without registration (RE-19); proof of a fill: POP-70 |
| D10 | Reality rTokens | **Decided 2026-12-01: primary launch issuer.** The listing rule in `docs/issuerResearch/Reality.md` applies. Exit route, caps and Reality's answers: POP-70 |
| D11 | Second price source | Decided: blocking gates. The stock price must agree with an independent source before the multiplier is applied; the multiplier must be explained by the issuer's published data (API, or for Reality the on-chain registry plus the calendar, since its actions API needs onboarding). Either failing skips the name and alerts. Fails closed without fresh data. **Amended 2026-12-11:** a keeper with no second source configured refuses to start and logs at Error (`no_second_sources`), rather than running and skipping every name. The test environment's second source is an echo of the primary (a known test-only limit); production must contract one or two real vendors (requirements and shortlist: `docs/production/Keeper.md`). BSC's check is alert-only. See "Price sources and cross-check" |
| D12 | Vault governance | Decided for launch: `GovernorAccessControlEmergency` with `MS_OPS` instant (no timelock; hardening, High), plus the emergency key and the cap steward (speed). Key holders and steward bounds: POP-50 |
| D13 | Oracle admin | Decided for launch: option A, a plain Oracle Safe as on BSC (no timelock; hardening, High). Revisit only if a timelock is argued to give a capability, such as a notice period a partner requires (POP-50). Also revisit when Safe owners move to post-quantum keys: a delay gives time to react if owner keys are forged mid-migration (POP-110, `docs/pq/SafeOwners.md`) |
| D14 | Keeper slot | Decided: one keeper key in Google Cloud KMS, used only by the keeper service. No keeper Safe or Zodiac Roles. A stolen key can pause every price (hardening, Medium), handled off-chain: KMS IAM, alerts, `setKeeper` runbook (POP-77). Post-quantum path: a `KeeperAccount` with a swappable verifier replaces the EOA later through one `setKeeper` (built and tested, not deployed; POP-110, `docs/pq/RotationRunbook.md`) |
| D15 | Hub hook slot | Decided (amended 2026-12-10): the P1 hub guard on every hub; it carries the guardian pause (borrow and flash loans). Was: Euler's `HookTargetGuardian`, still the fallback if P1 isn't ready (POP-50) |
| D16 | Origination fee | Recommendation: 0 bps at launch; P1's fee module is deployed at 0 and can be raised later (`docs/production/Parameters.md`) |
| D17 | Sanctions, account freeze | Out of scope for launch; questions for counsel and recommended disclosures in `docs/production/Operations.md` |
| D18 | Risk appetite, LTVs, caps | Recommendation with method and calibration evidence: `docs/production/Parameters.md`. Final values are the production team's |
| D19 | Peripheral contracts | **Amended 2026-12-10:** P1 at launch on every hub (hourly limit per hub from POP-43; fee 0 bps; flash off; debt cap off; screening on `borrow` is always on in P1's code, keep-or-change open in POP-55), gated on P1's audit (POP-100). P2 parked; the stock hook config `(address(0), OP_SKIM)` blocks skim on every escrow. P3–P5 not planned. Was (2026-12-01): none at launch, P1 afterwards. Sorted with the triage rubric in `docs/Overview.md` (POP-50, POP-33) |
| D20 | Hub topology | **Decided 2026-12-11:** one USDC hub per issuer. Launch: one hub (Reality), Reality rTokens only. Classes and bands are per-name LTV and cap tiers inside a hub. An issuer's hub is split by band only on a recorded trigger. Was: a Prime hub plus band hubs M1–M3, with blue chips in every hub. Before a second hub: hub-list scripts and a two-hub fork test (POP-14). See "Hubs" |
| D21 | Automated freeze | **Decided 2026-12-11:** the monitor may freeze markets with no human step, using tighten-only powers. **F1, one asset:** an `AdminPriceForced` that matches no registered price intent, or whose price differs from the keeper's market reference by more than the stock-gate tolerance, makes the keeper key `pauseAssets` that asset (through the keeper service, the key's only writer). The pause holds: only a keeper push can unpause, that push must pass the breaker against the last price (fork-verified on instance C, 2026-12-11), and the keeper keeps an operator hold on any oracle-paused name until a person releases it (reference `5ba9cda`), so a re-seed within the breaker is not followed by an automatic unpause. **F2, every hub:** a control change with no registered intent that removes that protection or points to a compromise (`setKeeper`, oracle admin transfer, threshold, staleness or anchor widening, router or adapter change, a hub hook change away from P1, a Reality beacon upgrade) pauses P1 on every hub (guardian key), and the emergency key freezes hub borrow caps where P1 is not the hook. Planned changes are registered with the monitor before signing, so listings and failovers alert instead of freezing. Never automated: LTV cuts, the all-ops disable, any unpause or raise. Limits: it cannot stop an atomic attack inside the Oracle Safe's own transaction (bounded by P1's hourly limit, R2); a P1 pause also blocks the hub's flash loans, which are off at launch anyway. A stolen freeze key is a denial of service (Medium). Spec: `docs/production/Monitor.md` |

## Production prerequisites and known limitations

Ranked by likely impact. Items here are either accepted limitations or prerequisites the production team must meet; recommended checks are in `docs/production/Operations.md`. The peripheral design keeps items 1–6, changes 7–9 and replaces 10–13.

1. **Reality's exit liquidity.** Reality is the primary launch issuer (D10), but the pools are shallow (four Uniswap pools of about $190k; $5k loses 4.5–6.5%). Reality's RFQ ($12k–$96k per trade, no registration) settles atomically and third-party contracts use it at small size (RE-20); a liquidator quote at size is unproven. The exit route and caps: POP-70. Reality's controls also need accepting: unverified source for everything but the token (RE-21), one beacon for every token with no timelock, a record of early, late and double executions, and 34 open registry actions left by a cancellation bug (RE-4, RE-7, RE-13, RE-14, RE-19). The keeper holds and pages on these (KEEP-24 to KEEP-29); Reality's production keeper gaps: POP-99.
2. **Price coverage caps the listable set** (Data Streams equity feeds; KEEP-4). Entitlement status: POP-106; vendor requirements: `docs/production/Keeper.md`.
3. *(xStocks; not at launch.)* **xStocks pricing depends on one Backed EOA.** The `multiplierUpdater` is a single key that can set any multiplier instantly; a wrong multiplier changes the equity each wrapper share represents. It is an automated hot key with no on-chain bound on size or notice. The keeper alerts instead of pushing on unexplained changes, but users' wrapper balances already reflect it.
4. **Robinhood keys can burn from any holder and set any multiplier.** Two EOAs can burn tokens from a Poppie escrow; one EOA can set any multiplier instantly, and SOXX's 3:1 split was applied a day early on 2026-11-04, reverted within three hours, and re-applied on 11-05. Burns are accepted as issuer risk and capped; the keeper follows only explained multiplier changes.
5. *(xStocks; not at launch.)* **Corporate actions outside the multiplier are discretionary, and wrapper holders must exit first.** Backed handles mergers, spin-offs and delistings case by case, with no committed notice. Payouts do not reach V2 wrapper holders: holders must unwrap. So Poppie must wind a name down, and every position must be closed or liquidated, before Backed's deadline. Open: POP-70.
6. ~~**Earn may not accept the hubs**~~ Resolved: a hub from the canonical factory passes `EulerEarnFactory.isStrategyAllowed` on an Arbitrum fork, with or without P1 installed (`test-peripheral/fork/EulerForkChecks.t.sol`). Euler controls the perspective and could change it.
7. **Gaps beyond the breaker are routine at scale.** Each one leaves a name stale until the Oracle Safe signs `adminSetPrice`, and they cluster at Monday opens and earnings. An on-call signer rota is required (`docs/production/Operations.md`).
8. **`MS_OPS` signing load.** It signs every risk change and every corporate action, so fatigue is a real risk. Every batch is reviewed decoded and simulated.
9. **Single admin and keeper for all names.** One incident affects every asset. Accepted for simplicity (D7).
10. **`MS_OPS` holds all structural power.** It can repoint routes, install hooks and change rates, instantly unless D12 is timelocked. Users must trust its signers.
11. **Single keeper address.** One key, used by one running keeper process at a time (failover is a `setKeeper` to a standby key, never two processes on one key; POP-77 to confirm), and a stolen key can pause every asset. Accepted (D14): one KMS-held key with IAM limited to the keeper, KMS audit-log alerts and a rehearsed `setKeeper` failover (POP-77, POP-78). A keeper Safe was rejected.
12. **No per-account controls on-chain.** Borrowing bursts are bounded by P1's hourly limit at launch (cap headroom in the baseline without P1). Accounts can't be frozen. Sanctioned direct callers are blocked only by the issuer tokens' and USDC's own lists.
13. **The Oracle Safe is fast but unbounded** (D13: a plain Safe, as on BSC). Bounding it (a timelock or P3) is hardening, High, and not planned at launch; the monitor alerts on every admin call (POP-78).

Open research and testing: Linear (project Euler v2): POP-70 (exit-route evidence), POP-107 and POP-96 (Reality), POP-98 (test environment and calibration soak), POP-33 and POP-100 (P1 audit). Production guidance: `docs/production/`.

## Expectations for integrators

- **Stale prices:** an account holding a name with a stale price cannot borrow, withdraw (if indebted) or be liquidated until the price is fresh.
- **Price bounds:** prices are bounded per push and per window. A wrong push within those bounds, or any admin price write, goes live.
- **Pauses:** last until reversed. A vault-wide disable also blocks repay and liquidation while active.
- **Risk limits:** set by Poppie's published policy, stock Euler settings and the P1 hub guard's hourly borrow limit, so large borrows may wait for the next window (`LimitExceeded`).
- **Hub guard (P1):** borrows go through P1's hook: `borrow(max)` reverts `AllCash`, a guardian pause reverts `Paused`, and the borrower and receiver are screened. Repay, liquidation and withdraw are never hooked.
- **Origination fee:** charged only through Poppie's app and SDK (one extra borrow in the same batch); direct calls pay none.
- **Sanctions:** Poppie screens in its app and SDK; on-chain, P1 checks the borrower and receiver on every `borrow` (Chainalysis oracle and denylist), and the issuer tokens' and USDC's own lists apply.
- **Pause windows:** Poppie's app and SDK block deposits and withdrawals of a name during its issuer's published pause windows. Direct calls may revert because of the issuer's own pause. Borrowing, repaying and liquidation continue, but a paused name is not priced, so it can go stale.
- **Overnight:** names are not priced in the overnight session until a second price source covers it, so they go stale overnight.
- **Changes:** tightening takes effect immediately. Risk raises are immediate too, unless D12 is timelocked. Listings and route changes wait for the router timelock, if used.
