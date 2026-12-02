# Reality split rehearsal (2026-12-01)

A 3:1 split of a Reality rToken, run end to end against a real Euler hub, with Reality's own contracts and the v2 keeper binary. Nothing here touched Arbitrum One: it ran on a Tenderly Virtual TestNet forked from Arbitrum, and the later steps on an anvil fork of that VNet.

**Result:** the keeper behaves as KEEP-24 to KEEP-27 say. It never pushed a price through the gap, the split landed as a 0% move, and borrowing and liquidation worked on raw balances afterwards. The rehearsal found one keeper bug, now fixed (KEEP-28): a newly created rToken was halted as "registry replaced". Summary in KEEP-29. The research done for it is RE-13 to RE-17 in `docs/issuerResearch/Reality.md`.

## What was real and what was not

| Part | Rehearsal |
| --- | --- |
| rToken | **Real code.** rMOCK was created by replaying Reality's own token creation as Reality's action creator (impersonated) through the current factory (RE-16): a beacon proxy on the real beacon and implementation, pointing at the real action registry. 10 rMOCK minted to the borrower through Reality's minter contract (impersonated) |
| Split | **Real code.** Created in the real registry as Reality's action creator, executed on the token as Reality's admin Safe (both impersonated) |
| Oracle, adapter, router, hub, escrow | Real: `PoppieEulerOracle`, `PoppieEulerAdapter`, Euler's router, and EVK vaults from Euler's factory, deployed with the instance A scripts (`DeployOracleArb`, `ListAssetsArb`, `DeployLendingArb`) |
| Keeper | The v2 keeper binary (`cmd/pushv2-emu`) with a throwaway key in kms-emu |
| Prices | Fake. vendor-emu serves AAPL (rMOCK's ticker) at a price set by hand, and its Alpha Vantage echo repeats it, so the second-source check is off |
| Time | Wall clock, compressed: effective time 15 minutes after the action was created, execution 13 minutes after that. The calendar ex-date was set to the next day, as when Reality executes before the open (RE-13) |

## Setup

| | |
| --- | --- |
| VNet | Tenderly project `getty/poppie`, VNet `3bd35849-eb04-41b0-8aa6-823056ee91ff` ("reality-split-rehearsal"), chain id 42161, forked at block 529,222,945 |
| rMOCK | `0x3b6330786802ea8dce74e2070daf55fe79fcac5d` |
| Oracle / adapter | `0xc48f0eb115fd23fdda0a7b2519320ca6a331f047` / `0xd932d85e31fc3202dee519175e773e393eef3be4` |
| Router | `0x629439075154d372286bc0F44584607103D9a8F1` |
| USDC hub | `0x8ED4c3ac9c52ff8747B678848e84FC1ddACc758C` |
| rMOCK escrow | `0xEC7E18354ddFF0eA010DcC2765EBb42A1bf5981f`, hook config `(address(0), OP_SKIM)` |

Settings: max price age 600 s (so a held name goes stale within the rehearsal), breaker 20%, cumulative cap 30%, LTV 50% borrow and 60% liquidation. The lender supplied 5,000 USDC. The borrower escrowed 10 rMOCK (at $280, $2,800) from EVC sub-account 2 and borrowed 1,300 USDC.

The setup is built and recorded on a local anvil fork at the same block, then replayed onto the VNet with one RPC call per transaction (34 transactions). Running the forge scripts against the VNet directly exhausted the first project's RPC quota (`gfxlabs/poppie`) partway through.

## The split

| Time (UTC) | Step | Keeper | Euler |
| --- | --- | --- | --- |
| 18:10 | First run | Pushes rMOCK at $280 (`multiplier_bootstrapped`, expected on a fresh state) | |
| 18:11 | Reality's action creator registers a 3:1 split, effective 18:25 ([`0x7efd…c668`](#transactions)). Calendar: AAPL split 3:1, ex-date 12-02 | Sees the action; keeps pushing (multiplier and equity on the same side) | |
| 18:24 | | Last push before the effective time | Normal |
| 18:26, 18:31 | Effective, not executed | Holds, `split_pending`, no alert | Price still fresh |
| 18:37 | | | Price stale: `getPrice`, router quote, borrow, withdraw and `checkLiquidation` revert `StalePrice`; **repay works** |
| 18:37:56 | Admin Safe executes the split ([`0x70bd…31f7`](#transactions)); multiplier 1 → 3 | Holds, `split_regime_pending` (equity × new multiplier is 3× the last price), no alert; would page after 12-02 16:30 | Still stale; raw balances unchanged |
| 18:38 | Mis-push by hand at 3× ($840, pre-split equity × new multiplier) and at ⅓ ($93.33, post-split equity × old multiplier) | | Both revert `CircuitBreakerTriggered` ([`0x2d85…4f15`](#transactions), [`0x8469…4f34`](#transactions)) |
| 18:39 | Equity source goes split-adjusted, AAPL $280 → $93.33 | Pushes; `multiplier change accepted`: "x3.000000 matches registry 0x96bb3ead … and split 2026-12-02" ([`0xfaee…d0c0`](#transactions)) | Price $280 (a 0% move); collateral value and health unchanged; borrow and withdraw work again |
| 18:40–18:41 | AAPL falls to $78, then $70 (two pushes inside the breaker) | Pushes both | rMOCK $210; liability 1,300 > 1,260 at the liquidation LTV: borrow and withdraw revert `E_AccountLiquidity`; `checkLiquidation` gives a max repay of 1,300 USDC for 6.387 escrow shares |
| 18:42 | Liquidation (on the anvil fork of the VNet; see Limits) | | The liquidator repays 1,300 USDC and receives 6.387 raw rMOCK (19.16 UI, about $1,341) in one EVC batch ([`0x9275…9c35`](#transactions)) |

`skim` on the escrow reverted `E_OperationDisabled` at every probe.

## Failure variants

Run on the anvil fork of the VNet, each from a snapshot with a copy of the keeper state.

| Variant | What happened | Keeper |
| --- | --- | --- |
| V1. Early execution: a 2:1 split effective in 3 h, executed now | Multiplier 3 → 6 | Error `registry_action_executed_early`, once. Holds `split_regime_pending` while equity is pre-split. Pushes once equity halves |
| V2. Duplicate action (rBITI and rHON pattern, RE-4, RE-14): two 2→1 actions for one event, both executed | Multiplier ÷4 | Skips and pages `unexplained_multiplier_change`: "2 registry executions … each explains one step only" |
| V2b. Same, the duplicate executed after the first was accepted | Multiplier ÷2 again | Skips and pages: "reverse_split 2026-12-02 already explained 0xe2365656" |
| V3. Reverse split 1:3 | Effective then executed | `split_pending`, then `split_regime_pending`, then a 0% push once equity triples |
| V4. Dividends: $1 (ordinary) and $20 on $70 (above the 20% breaker), ex-date tomorrow | | No warning for $1. For $20: warning `dividend_exceeds_breaker` ("expected drop 2857 bps > breaker 2000 bps") on every run. On the ex-date the −1.4% drop is pushed; the −29% drop is skipped by the breaker (`guard_skip`), so the name goes stale until an admin price |
| V5. Admin Safe replaces the token's action registry | | Error `reality_control_changed`; skips and pages `reality_registry_replaced` until the trip is cleared |
| V6. Beacon owner upgrades the beacon | | Errors; halts every Reality name, `reality_beacon_changed` |

## Findings

- **KEEP-28 (fixed):** the first keeper run halted rMOCK as "registry replaced". Reality's factory emits the registry-replaced event from the zero address when it creates a token. Any rToken created after the keeper's start block would have been halted the same way.
- **Dividend warning repeats on every run** (V4), not once per dividend. Acceptable at warning level; worth an `AlertOnce` if it pages (POP-99).
- **VNet blocks are mined only on transactions.** Reads use the last block's timestamp, so staleness only shows after a new block. The probes mine an empty block first. Arbitrum One has no such gap.

## Limits

- **Tenderly quota.** Both projects' VNet RPC quotas ran out during the run (`gfxlabs/poppie` during setup, `getty/poppie` after the two post-split price pushes). Reads still work. The liquidation and the variants ran on an anvil fork of the VNet at block 529,222,995, which holds the whole rehearsal state. A paid plan would let the full run stay on the VNet (POP-84).
- **Second source off.** vendor-emu's Alpha Vantage echo repeats the primary price, so the keeper's stock-price check always passes.
- **Hand-set prices.** The equity switch was a hand-set price change; in production it is the Data Streams feed going split-adjusted at or near the open.
- **One name.** Only rMOCK was configured on the oracle; the keeper skips every other compiled-in name as `not_configured`.

## Rerun

1. Throwaway keys: `keys.env` with `DEPLOYER_PK`, `LENDER_PK`, `BORROWER_PK`, `LIQUIDATOR_PK`, `KEEPER_PK` and their addresses (`cast wallet new`). Never a real key.
2. Build and record on anvil: `KEYS=keys.env OUT=run FORK_BLOCK=<block> script/arbitrum/reality-rehearsal-setup.sh`.
3. Create a VNet forked at the same block (chain id 42161), then `script/arbitrum/reality-rehearsal-replay.py <admin RPC> run`.
4. Keeper (oracleSystem): `KEEPER_PK=… scripts/v2/local/vnet-keeper.sh start`, then per step `RPC=<admin RPC> ORACLE=… REALITY_ASSETS=rMOCK:AAPL:<rMOCK> START_BLOCK=<fork block> scripts/v2/local/vnet-keeper.sh run`. Set the equity with `vnet-keeper.sh price AAPL <usd>`, and the calendar in `$STATE_DIR/corp-actions.json`. `REALITY_ASSETS` and `START_BLOCK` set the keeper's dev-only overrides (`POPPIE_DEV_REALITY_ASSETS`, `POPPIE_DEV_REALITY_START_BLOCK`), refused outside `POPPIE_ENV=dev`.
5. Create the action as Reality's action creator (`0xc8cba437` on the registry; the calldata template is `createActionTemplate` in oracleSystem `test/arbfork/reality_test.go`) and execute it as the admin Safe (`0xe5839443(id, from, to)` on the token), both with `eth_sendTransaction` from the impersonated address.

## Transactions

On the VNet (Tenderly explorer for VNet `3bd35849…`):

| Step | Hash |
| --- | --- |
| rMOCK created through Reality's factory | `0x7511a59b0c1727228100be7bc07cc0519daf88cd0ac95a3ea2ef9e6a6d168b0b` |
| Split action created | `0x7efd4c01e237ec3ef8ec9bcae192b424cc109a9123645ca8330f4b8daddcc668` |
| Last keeper push before the effective time | `0xabcd598997cb44f30f644825c5e3b9bec49bc4fcf3fbf5659dbd187c39a4ddb0` |
| Split executed by the admin Safe | `0x70bd7515673af496077e4525969297ed7193b1418f3260d99f510f04f71931f7` |
| Mis-push 3× (reverted) | `0x2d85ea404f15b1b80bd12ae0ee062eb764356ba637a8b2990cc61ae17d543c2e` |
| Mis-push ⅓ (reverted) | `0x8469dd45b550a8ddd37cdc8f10b118865b0526c1b68edd8114a9bccac2ca4f34` |
| Keeper push after the split (0% move) | `0xfaee56b0f9f6be00aebe0ec660a9b3b75ee6b75757e6f57ff34f7ad84b3fd0c0` |
| Keeper pushes at $78 and $70 | `0x160d9a627a6dea27589692c35e3ec5b0dc1890eda12e31435e5f127739ecee42`, `0x71497f5dd4e07d00cca18087b1541ca402bdf463af511b6563652d3b7a5009a7` |

On the anvil fork of the VNet: liquidation `0x9275593c08fdb2a65c30bb899ca536aabe31d78e63c51f557a59c2965f929c35`.
