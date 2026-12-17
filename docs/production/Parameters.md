# Parameters: recommended values, methods and calibration status

This document lists every parameter the production team must set for the Poppie v2 launch (one Reality hub with the P1 hub guard; D19, D20) and recommends a value or a method for each, with the reason, the evidence and how far it is calibrated. It covers the risk appetite (D18), hub settings, per-name LTVs and caps, oracle thresholds, keeper thresholds, P1 settings (D16), governance bounds and monitor thresholds. The design these parameters plug into is `../zeroContracts/Design.md` (launch configuration) and `../peripheralContracts/Design.md` (P1). Alert definitions are in `Monitor.md`, keeper requirements in `Keeper.md`, runbooks and checks in `Operations.md`.

Status: guideline for the production build; reference implementation: poppieOracle `script-lending/` and `script/arbitrum/` (deploy and listing scripts), oracleSystem branch `v2` at `5ba9cda` (keeper), test instance C (`deployments/arbitrum-c.json`).

The values live in the deployment manifest `deployments/arbitrum-prod.json` (null = Placeholder or undecided); this document gives the reasoning. Instance C's values are in `deployments/arbitrum-c.json`.

## 1. Scope and posture

- **These are recommendations.** Final values are the production team's. Each row gives a value or a method, the reason, and the evidence it rests on.
- **Placeholders on instance C are not recommendations.** C runs tiny caps and test values (for example `maxPriceAge` 24 h, LTV 50/60) so the soak can run on small funds. They are listed only where they show what was exercised.
- **Status per row:**

| Status | Meaning |
| --- | --- |
| **Calibrated** | Set from measured data that matches production conditions |
| **Recommended** | Reasoned from code, design and evidence; not yet measured against production data |
| **Placeholder** | Needs data before launch. The row names the data and the open ticket |

**No parameter is Calibrated yet.** The measured inputs so far (RFQ limits, pool depth, payout float, KEEP-18 second-source spread) are inputs to methods below, not calibrations. The calibration work left is collected in section 10.

**Order of work.** Risk appetite (section 2) comes first: every cap, limit and alert threshold derives from it. Immutable values (P1's `MAX_FEE_BPS` and `maxPauseDuration`, the cap steward's factor and interval) must be fixed before P1's audit (POP-100) or the deploy, since they can't be changed later.

## 2. Risk appetite (D18)

Five numbers, set by Poppie leadership with a risk reviewer (POP-43). Each is stated in dollars and, where useful, as a share of hub deposits; the smaller binds.

| Parameter | Meaning | Recommended method | Status |
| --- | --- | --- | --- |
| Loss reserve (target) | USDC in the Reserve Safe that repays bad debt (`CFG_DONT_SOCIALIZE_DEBT`) | Decide first, as the amount Poppie can commit up front. Seed it in full at launch; interest-fee income is too slow to build it (see "Revenue" below). Target: R3 = reserve ÷ max(R1 largest issuer, R2) ≥ 1 | Placeholder (POP-43) |
| `L_issuer` | Largest acceptable loss if one issuer's collateral is unbacked (R1) | Set `L_issuer` ≤ loss reserve, so R3 ≥ 1 holds by construction. Also ≤ a share of hub deposits that lenders are told about (suggest ≤ 10%) | Placeholder (POP-43) |
| `L_event` | Largest loss from one fast event before a freeze lands (R2) | A fraction of `L_issuer` (suggest 25–50%): a fast event is the likely way R1 is realised, and the hourly limit should cap it well below the full issuer loss | Placeholder (POP-43) |
| `T_freeze` | Alert-to-freeze time (R8) | ≤ 5 min for signals the monitor freezes on automatically (D21: keeper `pauseAssets`, P1 guardian pause); ≤ 30 min for signals that need an on-call human. Measured in drills | Recommended; drill data needed (POP-18, POP-78) |
| `C_account` | Largest single owner's share of hub debt (R7) | 20% (alert only). One owner's liquidation should not exceed one name's exit depth; at launch caps a 20% owner holds at most a few tens of $k of debt | Recommended (POP-43) |

**How every limit derives from them:**

