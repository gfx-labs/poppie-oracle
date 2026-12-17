# Tenderly on-chain analysis (2026-12-11)

On-chain checks for POP-70, POP-43, POP-78, POP-14, POP-18 and POP-98. Nothing was broadcast. The work used Tenderly simulations and simulation bundles in the personal project `getty/poppie` (REST API, `TENDERLY_ACCESS_KEY` in `.env`), plus one local anvil fork where state had to persist. No VNet was used: the Nodes allowance is full, and simulations draw on the separate simulation quota. Raw results: `docs/arbitrumTest/data/tenderly/`. Simulation IDs open at `https://dashboard.tenderly.co/getty/poppie/simulator/<id>`.

## Tools (poppieOracle `script/arbitrum/`)

| Script | What it does | Rerun when |
| --- | --- | --- |
| `tenderly.py` | REST client: `simulate`, `bundle`, state overrides (USDC and rToken balances, rToken allowances, Safe threshold, code), per-step timestamps | Library |
| `reality-pools.py` | Every Uniswap v3/v4 pool holding a listed rToken, with live state | Before setting caps |
| `reality-rfq-sells.py` | Every Reality RFQ fill (buy or sell) in a set of names, classified by route and sender | Monthly; before go/no-go |
| `rfq-liquidation-fork.py` | Liquidation on instance C plus a real RFQ sell in one transaction; anvil fork (default) or `--tenderly` bundle | After a Reality upgrade |
| `tenderly-exit-depth.py` | Pool sell simulations at $1k–$96k, the RFQ per-trade limits, and the RFQ payout float | Before setting caps (POP-43) |
| `tenderly-alert-fixtures.py` | 18 staged admin and issuer events, with their logs, as monitor fixtures | When the monitor is built (POP-78) |
| `tenderly-gov-checks.py` | B1/B3 on C's hub, with Euler's governor deployed through Euler's own factory | Before the launch deploy (POP-14) |
| `tenderly-safe-presign.py` | Simulates a Safe batch through the real Safe path before signing | Every Safe transaction (POP-18 runbook) |
| `tenderly-dryrun.py` | Simulates a sequence of EOA transactions as one bundle | Before each live stage on C (POP-98) |

**Tenderly gotchas found (both handled in `tenderly.py`):**
- **State-override keys must be EIP-55 checksummed.** Tenderly carries bundle state under checksummed addresses. An override keyed in another casing is kept as a separate entry and re-applied on later steps, so a read after a write returned the override value (sims `cee059f0`, `7c766fbe`).
- **Bundle steps at a fixed block share one timestamp.** That trips EVK's liquidation cool-off (`E_LiquidationCoolOff`). Fix: set a per-step `block_header.timestamp`.
- **anvil has no Arbitrum precompiles.** Reality's mint/redeem manager calls `ArbSys(0x64).arbBlockNumber()`, so on anvil the RFQ leg dies with `InvalidFEOpcode`. The fork script installs a stub (`ArbSysStub` in `Batch7702.sol`). Tenderly simulates the real precompile.

## POP-70: exit route

**1. Uniswap v4 adds no exit.** 332 v4 pools hold listed rTokens; 62 have in-range liquidity. All of those charge 32–95% fees or quote spoofed tokens ("USDT" `0xad88…`, "wUSDC" `0x0ff7…`), and none of the USDC/USDT0 pools is live. The 5,187 PoolManager transfers seen earlier are spam. The only usable pools are the four v3 USDC pools (rAAPL, rCRCL, rHOOD, rSPCX). Data: `pools-2026-12-11.json`.

**2. RFQ quotes are bound to their taker.** Replaying a real sell's router call (371 rNVDA, `0x4cb3…d09e`) at its block succeeds from the original seller (sim `755bd6a2`). From any other address it reverts `InvalidSigner()` in `0x4476…cec3`, a contract the router calls (sim `6ddc9dd6`). So a liquidator needs its own quote, requested for its own address.

