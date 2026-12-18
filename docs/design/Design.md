# Poppie v2 on Arbitrum: design rationale

This document explains why the launch configuration is built the way it is: the controls, the risks they bound, the governance and the decisions D1–D21. The recommended values, keeper and monitor specifications, roles and runbooks are in `../production/`; this document does not repeat them. The P1 hub guard specification is in `P1-HubGuard.md`.

Evidence is cited by finding ID: XS (`../issuerResearch/xStocks.md`), RH (`../issuerResearch/Robinhood.md`), RE (`../issuerResearch/Reality.md`), DN and ON (`../issuerResearch/Dinari-Ondo.md`), KEEP-2 to KEEP-30 (`../evidence/Keeper.md`), and A, B, DIV, PATH, PAUSE, KEEP-1 (`../evidence/Contracts.md`).

## Summary

- **What:** USDC lending on Euler V2 (Arbitrum) against tokenized equities. Launch lists Reality rTokens only (D10), in one hub; the long-term goal is about 500 names.
- **Contracts:** the audited v1 `PoppieEulerOracle` and `PoppieEulerAdapter` (tag `v1-bsc`, redeployed unchanged), stock Euler (EVK, EulerRouter, `GovernorAccessControlEmergency`, `CapRiskSteward`) and Safes, plus one Poppie contract: the P1 hub guard on every hub (D19). No timelocks (D12, D13). No Euler Earn vault at launch.
- **Hubs:** one USDC hub per issuer (D20). Within a hub, names are tiered by per-name LTVs and caps.
- **Prices:** one keeper key pushes one USD price per asset, used for borrowing and liquidation, after blocking checks on the stock price and the issuer multiplier (D11).
- **Risk:** losses are bounded by limits set in advance: supply caps, the hub borrow cap, P1's hourly borrow limit, LTV buffers and the loss reserve. Tightening is instant through tighten-only keys, including an automated freeze (D21). Loosening needs `MS_OPS`, apart from bounded cap changes by the cap steward.
- **Exit route:** third-party liquidators sell seized rTokens to Reality's RFQ through aggregators (CoW, 0x, 1inch Fusion, UniswapX) with no registration, or into the four Uniswap v3 pools. Registered redemption needs KYB and is ruled out (D9). Evidence: `../evidence/TenderlyAnalysis.md`, sections 3 to 6.

| Choice | Gain | Cost |
| --- | --- | --- |
| Reuse the audited oracle | No new oracle code to audit | One price for borrowing and liquidation; a pause wipes price state; one admin and one keeper address |
| Stock Euler governed by Safes through Euler's emergency governor | No new governance code; instant tightening by tighten-only keys; bounded cap changes without signing | Coarse on-chain limits; no per-account controls; the Oracle Safe is unbounded; users trust `MS_OPS`'s signers |
| P1 hub guard on every hub | An hourly borrow limit, which nothing off-chain can enforce; a renewable guardian pause | About 297 nLOC to audit (POP-100); Poppie code in the borrow path |
| One hub per issuer; one hub at launch | One issuer's failure stays in its hub; the discount and rates fit the issuer's exit route | USDC splits across hubs as issuers are added; a borrower needs one sub-account per issuer |
| Issuers whose dividends never reach the escrow | No dividend handling in contracts | Smaller listable set |

Euler allows at most 10 collaterals per account, so large portfolios need several sub-accounts.

## How to read the controls

| Label | Meaning |
| --- | --- |
| **[v1]** | Enforced by `PoppieEulerOracle` or `PoppieEulerAdapter` |
| **[Euler]** | Enforced by stock Euler code (EVK, EulerRouter, evk-periphery) |
| **[P1]** | Enforced by the P1 hub guard |
| **[Safe]** | Enforced only by a Safe's signer threshold |
| **[Policy]** | Enforced only by Poppie's back end or runbooks. Not visible to or enforceable by the chain |

Anything labelled **[Policy]** is a promise, not a guarantee, and must be published as such.

Four Safes hold the human powers: the **Oracle Safe** (oracle admin), **`MS_OPS`** (hubs, escrows, router, adapter, P1 admin), the **Reserve Safe** (loss reserve) and the **Emergency Safe** (tighten-only emergency roles). Thresholds and separation rules: `../production/Operations.md`, section 2.

## How it works

### Lenders

```mermaid
flowchart LR
  L["Lender<br/>USDC"] -- deposit --> H["Hub<br/>one per issuer<br/>(Reality at launch)<br/>keeps interestFee"]
  H -- lend --> B["Borrowers<br/>pay interest"]
  B -. interest .-> H
  H -. yield .-> L
```

### Borrowers