| Limit | Derivation | Section |
| --- | --- | --- |
| Hub borrow cap | ≤ `L_issuer`, because R1 for an issuer is capped by its hub's borrowable cash (D20) | 3 |
| Per-name supply cap | min(exit-depth rule, the name's share of `L_issuer` ÷ borrow LTV) | 4 |
| P1 hourly limit | `L_event` ÷ (⌈`T_freeze` ÷ window⌉ + 1) | 7 |
| Loss reserve | ≥ max(R1, R2) (R3 ≥ 1) | this section |
| R1–R10 alert levels | 80% of each target alerts, 100% pages | 9 |

**Illustrative chain (not a recommendation of the dollar amounts):** reserve seeded at $250k → `L_issuer` = $250k → R1 at the exit-depth caps of section 4 (about $390k of collateral × 50% borrow LTV at the M1 ceiling ≈ $190k) is below `L_issuer`, so the exit-depth rule binds, not the appetite → `L_event` = $100k with `T_freeze` ≤ 1 h and a 1 h window gives a P1 limit of $50k per hour. At Reality's launch caps the exit rule, not the appetite, is likely to bind.

## 3. Reality hub settings

One hub at launch (D20). Every setting here is per hub; a later issuer's hub sets its own.

| Setting | Recommended | Reason and evidence | Status |
| --- | --- | --- | --- |
| Interest fee | 20% | Middle of the proposed 15–25% range (`../zeroContracts/Design.md`, "Hub settings"). EVK always allows 10–100%; below 10% needs Euler's `ProtocolConfig` (to confirm against EVK `422bf24`; see doubts). Euler's protocol share is 0% on Arbitrum today but can rise to 50% of the fee (B10) | Recommended (POP-43) |
| IRM (Kink) | Base (rate floor) 4%, kink at 80% utilization, 12% at the kink, 100% at full utilization | Rate floor in the proposed 3–5% range: lenders carry tail risk on a single long-tail issuer. Kink and the 100% end match C's model (C: base 2%, 10% at the kink, 100% at full; `arbitrum-c.json` `irm`), which keeps a lender run expensive for borrowers (R6). Calibrate the base and kink rate against Arbitrum USDC lending rates at launch | Recommended (POP-43) |
| Max liquidation discount | 15% at launch; ceiling 20% | Must cover the weakest listed name's exit: RFQ spread plus splitting a large sale over several trades, plus holding seized stock if the RFQ is closed (weekends until Reality's weekend session, about 2026-12-19; RE-19). Liquidations only happen while a name is priced, and the RFQ settles atomically (RE-20), so weekend holding applies only if a name is priced when the RFQ is not. C runs 15% (`arbitrum-c.json` `hubs[0].maxLiqDiscountBps`). Check: 1 − liquidation LTV ≥ discount + 99th-percentile gap (M1: 42% ≥ 15% + 27%) | Placeholder: needs a liquidator quote at size and weekend RFQ data (POP-70, POP-107) |
| Hub borrow cap | min(`L_issuer`, Σ over names of supply cap × price × borrow LTV) | Bounds R1 hard. With P1 the cap is no longer a rate limit, so it does not need daily raises; raise it with listings | Recommended; value from section 2 (POP-43) |
| Hub supply cap | Finite, about 2× expected lender deposits | Not a risk lever (R1 is bounded by the borrow cap); finite so a config error can't hide behind "unlimited" (`AmountCap` raw 0 means no cap) | Recommended |
| Liquidation cool-off | 1 s, as on C (`arbitrum-c.json` `hubs[0].liqCoolOffSec`) | Stock EVK protection against same-block price-and-liquidate; to confirm the EVK default | Recommended (to confirm) |
| Fee receiver | **Must be set.** Recommend the Reserve Safe until the reserve reaches target, then a revenue Safe | A hub with no fee receiver sends 100% of its interest fee to Euler (B10). Fees arrive as hub shares; convert them to USDC regularly so the reserve can repay quickly | Required; config check (POP-14) |
| Euler Earn | **No Earn vault at launch** | One hub: lenders deposit directly. Earn adds a contract set, its own timelock on new strategies and cap increases, and P1 cannot screen Earn depositors (it sees the Earn vault). Trade-off: lenders must move into Earn when a second hub launches, and Poppie forgoes a performance fee until then. Add Earn before the second hub (Earn accepts P1 hubs: `test-peripheral/fork/EulerForkChecks.t.sol`) | Recommended; product decision (POP-43) |
| Flash loans | Off (P1 `flashMode` 0) | D19. See section 7 | Recommended |

**Reference: BSC production today** (read on-chain 2026-12-11; USDT vault `0xf494…208F`):