**3. Third parties already sell into the RFQ atomically, from contracts.** 4,323 RFQ fills in 18 names (1,829 sells, 2,494 buys; `rfq-fills-2026-12-11.json`):

| Route | Sells | Buys |
| --- | --- | --- |
| Pool ↔ RFQ arbitrage contracts (3 operators), called by EOAs | 1,599 | 2,071 |
| Other contracts | 64 | 183 |
| EIP-7702 wallets calling themselves (Reality's app, likely) | 95 | 71 |
| Direct calls to the RFQ router | 12 | 56 |
| 0x | 3 | 2 |
| CoW | 0 | 22 |
| Unresolved (transaction not returned by the RPC) | 56 | 89 |

The arbitrage contracts belong to three independent operators: `0xdabb…b9c5` (10-27 to 11-17), `0xbabe…f073` (two contracts, 11-09 to today) and `0xa8b5…4ea1` (11-27 to 12-10). They trade only the four pooled names. Example: `0x1afa…2610` takes 3.78 rCRCL from the v3 pool by flash swap, sells it through the RFQ (manager burn, payout EOA pays 202.56 USDC), repays the pool and keeps 0.53 USDC. So:
- **(a) A contract can be an RFQ taker and sell in its own transaction**, not only Reality's app wallets.
- **(b) The pools are kept in line with the RFQ by bots.** A liquidator's pool sale is arbitraged back within minutes, but the liquidator still takes the pool's slippage (see POP-43).

**4. One-transaction liquidation plus RFQ sale: passes.** The test takes real sell `0x4f67…5c31` (13.9965 rNVDA → USDC by EOA `0x3539…0455`, 12-10 10:49 UTC). Before it, a position on instance C (stage S0, block 532,021,411) is made liquidatable with `adminSetPrice` (−70%). Then, in **one transaction from the seller**, with batch code at its address standing in for an EIP-7702 wallet:
1. an EVC batch: enable controller and collateral, `liquidate`, `repay(max)`, `disableController`, `redeem(max)` of the seized escrow shares;
2. `approve(router)`;
3. the original RFQ call.

The seller started with exactly *quote − seized*, so the sale needed the seized tokens. Results:
- **anvil:** passes, 1,037,982 gas. The seller ends with +1,859.72 USDC (1,860.40 from Reality's payout EOA, minus the 0.68 repaid) and 1e-8 rNVDA dust.
- **Tenderly bundle** (real precompiles): identical result. One-transaction sim `0a072771`; final balances in sims `02165563` and `500acd7f`.

What it proves: nothing in EVK, P1, the escrow or Reality's RFQ stops a liquidator from liquidating and selling into the RFQ in one transaction, given a quote for its own address. **What it does not prove:** that a third party can get such a quote at size. The quote API is off-chain and may be geo-blocked; the three arbitrage operators evidently get quotes for small sizes.

**5. A third party liquidated on C with no capital (live, 2026-12-11).** Tx `0x135efb0f…714d` (`Instances.md`), from contract `0x139A…E45A` (unverified, EOA `0xEFd5…7340`; it also trades Euler, Pendle, Cozy and WePiggy positions). In one transaction it took the debt (0.500001 USDC), redeemed the seized escrow shares to rAAPL, sold them in the v3 rAAPL/USDC pool (0.590230 USDC) and repaid. No flash loan and no USDC of its own: EVC defers the account check to the end of the batch, so the sale pays the repayment. It acted within seconds of the position becoming liquidatable, at a $0.09 profit.

**6. The RFQ is reachable at size through CoW, with no onboarding (2026-12-17 22:15 UTC, after-hours session).** CoW quote API (`api.cow.fi/arbitrum_one/api/v1/quote`, sell rToken for USDC, any `from`; quotes only, nothing executed). Loss is against C's oracle price (`docs/issuerResearch/data/reality/cow-quotes-2026-12-17.json`; limits `rfq-limits-2026-12-17.csv`):

| Name | RFQ per trade | 98% of the limit | Above the limit |
| --- | --- | --- | --- |
| rAAPL | $96k | 0.42% | falls to the pool (−48%) |
| rNVDA | $96k | 0.44% | no fill (−93%) |
| rTSLA | $96k | 0.26% | no fill (−93%) |
| rHOOD | $48k | 1.06% | falls to the pool (−37%) |
| rMSTR | $48k | 0.56% | no fill (−87%) |
| rCOST | $12k | 0.32% | no fill (−59%) |
| rEBAY | $12k | 1.01% | no route |

Up to the per-trade limit, a CoW order fills at about 1% or less off the oracle; one order past it does not. This is a two-step exit (seize, then sell in a CoW batch), so the liquidator repays the debt first from its own USDC. Not tested: an executed fill at size, repeated orders in a row, the overnight and weekend sessions.

## POP-43: exit depth

Pool sells simulated at block ~532.21M (`exit-depth-2026-12-11.csv`). Loss is against C's oracle price:

| Name | $1k | $5k | $12k | $24k | $48k | $96k | RFQ per trade (all sessions but off-hours) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rAAPL | 0.8% | 4.5% | 10.4% | 19.0% | 32.0% | 48.6% | $96k |
| rCRCL | 1.5% | 6.5% | 14.1% | 24.7% | 39.5% | 56.6% | $48k |
| rHOOD | 1.3% | 6.1% | 13.5% | 23.7% | 38.3% | 55.4% | $48k |
| rSPCX | 1.2% | 5.1% | 11.3% | 20.1% | 33.4% | 50.1% | $96k |

- The "about $190k" pools are **shallow at the price**: a $5k sale loses 4.5–6.5%. As an exit they are worth about $1–3k per name per block (before arbitrage refills them).
- **The RFQ is the exit.** Its per-trade limits are 10–40× larger than what the pools absorb at under 5% loss.
- **RFQ payout float** (`exit-depth-2026-12-11-payout.json`): 314,661 USDC now. Its 30-day low was 249,382 (11-19). The largest one-hour outflow was 57,712 (the 371 rNVDA sale). It was topped up twice (≥ $50k) from `0x629b…2f`.
- **Repeated trades** (`script/arbitrum/reality-rfq-bursts.py`, added 12-11 after Reality's answer, RE-21). Reality says the RFQ is hedge-based, not inventory-based, so it absorbs repeated trades at the per-trade limit ("10 in a row"; "millions" of repeated liquidation orders within 1–2 s). The Arbitrum record shows nothing that close (1,829 RFQ sells):
  - never two RFQ sells in one block;
  - longest run with gaps of 10 s or less: 4 sells over 15 s;
  - longest run with gaps of 60 s or less: 14 sells over 264 s;
  - largest one-hour payout outflow: $57.7k.
  The claim is plausible, but it is not demonstrated on Arbitrum, and the payout EOA is still where the USDC comes from.
- Proposed cap input: RFQ depth = min(per-trade max, float ÷ names that could be liquidated at once), plus pool depth at ≤ 2% loss (about $1–2k). If Reality states how fast the float is refilled, replace the float term with float + refill within the liquidation window. Until then, keep it.

## POP-78: alert fixtures

`alert-fixtures.json`: 18 cases, all simulated successfully at block 532,208,625. Each impersonates the real role holder and records the exact logs plus the expected alert code and severity:
- **Oracle admin:** `adminSetPrice`, `setAssetThresholds`, `setMaxPriceAge`, `setKeeper`, `transferAdmin`.
- **Keeper and governance:** keeper `pauseAssets`, router `govSetConfig`, hub `setHookConfig` (hook removed), hub `setCaps`.
- **Reality:** `delist`, `delist`+`relist`, `freezeAccount` (C's rAAPL escrow), operator `pause`, `setActionOracle`, beacon `upgradeTo` (from the beacon Safe), registry `setExpirationDuration`, the rBITI duplicate rebase (`ActionExecuted` + `UIMultiplierUpdated`), and rCYPH's rebase before its effective time.

**New control finding:** the registry's execution window (`setExpirationDuration`) was set on 2026-09 (block 474,385,827, tx `0x4164…0caf`) by the **action-creator EOA `0xdf8f…C62B`**, a single key, not a Safe. The simulation confirms it can still change the window today. One EOA can therefore widen how early or late a split may be executed. Monitor it (`reality_control_changed`).

## POP-14: governance and listing batches

**B1/B3 with Euler's own contracts** (`gov-checks.json`). Euler's Arbitrum `GovernorAccessControlEmergencyFactoryV2` (`0x41DD…6717`, from euler-interfaces) deploys an admin timelock, a wildcard timelock and `GovernorAccessControlEmergencyV2`. Setup: deploy through the factory, then C's governor hands the hub to it. All 11 cases pass:
- The guardian can lower borrow LTV (liquidation LTV unchanged) and lower caps.
- The guardian cannot lower liquidation LTV, raise LTV or caps, or undo its own disable (`NotAuthorized`).
- The emergency hook disable sets `(0, OP_MAX_VALUE−1)`. That **disables every operation, including repay and liquidation**: repay reverts `E_OperationDisabled`. It also **replaces P1** in the hub's hook slot.
- Non-guardians and timelock members cannot call the governor directly. Scheduling through the wildcard timelock works with the 1-day minimum delay.

**Design conflict (POP-50, D12):** the factory **refuses a delay below 1 day** (`InvalidMinDelay`). D12 has `MS_OPS` govern vaults instantly through `GovernorAccessControlEmergency`. Either deploy `GovernorAccessControlEmergencyV2` directly (Euler's audited code, outside the factory), or accept a 1-day delay on non-emergency vault changes. Also: an emergency hook disable halts liquidations, unlike P1's pause, so the runbook should prefer P1's guardian pause.

**Listing gas at 500 assets** (`listing-gas.json`, measured on C):

| Call | Gas | 500 assets |
| --- | --- | --- |
| `oracle.configureAssets` (one call) | 14.93M for 500 | 1 transaction |
| `router.govSetConfig` | ~49k each | ~25M: 1 transaction |
| `hub.setLTV`, new entry | ~92k each | **~46M: over the 32M limit; split into 2 (≤ ~320 each)** |
| `hub.setLTV`, existing entry | ~48k | — |

So the configure step at 500 assets is at least four transactions per hub, not one. The earlier "configure ~14.8M" estimate covered only the oracle.

## POP-18: pre-sign simulation

`tenderly-safe-presign.py` was tested on a real Safe 1.4.1 (Reality's 3-of-5 admin Safe, threshold overridden to 1):
- A `delist` + `relist` batch through MultiSendCallOnly passes (86k gas; `Delisted`, `Relisted`, `ExecutionSuccess`).
- A bad batch reverts, and the tool names the failing inner call: `GS013 = inner call 0 reverted: TokenNotDelisted()`.

Add to the runbook: every Oracle Safe or `MS_OPS` transaction is run through this tool, and the result is checked, before the first signature.

## POP-98: dry runs on C

`tenderly-dryrun.py` runs planned EOA steps as one bundle, with an optional per-step time gap, and prints decoded reverts with dashboard links. A check on 12-11 found C already at stage **S1** (escrows on the stock skim block; `skim` reverts `E_OperationDisabled`). The planned `c-stage.sh` should call it before every live stage.

## Open

- **Third-party quotes at size.** Can a liquidator's own address get a Reality quote near the per-trade max, from a non-restricted host? This is off-chain; ask Reality (POP-107). The arbitrage operators show that quote access exists for contracts. Reality's 12-11 answer (RE-21) named the attestation endpoint, which quotes by shares or tokens and always executes the token amount. Whether it needs onboarding was not answered.
- **Payout float refill.** How fast Reality tops up `0x0c4d…431e` (asked, POP-107).
- **Weekend session (~12-19).** Rerun the payout-float and RFQ-limit reads once off-hours trading opens.
- **Re-check B1–B3** on whichever governor is deployed (direct deploy vs factory), once POP-50 decides D12.