```mermaid
flowchart LR
  D["1 Deposit<br/>into escrow vault"] --> EN["2 Enable on EVC<br/>escrow shares count<br/>as collateral"]
  EN --> BO["3 Borrow USDC<br/>hub.borrow<br/>(P1: hourly limit, screening)"]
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
    M["Market data<br/>+ issuer multipliers"] --> X["Keeper gates<br/>stock price vs 2nd source<br/>multiplier vs registry + calendar"] --> K["Keeper key<br/>pre-simulates, pushes"] --> O["PoppieEulerOracle"] --> AD["PoppieEulerAdapter"] --> RT["EulerRouter"] --> HB["Hubs"]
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
| Max borrow / liquidation LTV | 70% / 75% **[Policy]** | By band **[Policy]** |
| Max supply cap | 20% of exit depth **[Policy]** | 10% of exit depth **[Policy]** |

Class and band are per-name LTV and cap tiers inside an issuer's hub, not separate hubs. Their ceilings are not stored on-chain. Euler enforces only that borrow LTV ≤ liquidation LTV, and that lowering a liquidation LTV can ramp while raising one is instant **[Euler]**. Long-tail bands M1–M3 split names by 90-day volatility and liquidity; the band ceilings and the promotion rule are in `../production/Parameters.md`, section 4.

No Reality name meets the blue-chip criteria: the largest RFQ limit is $96k per trade and the pools lose 4.5–6.5% on a $5k sale (`../evidence/TenderlyAnalysis.md`, "Exit depth"). Every launch name is long tail.

## Hubs

**Decided (D20): one USDC hub per issuer.** Launch has one hub, the Reality hub, listing Reality rTokens only. Each issuer added later gets its own hub, and its escrows are collateral only there.

### Why per issuer, not per band

- **The issuer is the largest correlated risk.** A stolen minter key, an unbacked token, a beacon upgrade or a freeze hits every name of one issuer at once (R1, `L_issuer`). With one hub per issuer, lenders in one hub bear only that issuer's failure, and R1 for an issuer is bounded by its hub's borrowable cash.
- **The exit route is per issuer.** Every Reality name exits through Reality's RFQ and the same payout float. The hub's maximum liquidation discount is a hub-wide setting in EVK, so it should group names by exit route, not by volatility.
- **The asset count is no reason to split.** EVK sets LTVs and caps per collateral, so one hub can tier every name. 300 and 500 collaterals in one hub were measured (B9: `setLTV` batches fit; `LTVList()` 135k / 225k gas). The limit is off-chain: `VaultLens.getVaultInfoFull` passes 50M gas near 500 collaterals, so the monitor never uses it.
- **Band hubs would add cost without reducing risk at Reality's caps.** USDC would spread across thin hubs, and each hub adds configuration, checks, monitoring and governance. Lender risk is bounded by caps and P1's hourly limit, not by the number of hubs.

### Costs accepted

- **One sub-account per issuer.** An EVC account has one controller, so a borrower cannot borrow against two issuers' tokens in one sub-account. The app and SDK open one sub-account per issuer.
- **USDC splits across hubs** once there is a second issuer.
- **Per-hub work:** each hub needs its IRM, fee receiver, P1 `setHub`, caps, governor wiring, config check and monitor coverage. Every monitor rule takes a hub list (`../production/Monitor.md`, section 1).

### When to split an issuer's hub

Split an issuer's hub by band only when it hits a real limit, recorded in the monitor:

- the hub's debt approaches `L_event`, and a tighter hourly limit would block normal borrowing;
- a correlated group stays above 30% of the hub's collateral and cannot be capped down;
- some names need a much larger liquidation discount than the rest;
- about 400 collaterals in one hub, before the lens and listing-gas limits (B9).

### Before the second hub

A second hub must not be the first time the scripts see one. Before it is deployed, the deploy, listing and config-check scripts take a hub list, and a two-hub fork test passes: shared oracle, adapter, router and P1; independent P1 limits and pauses; no escrow as collateral in two hubs; bad debt in one hub leaves the other's share price unchanged (POP-14).

### Loss reserve

Hubs run with `CFG_DONT_SOCIALIZE_DEBT` **[Euler]**, so debt left on an account with no collateral stays there. The Reserve Safe repays it with `repay(amount, account)` **[Safe]**.

- **Funding:** seeded in full at launch. Interest-fee income at launch scale is far too small to build it (`../production/Parameters.md`, section 3); the hub's fee receiver routes fees to the reserve until it reaches target.
- **Fallback:** if bad debt exceeds the reserve, `MS_OPS` turns loss-sharing back on (`setConfigFlags`).

Repay quickly: until the reserve repays, the hub's share price overstates its assets.

### Revenue

- **Interest fee and rate floor**, per hub. Values: `../production/Parameters.md`, section 3.
- **Euler's protocol share:** EVK sends up to 50% of the interest fee to Euler's protocol receiver (`ProtocolConfig`). On Arbitrum it is 0% today (B10), but Euler can raise it. A hub with no fee receiver sends 100% of the interest fee to Euler, so every hub must have `setFeeReceiver` set.
- **Origination fee:** 0 at launch (D16; "Flash loans and fees").

## Issuers

At launch Reality rTokens are the only assets (D10). Reality pays dividends outside the token, to the depositor (RE-9), so they never reach the escrow (D4). Every other issuer listed must reinvest dividends or likewise pay them outside the escrow.

| Issuer | Mechanism | Held in the escrow vault | Priced asset |
| --- | --- | --- | --- |
| Reality | Static raw balances (ERC-8056) since 2026-10-17; cash and stock dividends paid separately to the depositor via Merkl, withheld for unsupported protocols | The token | The token. **Launch issuer** (D10) |
| xStocks | `balanceOf` rebases on multiplier changes | The V2 wrapper, never the legacy wrapper | The wrapper share. Parked (POP-72) |
| Robinhood | Static raw balances (ERC-8056); `uiMultiplier()` carries splits and reinvested dividends | The token | The token. Robinhood Chain only today |
| Dinari | Balances rebase on splits; cash dividends to KYC-registered holders | Wrapped dShare | Blocked (DN-2) |
| Ondo GM | Static balances, dividends reinvested | The token | Not on Arbitrum (ON-1) |

- **Rebasing tokens without an issuer wrapper:** an unmodified OpenZeppelin `ERC4626` (`decimalsOffset = 0`, with a seed deposit) is the fallback (D3). An EVK vault tracks its own cash: tokens that arrive without a deposit can be taken by anyone through `skim`, and a reverse rebase leaves the vault owing more than it holds. A wrapper's share count never changes on its own.
- **Pricing rule:** the oracle base is the token for ERC-8056 issuers and the wrapper share for rebasing ones. Configure a direct `base → USD → adapter` route, and never register the base as a resolved vault: resolving to a rebasing token makes collateral value jump when the multiplier changes while the stored price is still old (PATH-2).
- **Keeper pricing:** price per base unit = equity price × the multiplier in effect at the push block. Reality and Robinhood: `uiMultiplier() / 1e18`. xStocks: `wrapper.convertToAssets(1e18) / 1e18`.
- **Not listed:** tokens that pay cash dividends into the holder's balance or the escrow (D4). `skim` is disabled on every escrow with the stock hook config `(address(0), OP_SKIM)`.

Per-issuer mechanics, controls, liquidity and listing rules: `../issuerResearch/`. The Reality listing checks are in `../production/Operations.md`, section 3.1.

### All issuers

**Issuer risk:** an issuer or custodian failure hits all its tokens at once. Exposure per issuer, and per underlying stock across issuers, is capped through supply caps **[Policy]**.

**Listing checks per issuer:**

- admin powers (pause, freeze, seize, burn from any holder, upgrade);
- transfer restrictions, including who may receive seized collateral;
- whether the wrapper and escrow addresses must be allowlisted;
- an exit route open to third-party liquidators, with observed sell fills.

## Risk management

### Principles

1. **Losses are bounded by what is set in advance, not by how fast we react.** The Kelp/Aave attacker borrowed about $230M within minutes; a Safe takes minutes to hours to sign. Supply caps, the hub borrow cap, P1's hourly limit and LTVs, set before an incident, are the real bound. Response levers stop a loss from growing.
2. **Tightening is fast; loosening is slow.** Keys that can only tighten may be hot and act in seconds, including the automated freeze (D21). Anything that raises exposure needs `MS_OPS`, or the bounded cap steward.
3. **Repay and liquidation stay open.** Every lever below except the vault-wide disable leaves them working, so a freeze never traps a borrower or blocks the hub from recovering.
4. **Anything labelled [Policy] is a promise, not a guarantee.**

### Risk appetite

Poppie sets the largest loss from one issuer's collateral turning out unbacked (`L_issuer`), the largest loss from one fast event (`L_event`), the largest account's share of a hub's debt (`C_account`), the time to freeze (`T_freeze`) and the loss reserve (D18). Caps, the hourly limit and the reserve derive from them. Method: `../production/Parameters.md`, section 2.

### Risk register

| Risk | Levers | What bounds the loss | What remains |
| --- | --- | --- | --- |
| **Unbacked or forged collateral**: an issuer minter key is stolen, an issuer upgrade goes wrong, or a bridged token is exploited (the Kelp route) | No bridged tokens **[Policy]**; supply caps per name and per issuer (R1) **[Euler]**; hub borrow cap **[Euler]**; P1 hourly borrow limit (R2) **[P1]**; alerts on issuer upgrades; emergency freeze of caps or borrow LTV | The smaller of R1 and R2 | Up to that bound is lost before anyone acts; the reserve covers it (R3) |
| **Wrong price within the oracle's bounds** (keeper bug, bad feed, wrong multiplier) | Keeper's blocking gates (D11) **[Policy]**; per-push breaker and cumulative cap **[v1]**; P1 hourly limit; monitor deviation alert | Breaker and cumulative cap per name; R2 across hubs | A wrong price inside the breaker goes live until the next push or a freeze |
| **Issuer multiplier error** (HONx, rHON, SOXX) | Keeper's multiplier gate: unexplained steps are not pushed (KEEP-11, KEEP-25) **[Policy]** | The price stays at the last good value | The name goes stale until fixed |
| **Oracle Safe compromised** | Signer hygiene; decoded, simulated review; D21 freeze (F1 asset pause, F2 P1 pause) | Nothing on-chain bounds the Safe; D21 bounds continued borrowing; R2 bounds what lands before the freeze | An atomic attack inside the Safe's own transaction, bounded by P1's hourly limit |
| **Keeper key stolen** | Breaker and cumulative cap **[v1]**; KMS key used only by the keeper service (D14); `setKeeper` failover; monitor alerts | Breaker per push, cumulative cap per window | Wrong prices within the breaker until revoked; it can pause every asset, wiping every price (recovery is about 12M gas of `adminSetPrice`): a denial of service |
| **`MS_OPS` compromised** | Signer hygiene; decoded, simulated review; alerts on every governance change; Emergency Safe tightening | Nothing on-chain: any LTV, route or hook, instantly | Users trust its signers; response is a race (Operations R6) |
| **Liquidations fail** (thin exit, weekends) | Caps sized to exit depth, LTV buffers, discount, session gating, loss reserve **[Policy]** | Exit depth × cap share per name (R5) | Bad debt above the reserve is socialized |
| **Gap through the breaker** (Monday open, earnings) | The price goes stale; LTV buffers; pre-built `adminSetPrice` batches | LTV buffer per band | Stale names cannot be liquidated until the Oracle Safe signs |
| **Issuer burns from, freezes or pauses an escrow** | Per-issuer caps; alerts; LTV cuts | R1 for that issuer | Escrow cash is overstated after a burn; the last depositors cannot withdraw |
| **Stolen funds or sanctioned users** | P1 screens every `borrow` (borrower's EVC owner and receiver) **[P1]**; issuer-token and USDC lists; app and SDK screening | Listed addresses cannot borrow | Lists lag; funds cannot be frozen or returned |
| **Lender run** | Kink IRM; utilization alerts (R6) | Utilization above the kink makes borrowing expensive | Lenders wait for repayments or liquidations |
| **USDC depeg or a Circle blacklist of a hub** | Alerts; P1 pause; supply-cap freeze | — | The route is a fixed rate; a blacklisted hub's USDC is frozen |
| **Arbitrum sequencer outage** | Keeper waits out a grace period after a restart (KEEP-17) | — | Liquidations resume on the first push |
| **Bug in Euler, Safe, the v1 contracts or P1** | Audits; caps; `MS_OPS` can remove P1 from the hook slot | R1, R2 | A P1 bug can block borrowing until removed |

### Levers to restrict capital

| Lever | Who holds it | Speed | Stops | Leaves working | Enforced by |
| --- | --- | --- | --- | --- | --- |
| Escrow supply cap down to current supply | Emergency Safe, or `MS_OPS` | Seconds to minutes | New collateral in one name | Withdraw, liquidation | **[Euler]** |
| Hub borrow cap down to current borrows | Emergency Safe, freeze service, or `MS_OPS` | Seconds | All new borrowing in one hub | Repay, liquidation | **[Euler]** |
| Borrow LTV lowered for a name | Emergency Safe, or `MS_OPS` | Minutes | Borrowing power against that name; at 0, every indebted account using it freezes | Repay, liquidation | **[Euler]** |
| Pause borrows and flash loans on a hub, renewable up to `maxPauseDuration` | P1 guardian: freeze service and Emergency Safe; only `MS_OPS` unpauses | Seconds | Borrowing and flash loans | Repay, liquidation, deposits | **[P1]** |
| Hourly borrow limit per hub | `MS_OPS`, via P1 `setHub` | Always on | Borrow bursts above the limit within a window | Everything else | **[P1]** |
| Disable all operations on a vault | Emergency Safe (hook role), or `MS_OPS` | Minutes | Everything, including repay and liquidation | Nothing | **[Euler]**; catastrophe only |
| `pauseAssets` | Oracle Safe, or the keeper key (D21 F1) | Seconds (keeper) | Pricing of a name; wipes its price | — | **[v1]** |
| Liquidation-LTV cut with a ramp | `MS_OPS` | Hours | Winds a name down | — | **[Euler]** |
| Stop listing an issuer; delist | `MS_OPS` | Hours to days | New exposure | — | **[Policy]** |

The emergency roles on `GovernorAccessControlEmergency` can only lower caps, lower borrow LTVs (liquidation LTV untouched) or disable a vault. They cannot raise anything (D12).

### Risk metrics

| # | Metric | Formula | Target | Enforced by |
| --- | --- | --- | --- | --- |
| R1 | Unbacked-collateral loss, per issuer | Σ over the issuer's names of (escrow supply cap × price × highest borrow LTV), capped at the borrowable cash of the hubs that list them | ≤ `L_issuer` | Supply caps **[Policy]** |
| R2 | Loss before Poppie can respond | Σ over hubs of (⌈`T_freeze` ÷ window⌉ + 1) × the hourly borrow limit, bounded by borrow cap − current borrows. The +1: a fixed window allows up to twice the limit across a window boundary (A13) | ≤ `L_event` | P1 hourly limit **[P1]** |
| R3 | Reserve coverage | Loss reserve ÷ max(R1 for the largest issuer, R2) | ≥ 1 | Policy and alert |
| R4 | Bridged-token exposure | Value of collateral that is a bridged representation of the issuer's token | 0 | Listing rule **[Policy]** |
| R5 | Liquidatable debt vs exit depth | Per name and session: debt of accounts below liquidation LTV ÷ exit depth in that session | ≤ 1, alert above 0.5 | Caps sized to exit depth; alert |
| R6 | Lender liquidity | Hub utilization | Below the IRM kink most of the time | Interest-rate model; alert |
| R7 | Account concentration | Largest single owner's share of a hub's debt (sub-accounts grouped by EVC owner) | ≤ `C_account` | Alert only |
| R8 | Time to freeze | Time from trigger to a freeze landing on-chain | ≤ `T_freeze` | D21 freeze service; drills |
| R9 | Sanctions matches | Borrowers, receivers or depositors on the Chainalysis list or P1's denylist | 0 | P1 borrow screening; monitoring |
| R10 | Oracle admin exposure | Largest price move the oracle admin can make without delay | Reported | None on-chain: the Oracle Safe can set any price (D13); D21 is the compensating control |

Computation and thresholds: `../production/Monitor.md`, section 6, and `../production/Parameters.md`, sections 2 and 9.

#### Why these metrics: the Kelp/Aave case

From news coverage (April–May 2026; the court filings were not read):

- On 18 April 2026 an attacker broke KelpDAO's LayerZero bridge for rsETH and released about $292M of rsETH with nothing behind it. Reports say compromised RPC nodes were used.
- The attacker posted that rsETH on Aave as collateral and borrowed about $230M of real ETH from Aave's lenders. Up to $13B left DeFi in the following days.
- Arbitrum's Security Council froze 30,766 ETH (about $71M) held by the attacker. Arbitrum DAO voted to move it to a recovery multisig.
- On 1 May, holders of $877M in terrorism judgments against North Korea filed a restraining notice, arguing the ETH was North Korean (Lazarus) property. Around 8 May a New York federal judge let the transfer proceed, with the claim following the funds.

What it shows for Poppie:

1. **Collateral can look real and not be.** Poppie's prices come from the stock price, so an unbacked token prices like a real one. Routes: a stolen issuer minter key, an issuer upgrade, or a bridged token.
2. **The loss happens in minutes.** What bounds it is what was set in advance: caps and the hourly limit.
3. **Stolen funds bring legal claims.** Recovered or frozen funds can be contested in court for months.
4. **Signer compromise is the other large route.** Lazarus took $1.5B from Bybit in 2025 by deceiving its Safe signers.

### Sanctions

- **On-chain:** P1 checks the borrower's EVC owner and the receiver on every `borrow` against the Chainalysis oracle (`0x40C5…C8fb`) and P1's denylist; there is no off switch (`HubGuard.sol` `borrow`). Lenders are screened only when deposit, mint and skim are in the hub's hook mask. Every rToken transfer checks Reality's sanctions list (RE-20), and Circle's USDC blacklist blocks listed addresses.
- **Off-chain:** the app and SDK screen addresses before building any transaction, and the monitor checks indexed accounts (R9).
- **Not possible:** freeze or return one account's funds; catch an attacker before they are listed; stop a listed account being liquidated.

Account freezes and claims response are out of scope at launch (D17).

## Thin liquidity and liquidations

*Everything in this section is **[Policy]**.*

**The risk.** Exit liquidity for rTokens on Arbitrum is thin and comes from the issuer's own RFQ. Poppie runs no liquidator and has no backstop buyer. If liquidators cannot or will not sell seized collateral fast enough, positions go underwater and the hub takes bad debt.

| Lever | Rule |
| --- | --- |
| Listing gate | List a name only if a route open to third parties exists, with observed sell fills. For Reality: the RFQ is active for the name in the public limits API, and the name is not a publicly traded partnership (`../production/Operations.md`, section 3.1) |
| Supply caps | Each name's escrow cap ≤ a share of its exit depth in the **weakest session in which it is priced**: RFQ per-trade limit, bounded by the payout float shared across names, plus pool depth. Method: `../production/Parameters.md`, section 4 |
| Sessions | A name is priced only where a second source covers the session (D11); otherwise it goes stale, which also stops liquidations |
| LTV buffers | 1 − liquidation LTV must cover a weekend or overnight gap plus the discount, and the largest expected dividend |
| Liquidation discount | Per hub (D20): enough to pay a third party for slippage and for holding seized stock until the next quote |
| Concentration | Per hub, one correlated group ≤ 30% of the hub's collateral value at cap |
| Loss reserve | Bad debt stays on the account and the Reserve Safe repays it |
| Response | If liquidations lag: freeze the name's supply cap, ramp its liquidation LTV down, and turn on P1 flash mode if capital is the constraint |

What the exit route evidence shows (`../evidence/TenderlyAnalysis.md`): a liquidation plus an RFQ sale in one transaction passes on a fork and on Tenderly (section 4); a third party liquidated a position on test instance C with no capital (section 5); CoW quotes reach the RFQ up to the per-trade limit at about 1% or less off the oracle (section 6). An executed fill at size, repeated orders and weekend sessions are not yet shown (POP-70).

## Prices and closed markets

### What the oracle enforces [v1]

| Control | Behaviour |
| --- | --- |
| Per-push circuit breaker | Per asset, 0–10000 bps against the last price. Strict `>`: a move of exactly the threshold passes |
| Cumulative deviation cap | Per asset, 1–10000 bps against an anchor that rotates to the accepted price each `anchorWindow` |
| Staleness | Reads revert after `maxPriceAge` (per-asset override, else global) |
| Pause | Keeper or admin; wipes price state. `adminSetPrice` on a paused asset does not unpause it; only a keeper push within the breaker does |
| `adminSetPrice` | Any non-zero price, instantly; resets the anchor |
| Batches | One bad entry reverts the whole push. The keeper simulates the guards off-chain and drops failures **[Policy]** |

- One price serves both borrowing and liquidation.
- A move above the breaker, or above +100% at any setting, can only be applied by the Oracle Safe with `adminSetPrice`.
- A wrong keeper push within the bounds goes live immediately. The keeper is trusted; its blocking gates are the defence **[Policy]**.

Breaker and cumulative cap values: `../production/Parameters.md`, section 5.

### Price sources and cross-check

*Everything in this section is **[Policy]**. Requirements: `../production/Keeper.md`, sections 2.2 to 2.4.*

**D11 rule:**

- **Primary:** Chainlink Data Streams stock price × the issuer multiplier read on-chain at the pinned block.
- **Stock-price gate (blocking):** compare the Data Streams price with an independent second source's quote of the same stock, before the multiplier. Push only if at least one fresh source agrees within the session tolerance and none disagrees. Never push the second source's price. A stale or missing quote is no data, never agreement. Comparing stock to stock lets the tolerance be far tighter than a check after the multiplier (KEEP-18: regular hours agree within 0.17% at the 99th percentile; extended hours within 1.4%, worst case 6.6%).
- **Multiplier gate (blocking):** every multiplier step must be explained. For Reality: exactly one executed registry action and one unused calendar entry with the same ratio (KEEP-25). Check steps, never the level (KEEP-30).
- **Fails closed:** with no fresh agreeing quote the name is skipped and goes stale after `maxPriceAge`. A keeper with no second source configured refuses to start.

**Sessions:** the keeper prices a name only in sessions a configured second source covers. No candidate vendor quotes overnight, so overnight is not priced: an uncovered session is a planned skip.

**Outages:** two second sources are recommended. Push if at least one fresh source agrees and none disagrees, so one vendor outage does not stop pricing; at `maxPriceAge` 1 h every name goes stale within the hour of a sole vendor's outage.

**Split days:** both stock sources normally switch to split-adjusted prices together at the ex-date open, so the stock-price gate passes. Only the multiplier gate catches the gap between the issuer's step and the equity switch (KEEP-10, KEEP-24).

**What each gate catches:**

- **Stock-price gate:** a wrong or stale feed, a decoding error (BSC once read a timestamp as NFLX's price; the on-chain breaker caught it), wrong symbol mappings, and decimals errors inside the breaker.
- **Multiplier gate:** issuer multiplier errors such as HONx, rHON and SOXX applied early (XS-13, RE-4, RH-6).
- **Neither:** an error shared by both stock sources, or an issuer error that the issuer's own data also reports.

### Closed markets

**Rule (D1):** the keeper pushes whenever a reliable market price exists and passes the gates. Otherwise it stops, and the price goes stale after `maxPriceAge`. That covers overnight, weekends, holidays and halts.

While a name is stale, for any account holding it as collateral:

| Operation | Result |
| --- | --- |
| Borrow | Reverts |
| Withdraw | Reverts if the account has debt |
| Liquidation | Reverts |
| Repay | Works |
| Add other collateral | Works |
| Deposits of that name | Work, but give no borrowing power until the price is fresh |

**Resume:** the first push within the breaker resumes the name, with no admin step (A3). A gap beyond the breaker needs `adminSetPrice` from the Oracle Safe.

### Corporate actions

*Everything in this section is **[Policy]**.*

1. **Before the event:** drive the response from market data (company announcements and ex-dates), not from the issuer's own schedule. Freeze the name's escrow supply cap. Cut its borrow LTV only if needed: a cut freezes every indebted account that relies on the name.
2. **Breaker:** while a split of ratio r is pending, keep the name's breaker below the move a mis-push would cause, 1 − 1/r (below 33% for a 3:2 split).
3. **Reality splits:** the multiplier carries splits only and changes the moment Reality's admin Safe executes a registry action, with no on-chain schedule (RE-1, RE-2). The keeper prices as usual before the effective time, holds from the effective time until the split is executed and the equity source is split-adjusted, and never computes a price through the gap (KEEP-24). It accepts a step only if exactly one executed registry action and one unused calendar entry explain it (KEEP-25). Beacon upgrades, registry replacement and `rebaseIndex ≠ 1e18` halt the names (KEEP-26). Open registry actions are checked before listing (RE-19).
4. **Reality dividends** (cash in USDT0, stock in rTokens) never touch the multiplier: the ex-date drop is an ordinary price move through the gates and the breaker, and it never recovers. LTV buffers stay above the largest expected dividend, the keeper warns ahead when one exceeds the breaker (KEEP-27), and `skim` is disabled on every escrow so a dividend paid to the escrow address cannot be taken.
5. **Large moves:** reverse splits on other issuers, or gaps beyond the breaker, go through a pre-built `adminSetPrice` batch.
6. **Mergers, delistings and migrations:** treat the name as a wind-down from the first signal (a deal announcement, the ticker turning inactive, the RFQ turning inactive): freeze its supply cap and ramp its liquidation LTV down so positions close before the issuer's flag. A delisted rToken is worthless in the escrow while holders are paid in stables elsewhere (RE-18). Runbook: `../production/Operations.md`, R9.
7. **Reopen:** restore caps and LTVs only once both the multiplier and the price reflect the action.

## Issuer pause windows

Issuers may pause tokens on-chain for scheduled operations. Reality pauses only issuance around actions; transfers stay open (RE-8).

- **On-chain:** the issuer's own pause enforces the freeze, since token transfers revert. Poppie does not block direct contract calls.
- **App and SDK [Policy]:** where an issuer publishes windows, the app disables deposit and withdraw for that name during a window, with a banner; the SDK throws a typed error.
- **Pricing:** the keeper reads each token's pause flag at the pinned block and skips a paused name (`issuer_paused`, pages on the second run). It never pauses the oracle for an issuer pause: a pause wipes the price and needs the Oracle Safe to re-seed it (PAUSE-1).

## Flash loans and fees

- **Flash loans** of hub USDC are off at launch (P1 `flashMode` 0, D19). A capital-free liquidation does not need them: an EVC batch defers the liquidator's account check to the end, so liquidate, redeem, sell and repay can run in one batch (`../evidence/TenderlyAnalysis.md`, sections 4 and 5). `MS_OPS` can turn them on with `setHub` if liquidations lag.
- **Origination fee (D16):** P1's fee module is deployed at 0 bps. With a non-zero fee every borrow batch must also borrow the fee to the fee receiver, which breaks direct callers and integrators, so launch revenue rests on the interest fee.

## Contracts Poppie deploys on Arbitrum

| Contract | Code | Count | Controlled by |
| --- | --- | --- | --- |
| `PoppieEulerOracle` | Existing, audited (`v1-bsc`) | 1 | `admin`: Oracle Safe. `keeper`: keeper KMS key |
| `PoppieEulerAdapter` | Existing, audited (`v1-bsc`) | 1 | `admin`: `MS_OPS` |
| USDC/USD fixed-rate oracle | Euler `FixedRateOracle` | 1 | Immutable |
| EulerRouter | Euler | 1 | Governor: `MS_OPS` (D12) |
| Kink IRM | Euler IRM factory | 1 per hub | Set by `MS_OPS` |
| Hubs (borrow vaults) | EVK | 1 per issuer (D20); 1 at launch | `governorAdmin`: Euler's emergency governor (D12). Hook: P1 |
| Escrow vaults | EVK factory, escrow config | 1 per asset | `governorAdmin`: Euler's emergency governor. Hook config `(address(0), OP_SKIM)` |
| Emergency governor | Euler `GovernorAccessControlEmergency` (D12) | 1, as `governorAdmin` of every vault | Governance roles: `MS_OPS`; emergency roles: Emergency Safe and freeze service (caps only) |
| Cap steward | Euler `CapRiskSteward` | 1 | Cap steward key, within its factor |
| P1 hub guard | Poppie `HubGuard` (`P1-HubGuard.md`; audit: POP-100) | 1, hook target of every hub | Admin: `MS_OPS`. Guardian: freeze service and Emergency Safe. Denylister: unassigned |
| Keeper key (D14) | Google Cloud KMS key | 1 active, 1 standby | Used only by the keeper service |
| Oracle Safe, `MS_OPS`, Reserve Safe, Emergency Safe | Safe | 4 | Their signers |

Euler core contracts (EVC, factories, lenses, `ProtocolConfig`) are used at Euler's Arbitrum addresses. The oracle and adapter are compiled with their original settings (solc 0.8.24, `shanghai`) and verified byte-for-byte. No timelocks and no Euler Earn vault are deployed at launch.

## Governance

Governance has three layers:

1. **Poppie contracts:** three address slots on the oracle and adapter, plus P1's roles.
2. **Stock Euler contracts:** each vault's governor is Euler's `GovernorAccessControlEmergency` (D12), which splits `MS_OPS`'s powers from tighten-only emergency roles and a bounded cap steward.
3. **Back-end keys:** the keeper, the freeze service and the cap steward.

The full role and key layout, with thresholds and custody, is `../production/Operations.md`, section 2.

### Poppie contracts: three address slots [v1]

The oracle and adapter have no role system. Each slot holds one address, which may be a key or a contract, and that address has every power of the slot.

| Slot | Contract | Functions | Changed by | Holder |
| --- | --- | --- | --- | --- |
| `admin` | Oracle | `configureAssets`, `setAssetThresholds`, `adminSetPrice`, `setMaxPriceAge`, `setAssetMaxPriceAge`, `setAnchorWindow`, `setKeeper`, `pauseAssets`, `transferAdmin` | `transferAdmin`, then `acceptAdmin` | **Oracle Safe** (D13). Kept separate from `MS_OPS` so a compromise of one does not give the other's powers |
| `keeper` | Oracle | `keeperPushPrices`, `pauseAssets` | `setKeeper` from the oracle admin (instant) | **Keeper key** in Google Cloud KMS (D14) |
| `admin` | Adapter | `registerBase`, `unregisterBase`, `transferAdmin` | `transferAdmin`, then `acceptAdmin` | **`MS_OPS`** |

**One oracle instance (D7).** One oracle and one adapter handle 500 assets: a 500-asset push measured 3.55M gas (A7). The trade-off is blast radius: one admin and one keeper cover every name.

**The Oracle Safe is the largest unbounded trust point.** It can, instantly and without bounds, write any price, widen thresholds, disable staleness and replace the keeper. A timelock would bound it but make every gap fix and re-seed wait. **Decided (D13): a plain Safe.** Compromise is mitigated off-chain (signer hygiene, decoded and simulated review) and by the D21 freeze, which pauses an asset after an unexpected price write and pauses P1 on every hub after a control change. A timelock would be a capability only as a public, on-chain notice period for depositors; revisit if a partner requires one.

### Stock Euler governance

**Decided (D12):** every hub's and escrow's `governorAdmin` is Euler's `GovernorAccessControlEmergency` (`evk-periphery` `96b83f8`), deployed directly, not through Euler's factory, which refuses a delay below 1 day (`../evidence/TenderlyAnalysis.md`, "Governance and listing batches"). It forwards governance calls by per-function role:

| Role | Holder | Allows |
| --- | --- | --- |
| Every governance function (`setLTV`, `setCaps`, `setHookConfig`, IRM, fees, flags, governor) | `MS_OPS` | Everything, instantly |
| `CAPS_EMERGENCY_ROLE` | Emergency Safe and freeze service | Lower supply or borrow caps only |
| `LTV_EMERGENCY_ROLE` | Emergency Safe | Lower a borrow LTV only; liquidation LTV and its ramp untouched |
| `HOOK_EMERGENCY_ROLE` | Emergency Safe | Disable all operations on a vault (catastrophe only; blocks repay and liquidation) |
| `setCaps` | `CapRiskSteward`, driven by the cap steward key | Raise or lower caps within a factor that recharges over time; set IRMs only from Euler's IRM factory |
| Admin of the governor itself | `MS_OPS` | Grant and revoke roles |

The emergency roles were verified to tighten only on Euler's own governor (B1, B3; `../evidence/TenderlyAnalysis.md`, "Governance and listing batches").

Whoever holds the governance roles holds every setting of every hub and escrow (verified from source at EVK `422bf24`):

- **LTVs:** any LTV within Euler's rules, including a liquidation-LTV cut with no ramp, which liquidates accounts at once.
- **Caps:** any cap. A raw cap of 0 means unlimited in EVK, so "closed" means the lowest finite cap (raw 1).
- **Hook config:** it can disable all operations on a vault and undo that with the same call, or install an arbitrary hook contract. Each vault has one hook slot.
- **Also:** interest rate models, interest fee, config flags, fee receiver, liquidation discount, and the vault's governor.
- **Router and adapter:** add, overwrite or delete any route; register or remove any base.

### Back-end keys

| Key | On-chain power | Bounded by |
| --- | --- | --- |
| Keeper key | Oracle `keeper` slot: push prices; `pauseAssets` | Breaker, cumulative cap and staleness **[v1]**. One KMS key with IAM limited to the keeper service (D14) |
| Freeze service keys | P1 `GUARDIAN_ROLE` and `CAPS_EMERGENCY_ROLE`; a request path to the keeper's `pauseAssets` | Tighten only **[P1]**, **[Euler]**. Never LTV or hook roles (D21) |
| Cap steward key | Raise or lower caps within the steward's factor; set factory IRMs | `CapRiskSteward` **[Euler]** |
| Deployer key | None after deployment | Renounces every role at hand-off |

The P1 `DENYLISTER_ROLE` is unassigned at launch. The risk engine proposes changes; the cap steward key executes bounded cap changes, and `MS_OPS` signs everything else after decoded, simulated review **[Policy]**.

### Pauses

| Need | Mechanism | Who | Instant | Side effects |
| --- | --- | --- | --- | --- |
| Stop new deposits of a name | Escrow supply cap set to current supply | Emergency Safe or `MS_OPS` | Yes (Safe signing time) | Withdrawals and liquidations unaffected |
| Stop new borrowing against a name | Borrow LTV lowered (to 0 if needed) | Emergency Safe or `MS_OPS` | Yes | At 0, every indebted account relying on that name freezes until it repays or adds collateral |
| Stop new borrowing in a hub | P1 guardian pause; or hub borrow cap to current borrows | Freeze service, Emergency Safe or `MS_OPS` | Yes | The guardian pause expires after at most `maxPauseDuration` unless renewed; flash loans blocked too |
| Stop pricing a name | Oracle `pauseAssets` | Oracle Safe, or keeper (D21 F1) | Yes | Accounts holding it freeze; recovery needs `adminSetPrice` plus a keeper push |
| Fix a wrong route or base | Router `govSetConfig`, adapter `unregisterBase` | `MS_OPS` | Yes | The name is unpriced until re-routed |
| Stop everything on a vault | Hook config: disable all operations | Emergency Safe or `MS_OPS` | Yes | Blocks repay and liquidation. On a hub it also **replaces P1 in the hook slot**; undoing it must re-install P1 with its ops |

Pauses other than the guardian's have no on-chain time limit; they last until reversed.

### If an address is compromised

- **Keeper key:** moves each price by up to the breaker per push and the cumulative cap per window; can pause every asset, wiping all prices. Revoked with `setKeeper` to the standby key; prices re-seeded with `adminSetPrice` (about 12M gas at 500 names).
- **Oracle Safe signers:** can set any price instantly. D21 pauses the asset (F1) and P1 on every hub for control changes (F2).
- **`MS_OPS` signers:** can do anything to the hubs, escrows, router, adapter and P1: change any LTV or cap, liquidate accounts by cutting liquidation LTVs, repoint any route, install a hook, unpause P1 and revoke the tightening keys.
- **Emergency Safe, freeze service:** can freeze caps, lower borrow LTVs (Emergency Safe only), pause P1 indefinitely by renewing, or disable vaults (Emergency Safe only). A denial of service, not a theft; `MS_OPS` revokes the role and restores settings.
- **Cap steward key:** can move caps by the steward's factor per charge interval. Bounded; `MS_OPS` revokes it.

Runbooks: `../production/Operations.md`, R4 to R6, R21 and R22.

### Risk limits and what enforces them

| Limit | Enforced by |
| --- | --- |
| LTV ceilings per class and band | **[Policy]** |
| LTV raises: ≤ 3 points per change, once per asset per week | **[Policy]** |
| Liquidation-LTV cuts: ≤ 5 points per call, ramp ≥ 72 h | **[Policy]** |
| Cap ceilings from exit depth | **[Policy]** |
| New borrowing per hub per window | **[P1]** |
| Cap changes by the back end: bounded factor per interval | **[Euler]** `CapRiskSteward` |
| Emergency changes can only tighten | **[Euler]** `GovernorAccessControlEmergency` |
| Borrow LTV ≤ liquidation LTV | **[Euler]** |
| All other hub, escrow, router, adapter and P1 changes need `MS_OPS`'s threshold | **[Safe]** |
| Escrows cannot be borrowed from | **[Euler]**: escrows have no oracle |

## Decisions

Parameters (D16, D18) and legal positions (D17) are recommendations for the production team, with their method and evidence, in `../production/`.

| ID | Decision |
| --- | --- |
| D1 | Closed markets: one rule. Push when a reliable price exists; otherwise the price goes stale |
| D2 | Revenue: interest fee and rate floor per hub. Euler's `ProtocolConfig` share is 0% on Arbitrum today; every hub needs a fee receiver |
| D3 | Unmodified OZ `ERC4626` wrappers only where a rebasing issuer has none |
| D4 | Issuers whose cash dividends land in the holder's balance or the escrow are not listed. Reality is listable: its dividends are paid outside the escrow to the depositor (withheld until Merkl supports Poppie's escrows, RE-9), which needs depositor disclosure |
| D5 | Listing by `MS_OPS`, instant |
| D6 | `adminSetPrice` by the Oracle Safe only, with an on-call signer rota |
| D7 | One oracle and one adapter |
| D8 | Issuer pause windows off-chain: the app and SDK block deposit and withdraw during published windows; the issuer's own pause enforces on-chain; the keeper skips paused names and pages on the second run |
| D9 | Liquidations by third parties. No onboarding with any issuer and no Poppie-run liquidator. For Reality, registered redemption needs KYB and is ruled out; third parties reach Reality's RFQ through aggregators without registration (RE-19). Thin liquidity is managed with caps, discounts, buffers and the reserve |
| D10 | Reality rTokens are the launch issuer (2026-12-01). Listing checks: `../production/Operations.md`, section 3.1 |
| D11 | Blocking price gates. The stock price must agree with an independent second source before the multiplier is applied; every multiplier step must be explained by the issuer's on-chain record plus a reviewed calendar. Either failing skips the name. Fails closed. A keeper with no second source configured refuses to start (amended 2026-12-11). Production contracts one or two real vendors (`../production/Keeper.md`, section 6) |
| D12 | Vault governance: `GovernorAccessControlEmergency`, deployed directly, with `MS_OPS` instant (no timelock), the tighten-only emergency roles and the cap steward |
| D13 | Oracle admin: a plain Oracle Safe, no timelock |
| D14 | Keeper slot: one keeper key in Google Cloud KMS, used only by the keeper service, one running process; failover by `setKeeper` to a pre-provisioned standby key. No keeper Safe or Zodiac Roles. A post-quantum `KeeperAccount` can replace the key later through one `setKeeper` (`KeeperAccount.md`) |
| D15 | Hub hook slot: the P1 hub guard on every hub; it carries the guardian pause. Escrows use the stock hook config `(address(0), OP_SKIM)` with no hook target |
| D16 | Origination fee: 0 bps at launch; P1's fee module is deployed at 0 |
| D17 | Sanctions beyond P1's borrow screening, account freezes and claims response are out of scope at launch. Counsel items: `../production/Operations.md`, section 6 |
| D18 | Risk appetite, LTVs and caps: method and evidence in `../production/Parameters.md`; final values are the production team's |
| D19 | Contract set (amended 2026-12-10): P1 on every hub at launch (hourly limit per hub; fee 0; flash off; debt cap off; borrow screening always on in P1's code), gated on P1's audit (POP-100). P2 (escrow guard) is parked; its code stays in `src/peripheral/capability/`. No other Poppie contracts |
| D20 | Hub topology (2026-12-11): one USDC hub per issuer; launch is one hub, the Reality hub. Classes and bands are per-name tiers inside a hub; an issuer's hub is split by band only on a recorded trigger ("Hubs") |
| D21 | Automated freeze (2026-12-11): the monitor freezes with no human step, using tighten-only powers. **F1, one asset:** an `AdminPriceForced` that matches no registered intent, or deviates from the keeper's market reference by more than the stock-gate tolerance, makes the keeper key `pauseAssets` that asset (through the keeper service, the key's only writer). The pause holds: only a keeper push within the breaker of the last price can unpause (fork-verified on instance C), and the keeper keeps an operator hold on every oracle-paused name until a person releases it. **F2, every hub:** an unregistered control change that removes that protection or points to a compromise (`setKeeper`, oracle admin transfer, threshold, staleness or anchor widening, router or adapter change, a hub hook change away from P1, a Reality beacon upgrade) pauses P1 on every hub and freezes the hub borrow cap where P1 is not the hook. Never automated: LTV cuts, the all-ops disable, any unpause or raise. Specification: `../production/Monitor.md`, section 5 |

## Known limitations

Accepted at launch:

1. **Reality's controls.** One beacon upgrades every rToken with no timelock; most of Reality's contracts are unverified; executions have been early, late and duplicated (RE-4, RE-7, RE-13, RE-14, RE-21). The keeper holds and pages on these (KEEP-24 to KEEP-29); the monitor freezes on an unplanned beacon upgrade.
2. **Gaps beyond the breaker are routine.** Each leaves a name stale until the Oracle Safe signs `adminSetPrice`; they cluster at Monday opens and earnings. An on-call signer rota is required (`../production/Operations.md`, section 5).
3. **`MS_OPS` holds all structural power** and is the governor's role admin and P1's admin. Users trust its signers; a compromised `MS_OPS` can revoke every tightening key.
4. **The Oracle Safe is fast but unbounded** (D13). D21 bounds continued damage, not the first transaction.
5. **One keeper key, one process** (D14). A stolen key can pause every asset (a denial of service).
6. **No per-account controls.** Accounts cannot be frozen, and funds cannot be seized or returned.
7. **Price coverage limits the listable set** to names with a Data Streams feed and a second-source quote.

## Expectations for integrators

- **Stale prices:** an account holding a name with a stale price cannot borrow, withdraw (if indebted) or be liquidated until the price is fresh. Names are not priced overnight or at weekends.
- **Price bounds:** prices are bounded per push and per window. A wrong push within those bounds, or any admin price write, goes live.
- **Pauses:** an oracle pause lasts until a re-seed and a keeper push; a P1 guardian pause lasts a set time and can be renewed; a vault-wide disable blocks repay and liquidation while active.
- **Hub guard (P1):** borrows go through P1's hook: a borrow above the hub's remaining hourly allowance reverts `LimitExceeded`, `borrow(max)` reverts `AllCash`, a guardian pause reverts `Paused`, and the borrower and receiver are screened. Repay, liquidation and withdraw are never hooked. Flash loans are off.
- **Origination fee:** none at launch.
- **Sanctions:** on-chain, P1 checks the borrower and receiver on every `borrow`; the rToken's and USDC's own lists apply. The app and SDK screen as well.
- **Changes:** tightening and risk raises both take effect immediately; there are no timelocks.