| Setting | BSC (live) | Arbitrum recommendation | Note |
| --- | --- | --- | --- |
| Hubs | One USDT vault, about 40 Ondo collaterals | One USDC hub (Reality) | Same shape |
| Governance | `governorAdmin` and router `governor` are the Poppie Safe directly (2-of-3). The `GovernorAccessControlEmergency` and 24 h timelocks are deployed but not in the control path (since about 2026-11-04) | `GovernorAccessControlEmergency`, `MS_OPS` instant (D12) | BSC has no tighten-only emergency key in practice; Arbitrum adds one plus D21 |
| Hook | None (`hookConfig` = `(0, 0)`) | P1 | |
| Interest fee | 25% | 20% | |
| Max liquidation discount | 15% | 15% | Same |
| Liquidation cool-off | 10 s | 1 s | BSC script comment: "about 3–4 BSC blocks" |
| Caps | Supply 1M USDT, borrow 900k USDT | From the exit-depth rule (section 4) | BSC caps are far above BSC usage |
| IRM | Kink: 0% base, 5% at 80%, 200% at 100% | 4% floor, 12% at 80%, 100% at 100% | BSC has no rate floor |
| Fee receiver | Set: a 1-of-2 Safe `0xa6e8…EEf6` | Reserve Safe | |
| Earn | **None.** No vault from BSC's EulerEarn factory (`0xc456…0cb1`, 5 vaults) holds the USDT vault's shares; lenders deposit directly | See below | |
| Usage | About $108k supplied, $57k borrowed (52% utilization) | — | |

**Earn at launch: the option.** The recommendation above (no Earn until the second hub) follows BSC. Launching with Earn is reasonable if a second issuer is likely within months, because it avoids asking lenders to move later. If chosen:
- one Earn vault over the Reality hub, owner and curator `MS_OPS`;
- an Earn timelock ≥ 1 day on new strategies and cap raises (Earn's own; it is a lender protection and slows only loosening);
- lenders may still deposit into the hub directly;
- the monitor adds its Earn alerts (`Monitor.md`, section 4.7);
- the performance fee is a product choice (0–10% is typical), on top of the hub's interest fee;
- accept that P1's screening sees the Earn vault, not its depositors (Earn deposits are unscreened on-chain);
- the curator's allocation must respect P1: an Earn reallocation is a hub deposit or withdrawal, never a borrow, so the hourly limit does not apply to it.

Evidence that it works: Earn accepts a P1 hub as a strategy on an Arbitrum fork (`test-peripheral/fork/EulerForkChecks.t.sol`). Not yet tested: an Earn deposit through P1's hook end to end (POP-33).

**Revenue and the reserve.** At $200k of borrows, 10% average borrow rate and a 20% fee, the hub earns about $4k a year. The reserve cannot be built from fees at launch scale; it must be seeded. Route the interest fee to the reserve until it is at target.

## 4. Per-name LTVs and supply caps

### Class and band

**No Reality name meets the blue-chip criteria** (exit depth ≥ $1M at ≤ 2% slippage; `../zeroContracts/Design.md`, "Asset classes"). The largest RFQ limit is $96k per trade, and the four Uniswap pools lose 4.5–6.5% on a $5k sale (`../arbitrumTest/TenderlyAnalysis.md`, "POP-43: exit depth"). So every launch name is long tail, banded:

| Band | 90-day volatility | Ceiling borrow / liquidation LTV | Launch LTV (half the ceiling) |
| --- | --- | --- | --- |
| M1 | ≤ 60% | 50% / 58% | 25% / 29% |
| M2 | 60–90% | 45% / 52% | 22.5% / 26% |
| M3 | > 90%, or thin liquidity | 35% / 42% | 17.5% / 21% |

- **Volatility method (Recommended):** annualised standard deviation of daily close-to-close log returns of the underlying over 90 calendar days, from the primary price vendor. Recompute daily; promote after 30 days meeting a band, demote after 5 days failing (Design policy).
- **Liquidity override (Recommended):** a name whose weakest priced-session RFQ limit is $12k is M3 regardless of volatility; $24k is at most M2. The thin-liquidity clause of M3 needs a measurable trigger, and the RFQ limit is the only per-name exit figure Reality publishes.
- **Dividends (Recommended):** the liquidation buffer (1 − liquidation LTV) must also exceed the largest expected dividend, since a Reality dividend is a permanent ex-date price drop (RE-9, KEEP-27).
- **Step-up:** raise by ≤ 3 points per change, once per name per week; cut liquidation LTV by ≤ 5 points per call with a ramp ≥ 72 h (Design, "Risk limits"). From launch LTV to the M1 ceiling takes about nine weeks.
- **Status:** ceilings and the half-ceiling start are Recommended; band assignments are Placeholder until the 90-day volatility and weekend-gap data are pulled for the phase 1 names (POP-43, POP-98).

### Supply caps: the exit-depth rule

**Rule (Recommended; inputs Placeholder):**

```
RFQ depth    = min(per-trade RFQ max in the weakest priced session,
                   payout float ÷ N)
exit depth   = RFQ depth + Uniswap pool depth at ≤ 5% loss (≤ 2% for blue chip)
supply cap   = 10% × exit depth (long tail; 20% for blue chip), in USD
```

- **Weakest priced session:** the smallest RFQ limit among the sessions the keeper prices. With today's vendors overnight is not priced (D11), so take the minimum over pre-market, regular and after-hours. Limits are not the same in every session for every name (rINTC below).
- **Payout float:** Reality's RFQ pays USDC from one EOA (`0x0c4d…431e`). Use the 30-day low, $249,382 (2026-11-19; `TenderlyAnalysis.md`). Re-read it when caps are set. Replace `float ÷ N` with `(float + refill within the liquidation window) ÷ N` once Reality states the refill speed (POP-107).
- **N:** the number of names that could be liquidated at once. Recommended: the number of names with debt in the largest correlated group (section "Concentration"), or 10 if that is unknown. Reality says the RFQ is hedge-based and absorbs repeated trades (RE-21), but the USDC still comes from one float, so a market-wide drop competes for it.
- **Pool depth:** only rAAPL, rCRCL, rHOOD and rSPCX have usable pools (Uniswap v4 adds nothing; `TenderlyAnalysis.md`, item 1). Interpolated from the sell simulations at block ~532.21M: at ≤ 5% loss about $5.6k (rAAPL), $3.8k (rCRCL), $4.1k (rHOOD), $4.9k (rSPCX); at ≤ 2% about $1.3–2.3k.
- **Units:** escrow caps are in token units. Convert the USD cap at the current price, and re-set it through the cap steward when the price moves more than 20% or weekly (`AmountCap` has about two significant digits; rounding: POP-14).
- **Also bound by appetite:** cap ≤ the name's share of `L_issuer` ÷ borrow LTV (section 2).

**Worked example** (rows from `../issuerResearch/data/reality/rfq-limits-2026-12-10.csv`; float $249,382):

| Name | RFQ limit pre / regular / after / overnight | Weakest priced | Pool ≤ 5% | Exit depth, N = 1 | Cap, N = 1 | Exit depth, N = 10 | Cap, N = 10 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rAAPL | $96k / $96k / $96k / $96k | $96k | ≈ $5.6k | $101.6k | **$10.2k** | $24.9k + $5.6k = $30.5k | **$3.1k** |
| rNVDA | $96k / $96k / $96k / $96k | $96k | none | $96k | **$9.6k** | $24.9k | **$2.5k** |
| rINTC | $24k / **$96k** / $24k / $24k | $24k | none | $24k | **$2.4k** | $24k | **$2.4k** |
| rCRCL | $48k / $48k / $48k / $48k | $48k | ≈ $3.8k | $51.8k | **$5.2k** | $28.7k | **$2.9k** |
| rRGTI | $12k / $12k / $12k / $12k | $12k | none | $12k | **$1.2k** (M3) | $12k | **$1.2k** |
| rUSO | inactive in every session | — | — | — | **not listable** (PTP, RE-21) | — | — |

Across the 83 listable names (84 listed by Reality, less rUSO), total collateral at cap is about **$387k at N = 1 and $198k at N = 10**. At launch LTVs (about 25%) that is roughly $50–100k of borrowing for the whole hub. **The rule gives a small hub.** That follows from 10% of one trade's worth of exit per name; it is the intended conservatism while no liquidator has shown a quote at size (POP-70). Levers that would justify larger caps, each needing evidence: a stated float refill rate; a third-party liquidator quote at the per-trade maximum; repeated trades counted within the liquidation window (Arbitrum shows runs of 4 sells in 15 s and 14 in 264 s, `TenderlyAnalysis.md`); or Reality committing as a backstop buyer.

### Concentration

- **Rule (Recommended):** no correlated group above 30% of the hub's collateral value at cap. Groups: GICS sector for single stocks, plus "names that gap together" defined as pairwise 90-day daily-return correlation ≥ 0.7, plus sector ETFs and leveraged products assigned to the group of their holdings.
- **Worked check at the caps above:** semiconductors (rNVDA, rMU, rSNDK, rSKHY, rAMD, rINTC, rTSM, rAVGO, rARM, rSMCI, rQCOM, rMRVL, rASML, rSMH) are about 22% of collateral at cap with N = 1 (18% with N = 10); crypto-linked names (rMSTR, rCOIN, rBMNR, rCLSK, rIREN, rCRCL, rHOOD, rGLXY, rBLSH, rSTRC, rRGTI) about 10–13%. Both pass; semiconductors are the group to watch as caps grow.
- **Per-stock across issuers:** when a second issuer's hub lists the same stock, the two caps together stay within one stock's limit. Not binding at launch.
- **Status:** Recommended; group membership needs the correlation data (POP-43).

## 5. Oracle thresholds per asset

Set by the Oracle Safe with `configureAssets` and `setAssetThresholds`; `maxPriceAge` and `anchorWindow` are global with per-asset overrides (`PoppieEulerOracle`, A2, A3, A5).

| Parameter | Recommended | Reason | Status |
| --- | --- | --- | --- |
| Per-push breaker, blue chip | 20% | Design proposal. Rejects any split-sized mis-push above 1.25:1 (A2: strict `>`, so exactly 20% passes) | Recommended; none listed at launch |
| Cumulative cap, blue chip | 30% | Design proposal | Recommended |
| Breaker, long tail | M1 30%, M2 35%, M3 40% | Design range 30–40% by band. Wider than blue chip because long-tail names gap further, and every gap above the breaker leaves the name stale until the Oracle Safe signs `adminSetPrice` | Placeholder: gap data (POP-43, POP-98) |
| Cumulative cap, long tail | M1 40%, M2 45%, M3 50% | Design range 40–50%. Bounds the drift a stolen keeper key can push per anchor window | Placeholder: gap data |
| Breaker while a split is pending | Below 1 − 1/r for ratio r, set when the registry action is created (about 3 days ahead, RE-2), restored after the split | A 3:2 split mis-push is −33%, which a 35–40% breaker passes. The keeper holds Reality names across the gap (KEEP-24), so this is a second line. Tightening is an Oracle Safe call | Recommended |
| `maxPriceAge` (global) | 1 h | Design: every name goes stale within an hour when no checked price exists. With the 30-minute push cadence, one missed run leaves the name at the edge; if the soak shows stale flaps from single missed runs, raise to 75 min. C runs 24 h for soak convenience (`arbitrum-c.json` `oracle.maxPriceAge`) | Recommended; check against POP-98 soak |
| `maxPriceAge` per-asset override | None at launch | Only for names whose feed covers fewer sessions | Recommended |
| `anchorWindow` | 24 h | One trading day. The anchor rotates to the accepted price each window (A3), so a stolen keeper key drifts at most the cumulative cap per day. Same on C (`arbitrum-c.json` `oracle.anchorWindow`) | Recommended |

**Calibration method (for POP-43):**

1. For each phase 1 underlying, take at least two years of prices at the keeper's cadence in priced sessions (04:00–20:00 ET with today's vendors), plus daily closes. Instance C's live Data Streams record (POP-98) gives recent gap frequency; a vendor history (POP-84) gives the long tail.
2. Compute the move between consecutive priced observations, which includes the overnight gap (20:00–04:00 ET, unpriced), the weekend gap (Friday 20:00 to Monday 04:00 ET), earnings days and ex-dividend drops. Separately compute the largest move within any 24 h window.
3. Per band, set the breaker at the 99.5th percentile of the consecutive-observation move, and the cumulative cap at the 99.5th percentile of the 24 h move, both rounded up to 5 points.
4. Check the workload: expected `adminSetPrice` calls per week = Σ over names of P(move > breaker) × observations. Keep it within what the Oracle Safe's on-call rota can sign (suggest ≤ 3 a week). If it is higher, widen the breaker or delist the gappiest names.
5. Check the downside: a wrong push at the breaker on the largest name, times its cap and borrow LTV, must stay within the P1 hourly limit's share of `L_event`.
6. Splits: verify the band breaker against every ratio on the corporate-action calendar; where 1 − 1/r ≤ breaker, the pending-split tightening above applies.

## 6. Keeper thresholds

The production keeper must implement these checks (`Keeper.md`). Values are those of the reference implementation unless the row says otherwise.

| Parameter | Recommended | Reason and evidence | Reference | Status |
| --- | --- | --- | --- | --- |
| Stock-gate tolerance, regular hours | 2% | KEEP-18 (Yahoo vs Nasdaq, 7,601 pairs): 99th percentile 0.17%, max 0.82%. 2% leaves room for vendor noise and still catches a wrong feed or decoding error. D21 reuses this tolerance to judge an `AdminPriceForced` against the market reference | `pkg/gates/stock.go:62-71` | Placeholder: calibrate on the contracted vendors (POP-84) |
| Stock-gate tolerance, extended hours | 3%, then per name by liquidity | KEEP-18: 99th percentile 1.4%, max 6.6% (6,361 pairs). A flat 3% blocks thin names on noise. Method: per name, the 99.9th percentile of \|vendor − primary\| / primary over two weeks of shadow recording, floored at 2% and capped at 5% | same | Placeholder (POP-84) |
| Stock gate, overnight | Not priced | No vendor quotes overnight (KEEP-18); an uncovered session is a planned skip. Add only with a source that covers it | same | Recommended |
| Second-source quote max age | 5 min regular, 15 min extended | A quote older than one keeper interval in regular hours is not a check of the current price; extended-hours quotes update less often | `stock.go:67-69` | Placeholder (POP-84) |
| Data Streams report age | 10 min | Report must be recent; kept alongside the mid check | `pkg/config/config.go:65` | Recommended |
| Data Streams mid staleness | 5 min regular, 15 min extended, 15 min overnight | Chainlink's 24/5 guide: use `lastSeenTimestampNs`, since a report can be fresh while its mid is frozen (POP-108) | `config.go:71-73` | Placeholder: one-week watch on C, 2026-12-10 to 12-17 (POP-108) |
| Data Streams max spread, (ask − bid) / mid | 1% regular, 3% extended, 5% overnight | Guide recommends a spread check, especially overnight where one venue dominates. Not applied when bid or ask is 0 | `config.go:78-80` | Placeholder (POP-108) |
| Regular-open grace | 10 min | The regular feed can carry the previous close for seconds to minutes after 09:30 ET; inside the grace this is a planned skip (`regular_open_pending`), after it `mid_stale` | `config.go:86` | Placeholder (POP-108) |
| Sequencer grace | 20 min | After an Arbitrum sequencer restart, users get time to repay or add collateral before liquidations resume (KEEP-17) | `config.go:195` | Placeholder: confirm against Arbitrum outage history (POP-77) |
| Halt streak | 3 failed runs | Three run-level failures in a row (RPC, signer, no chunk landing, keeper mismatch, low balance, unreadable state) trip the latch; per-name failures never count (KEEP-8) | `config.go:132` | Recommended |
| Skip page streak | 2 runs | A name skipped twice in a row in a priced session for an unplanned reason pages (about 30 min); planned skips reset the count (KEEP-12, KEEP-21) | `config.go:200` | Recommended |
| KMS sign timeout | 15 s | The KMS client retries outages for up to 60 s per call, most of a 110 s run (KEEP-9). 15 s fails fast and clearly | `config.go:109` | Recommended (POP-77) |
| Run timeout | 110 s | Well under the 30-minute cadence; the 71-name run took 36 s with fakes (KEEP-16). Re-measure at the production name count; must stay above the p99 run time | `config.go:137` | Recommended; re-measure (POP-77) |
| Push attempts / retry base | 3 / 2 s | In-process retries of transient failures before a run fails | `config.go:140,143` | Recommended |
| Keeper balance floor (refuse to push) | 0.01 ETH | A run at 71–83 names costs about 0.0001 ETH (KEEP-16), about 0.005 ETH a day at 48 runs. The floor must also leave gas for a D21 emergency `pauseAssets` during a gas spike. Reference uses 0.005 ETH | `pkg/chains/arbitrum.go:26` | Recommended |
| Keeper balance warning | 0.05 ETH | About ten days of runs at launch scale. Scale both with name count: warning ≈ 14 days of runs, floor ≈ 2 days at 5× gas | `arbitrum.go:25` (0.02) | Recommended |
| Max assets per push transaction | 100 | Chunking limits a bad entry's blast radius (A1); 500 assets fit one transaction (A7) but simulation and partial failure favour chunks | `arbitrum.go:29` | Recommended |
| Reality: `split_regime_pending` page | 2 h after the ex-date open | Equity sources normally switch by then (KEEP-24) | `pkg/issuers/reality/gate.go:112` | Recommended |
| Reality: unexecuted action page | Effective time + 4 h | Executions landed 1.5–3.5 h after 07:00 UTC (RE-13) | `gate.go:111` | Recommended |
| Reality: step match tolerance | 0.1% | Step vs registry action and calendar ratio (KEEP-25) | `gate.go:113` | Recommended |
| Reality: execution window / scan lookback | 120 days / 125 days | Registry allows execution up to 120 days after the date (RE-20); page if it changes (`reality_execution_window_changed`) | `gate.go:115`; `issuer.go:154` | Recommended (mirrors Reality's setting) |
| Monitor stale warning / breaker warning | 80% of `maxPriceAge` / 70% of the breaker | Early warning before a name goes stale or a push is rejected | `config.go:146,150` | Recommended |

## 7. P1 hub guard

Constructor arguments are immutable (`HubGuardStorage.sol:63-76`); per-hub settings go through `setHub(hub, limit, window, feeBps, feeReceiver, flashMode)` (`HubGuard.sol:98-115`). Configure the hub in P1 before installing the hook: an unconfigured hub reverts every hooked operation (`NotHub`).

| Parameter | Recommended | Reason | Status |
| --- | --- | --- | --- |
| Window | 1 h (`3600`) | Long enough that normal borrowing is not split into many windows; short enough that `L_event` maps to a limit users don't hit. C runs 1 h | Recommended |
| Hourly limit (per hub) | `L_event` ÷ (⌈`T_freeze` ÷ window⌉ + 1); and above the observed peak hourly net borrowing | The window is fixed and restarts at the first batch after it expires (`HubBorrowLimit.sol:32-35`), so an attacker can borrow a full limit at the end of one window and another at the start of the next: up to 2× the limit within seconds (POP-33, A13). With `T_freeze` ≤ 1 h, the limit is `L_event` ÷ 2. Net borrows only; interest is not counted. C runs $10 | Placeholder: `L_event` and `T_freeze` (POP-43); peak demand after launch |
| `maxPauseDuration` (immutable) | 7 days | Each guardian pause is at most this long and can be renewed with no cooldown (`HubGuardianPause.sol:22-31`); only `MS_OPS` unpauses early. A long maximum costs nothing (renewal is unbounded anyway) and keeps a D21 freeze from lapsing over a long weekend if the freeze service stops. The monitor should pause for 72 h at a time and renew while the condition holds. C runs 1 day | Recommended; fix before the audit (POP-50, POP-100) |
| `MAX_FEE_BPS` (immutable) | 100 (1%) | Upper bound on any hub's origination fee, forever. 1% is above common DeFi origination fees, leaves room to enable the fee later, and bounds what a compromised `MS_OPS` can add to each new borrow. C runs 100 | Recommended; fix before the audit (POP-50, POP-100) |
| Origination fee (`feeBps`) | 0 at launch (D16) | An enforced fee makes every borrow batch a fee borrow (`FeeShort` otherwise), which breaks direct callers and integrators; revenue should rest on the interest fee. With `feeBps` 0 the fee receiver may be zero. If the SDK charges a fee, it is unenforced and direct callers skip it; recommend 0 there too until the fee is enforced in P1 | Recommended (POP-43) |
| Flash mode | Off (0) | D19. Capital-free liquidation may not need hub flash loans: an EVC batch defers the liquidator's account check to the end, so liquidate, redeem, sell to the RFQ and repay can run in one batch (to confirm on a fork, POP-70). Turn on with `setHub` if liquidations lag (R5, liquidatable-for-N-minutes alert). `OP_FLASHLOAN` must stay in the hook mask, or flash loans are on regardless of `flashMode` | Recommended |
| Debt cap | Off (0) | Per sub-account, not per EVC owner, so easy to split around (`HubDebtCap.sol`). R7 stays an alert | Recommended |
| Sanctions oracle (immutable) | Chainalysis on Arbitrum, `0x40C5…C8fb` | Same list xStocks uses. It is immutable in P1, so a broken or reverting oracle blocks borrows (and screened deposits) until the hook is removed or P1 redeployed. Confirm the oracle's upgradeability and owner before deploy | Recommended (to confirm) |
| Hook mask | `BORROW | FLASHLOAN | VAULT_STATUS_CHECK` at minimum; plus `DEPOSIT | MINT | SKIM` if lender screening is wanted (C: 20579, all six) | Never repay or liquidation | Recommended; lender screening decision in POP-55 |

**Screening note.** P1 screens the borrower's EVC owner and the receiver on every `borrow`; this can't be switched off in code (`HubGuard.sol:55-57`). It also screens lender `deposit`, `mint` and `skim` whenever those operations are in the hub's hook mask (`HubGuard.sol:68-78`). C hooks them (`arbitrum-c.json` `hubs[0].hookOps`), so lenders are screened on C. Whether launch hooks them is a legal choice (POP-55): dropping them leaves mask 20544. Earn depositors and hub share transfers are never screened by P1.

## 8. Governance bounds

### Cap steward (`CapRiskSteward`, evk-periphery `96b83f8`)

Each `setCaps` call may move each cap by at most a factor that recharges linearly from 1 to `MAX_ADJUST_FACTOR` over `CHARGE_INTERVAL` since the vault's last steward change, both up and down (source read 2026-12-11). Repeated small calls compound, so over a time T a key can move a cap by at most about exp((`MAX_ADJUST_FACTOR` − 1) × T ÷ `CHARGE_INTERVAL`).

| Parameter | Recommended | Reason | Status |
| --- | --- | --- | --- |
| `MAX_ADJUST_FACTOR` (immutable) | 1.25e18 | Routine growth toward the exit-depth caps and price-driven token-cap updates (section 4) fit within 25% per interval. A stolen steward key then moves a cap by about 9% in a day, well inside `T_freeze` | Recommended (POP-50) |
| `CHARGE_INTERVAL` (immutable) | 3 days | Caps track exit depth and prices, which change slowly; with P1 the steward no longer needs daily borrow-cap raises | Recommended (POP-50) |

The steward cannot enforce Poppie's policy ceilings (no on-chain exit-depth cap). The monitor must alert on any cap above its policy ceiling. Emergency tightening goes through `CAPS_EMERGENCY_ROLE`, not the steward.

### Safes

| Safe | Recommended threshold | Reason | Status |
| --- | --- | --- | --- |
| `MS_OPS` | 3-of-5 | Design. Holds every vault, router and adapter power (D12) | Recommended |
| Oracle Safe | 3-of-5, no signer shared with `MS_OPS`, signers in at least two time zones | Unbounded instant price power (D13). BSC runs 2-of-3; the higher threshold is worth the cost because D21's automatic `pauseAssets` covers speed only for forced prices, and the on-call rota (D6) must still reach three signers within the `adminSetPrice` workload of section 5. Reality's own beacon and admin Safes share a signer (RE-7): avoid that | Recommended (POP-50) |
| Reserve Safe | 3-of-5 | Holds funds; its one routine action (`repay` of bad debt) is not urgent to the minute | Recommended (POP-50) |

**Governor deployment.** Euler's governor factory on Arbitrum refuses a timelock delay below 1 day (`../arbitrumTest/TenderlyAnalysis.md`, "POP-14"). D12 has `MS_OPS` act instantly, so deploy `GovernorAccessControlEmergency` directly rather than through the factory, or accept a 1-day delay on non-emergency vault changes (POP-50).

## 9. Monitor thresholds

The catalogue is in `Monitor.md`. The parameters it needs from here:

| Alert | Recommended threshold | Status |
| --- | --- | --- |
| R1–R10 | Alert at 80% of target, page at 100%, every run | Recommended (Design) |
| R5, liquidatable debt ÷ exit depth | Alert above 0.5, page above 1 | Recommended (Design) |
| Account liquidatable for N minutes in a priced session | Alert at 30 min (one keeper cycle past the push that made it liquidatable), page at 2 h | Recommended; tune after launch |
| RFQ payout float (`0x0c4d…431e`) | Alert below the float used to size caps ($249k today); page below the largest per-trade limit of any listed name with debt ($96k) | Recommended |
| Cap or LTV above its policy ceiling | Page | Recommended |
| P1 hourly limit used | Alert at 80% of the limit in a window | Recommended |
| USDC peg | Alert at a 2% move | Recommended (Design) |

## 10. What calibration is still needed and from where

| Parameter(s) | Data needed | Source | Ticket |
| --- | --- | --- | --- |
| `L_issuer`, `L_event`, `C_account`, reserve size | Leadership decision; reserve funding commitment | Poppie leadership, risk reviewer | POP-43 |
| `T_freeze` | Measured alert-to-freeze times | Drills of the D21 freeze and the on-call rota | POP-18, POP-78 |
| Breakers, cumulative caps, band assignments | Weekend, overnight, earnings, split and dividend gaps; 90-day volatility | Instance C soak (live Data Streams), vendor history | POP-98, POP-84, POP-43 |
| Supply caps | Payout float refill speed; third-party quote at the per-trade max; weekend RFQ limits and float (session from about 12-19) | Reality; `script/arbitrum/tenderly-exit-depth.py` and `reality-api-snapshot.py` reruns | POP-107, POP-70 |
| Max liquidation discount | Liquidator quote at size, RFQ spread vs oracle price, weekend RFQ behaviour | Fork liquidation plus RFQ at size; Reality | POP-70, POP-107 |
| Stock-gate tolerances, quote max age | Shadow recording of the contracted vendors against Data Streams, per session and per name | Contracted vendors (Alpha Vantage, Polygon/Massive candidates) | POP-84 |
| Data Streams mid staleness, spread, open grace | One week of mid age and spread per session, including the 20:00–21:00 ET overnight pause | Instance C keeper logs | POP-108 |
| Sequencer grace, run timeout, balance thresholds | Arbitrum outage history; production run time and gas at the launch name count | Production keeper on a fork | POP-77 |
| Interest fee, IRM | Arbitrum USDC lending rates; borrower demand | Market data at launch | POP-43 |
| P1 hourly limit | `L_event`, `T_freeze`; peak hourly borrowing | Section 2; launch data | POP-43 |
| `MAX_FEE_BPS`, `maxPauseDuration` | None: a decision, but immutable | Must be fixed before the P1 audit | POP-50, POP-100 |
| Steward factor and interval, Safe thresholds | None: a decision | — | POP-50 |
| Lender screening (hook mask) | Legal position | Counsel | POP-55 |
| Concentration groups | Pairwise return correlations | Vendor history | POP-43 |
