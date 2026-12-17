# Arbitrum test instances

Every address the test instances use on Arbitrum One. The machine-readable copy of C is `deployments/arbitrum-c.json`, of A and B `deployments/archive/arbitrum-ab.json`; update both when an instance changes. All instances are test-only: one EOA, the dev wallet, sits behind every role.

**Internal testing only.** Instance C is the one live instance; A and B are retired. The keeper (oracleSystem) and admin UI (liteUi `admin/`) that drive it are internal test tooling, not the production build. The production keeper and monitor are undecided (POP-77, POP-78). The test plan for C, including the staged peripheral configurations, is POP-98.

**Accounts:**
- Dev wallet: [0x3CB6…79A0](https://arbiscan.io/address/0x3CB68a6762041aA05E762814A8791CA9d98E79A0).
- EVC sub-accounts: 1 (borrower for AAPLx) [0x3CB6…79A1](https://arbiscan.io/address/0x3CB68A6762041aa05E762814a8791ca9D98e79A1); 2 (borrower for rAAPL) [0x3Cb6…79a2](https://arbiscan.io/address/0x3Cb68A6762041aa05e762814A8791ca9d98e79a2).
- Oku agent wallet: [0x6449…f500](https://arbiscan.io/address/0x644950c41beb265ecbb3c093f83f7f5303e6f500). It receives instance C's P1 origination fee (formerly B's).

## Instance C: v2 (POP-101) — replaces A and B

**Status:** live since 2026-12-03 (commit `e31643a`). Addresses are in `deployments/arbitrum-c.json`; the key ones are the oracle [0x9F9C…d3A2](https://arbiscan.io/address/0x9F9C71aDf39Fa22d588011e8f664A6Cefb7Cd3A2), the USDC hub [0x1296…F9Ec](https://arbiscan.io/address/0x1296b5d145CC0F54C23896F37570D477e22EF9Ec), P1 [0x24D6…cd11](https://arbiscan.io/address/0x24D6feb47CDb9b4f177c0C3c351941dC2c0Bcd11) and P2 [0x8EBB…C75b](https://arbiscan.io/address/0x8EBB38F46526b8F85EB617fE67bB4Aa4172CC75b). Seed prices are the 2026-12-03 closing prices. The keeper holds 0.014 ETH. Verified on Arbiscan, including P1 and P2 (the factory-created vaults and IRM are matched automatically). The admin UI (liteUi `v2` branch, `admin/`, https://poppie-arb-admin.fly.dev) and the hosted keeper (Fly app `poppie-arb-keeper`, below) read the addresses from the registry. `oracleSystem/scripts/v2/local/arb-keeper-c.sh` is a local fallback only.

**Expected state:** `deployments/arbitrum-c.json` is C's expected state (intent). Diff it against the chain with `FOUNDRY_PROFILE=arb-lending forge script script-lending/CheckConfig.s.sol --rpc-url <arbitrum>` (view calls only; `DIFF` lines fail, `STRICT=1` also fails on null values).

**Design:**
- Audited oracle and adapter; stock Euler.
- P1 HubGuard on the USDC hub, built from the current role-based code. **Since 2026-12-11 00:46 UTC, stage S1** (the launch configuration): no escrow hook. P2 EscrowGuard (deployed, storage kept) was on every escrow until then (stage S0).
- No P3–P5. The dev wallet holds the oracle admin and router governor roles. The keeper has its own key, `0xf9E5…3064`, which sits directly in the oracle keeper slot.
- Skim is blocked on every escrow: stock hook config `(address(0), OP_SKIM)` in S1 (P2 `setSkimDisabled` in S0).
- **Launch configuration (D19, amended 2026-12-10):** P1 on the hub and the stock hook config `setHookConfig(address(0), OP_SKIM)` on every escrow, with no escrow hook (P2 parked). On C that is stage S1 (below); S0 (P1 + P2) is the earlier test configuration.

**Configuration stages (POP-98).** `script/arbitrum/c-stage.sh S0|S1` moves C between stages; `script/arbitrum/c-check.sh` runs the same checklist at each (user cycle, P1 guardian pause, liquidation and seizure by an LTV cut, skim, expected reverts). Install order: configure first, then hook. The escrow hooks change in one atomic EVC batch (89 items, about 2.7M gas). P2's storage is left in place, so going back to S0 only re-hooks.

| Stage | Hub hook | Escrow hooks (all 89) | P1 settings on C | Status |
|---|---|---|---|---|
| S0 | P1, ops 20579 | P2, ops 63 (`setSkimDisabled`) | fee 50 bps, 10 USDC/h, flash off | 2026-12-03 to 2026-12-11 |
| S1: launch configuration | P1, ops 20579 | none: `(address(0), OP_SKIM)` | fee 0, 10 USDC/h (stand-in for the POP-43 limit), flash off | **live since 2026-12-11 00:46 UTC**; checklist passed live |

The earlier S2 (`HookTargetGuardian`, the zero-contract config) and S3 were dropped on 2026-12-10: P1 is now the launch configuration, and `HookTargetGuardian` would need evk-periphery in the repo. The stage is recorded in `deployments/arbitrum-c.json` under `stage`.

**Live S1, 2026-12-11 (POP-98).**
- `MODE=live CONFIRM=1 c-stage.sh S1` (00:46 UTC, block 532204265): `P1.setHub` fee 0 (`0x3858259f…`), then one EVC batch setting `(address(0), 32)` on all 89 escrows (`0x06930c5f…`). Read back: 89/89 on the stock skim block, hub on P1/20579.
- First `c-check.sh` run (00:48): cycle, reverts (`E_OperationDisabled` on skim, `AllCash`, a borrow with no fee leg allowed) and the P1 guardian pause (borrow `Paused`, repay passes) all passed. **A third-party liquidator took the position** in the seconds between our standalone LTV-cut tx and our own quote: contract `0x139A46DA68e88a43922D67EAcffD71bc381bE45A`, sent by EOA `0xEFd516E9653BC000AEEE3Ba1Cce06AD388ff7340`, tx `0x135efb0f75fb1504696ee1e849dac8c79af03dbb88e6daa93651505be209714d` (block 532204411): repaid 0.500001 USDC, seized 0.001727 rAAPL escrow shares (≈ $0.59, the 15% max discount on the 20/25 LTV). Evidence that outside liquidators watch C and act at tiny size on the launch configuration, with no escrow hook. C was then restored by hand (LTV 50/60, controller released, shares and hub supply redeemed); cost to the dev wallet ≈ $0.09.
- `c-check.sh` now does the liquidation in one atomic EVC batch (LTV cut, liquidate, repay, release, LTV restore) so it can't be front-run. Rerun live (BORROW=0.4 USDC; 00:5x UTC): **passed**. Liquidation tx `0xcc378e519d834aa3e726f07b77dd9cef918d42cf107da83c66b21b0f31883622`: repaid 0.400001 USDC, seized 0.001382 rAAPL escrow shares; end state clean (no debt, LTV 50/60, P1 not paused). Results: `/tmp/opencode/c-check-live2/results.tsv` at the time.
- Dev wallet after: 0.00561 ETH, 8.298 USDC, 0.003089 rAAPL. Gas for the stage change and both checklists ≈ 0.00012 ETH.
- Admin UI with the Liquidate page and stage display deployed from liteUi `1776116` (CI, 2026-12-11).

**Collateral: Reality only (POP-98, 2026-12-07).** **Live since 2026-12-07 23:5x UTC** (`c-reality-only.sh`, about 640 transactions, about 0.0022 ETH): 84 Reality escrows, 29 seeded at first; **74 seeded since 2026-12-10** (POP-106); 5 Backed retired. Coverage is the only listing rule: every Reality rToken whose underlying equity has a production Chainlink Data Streams feed on Arbitrum. Liquidity is not a filter.
- **List:** `deployments/arbitrum-reality-assets.json`, generated by oracleSystem `scripts/v2/gen_arbitrum_reality.py`. On 2026-12-07 there were 3,338 rTokens and 94 equity tickers with a feed, giving **84 names**. Since 2026-12-11 the generator excludes tickers with no exit: rUSO (a PTP, which Reality never trades, RE-21) leaves the list, giving **83 names**. `c-reality-only.sh` retires its escrow like Backed's: caps 0 and the oracle asset paused, withdrawals still open. Done live 2026-12-11: caps tx `0x8c8a…8022`, pause tx `0x11d0…9724`. The listing step sent nothing.
- **Feeds per name:** the v11 session feeds (`reg`, `ext`, `on`) and, where Chainlink publishes one, the v8 all-hours feed (`single`). Eight names have only the all-hours feed (AVGO, GLD, GLXY, JPM, PG, VTI, WMT, XOM); they are priced whenever that feed is fresh.
- **Seeding:** on 2026-12-07 the dev keys could read 33 names and 29 were seeded. After Chainlink's entitlement fixes, **74 are seeded (2026-12-10)**. The other 10 (AVGO GLD GLXY JPM KWEB PG SGOV VTI WMT XOM) are listed **unseeded**, with the escrow closed (cap 0), until Chainlink entitles their feeds (POP-106). The keeper skips them as `unseeded`. Rerun `c-reality-only.sh` to seed them later.
- **Backed (AAPLx, NVDAx, SPYx, QQQx, TSLAx):** retired. Escrow caps are 0 and the oracle assets are paused. Withdrawals and repays still work. The xStocks issuer is a parked module (oracleSystem `pkg/issuers/xstocks`, POP-72).
- **Issuer modules:** the scripts keep each issuer's logic in its own file. Reality's is `script-lending/issuers/RealityIssuer.sol`, with the rToken as the oracle base and price = equity × `uiMultiplier()`. A future issuer gets its own library and listing script.

**Test parameters:**
- Oracle: max price age 24 h (test only, so the UI works outside market hours). Breaker 20%; cumulative cap 30%.
- P1: borrow limit 10 USDC per hour; flash loans off; fee 50 bps to the Oku agent in S0, 0 in S1.
- P2 (S0 only): group 2 (Reality); group 1 (Backed) is retired.
- Hub: caps 1,000 / 500 USDC; LTV 50% borrow, 60% liquidation.
- Escrows: supply cap of 10 tokens each once seeded; 0 until then.

**Scripts** (all accept `MODE=fork` or `MODE=live`; fork is the default):

| Script | What it does |
|---|---|
| `script/arbitrum/deploy-c.sh` | Deploy the stack (`DeployV2Arb`), then list every Reality name (`ListRealityArb`). Seed prices come from `seed-prices.py`: it reads every feed a name has (each session feed only in its own session) and checks against the Candlestick API where it can |
| `script/arbitrum/c-reality-only.sh` | Convert the live C: retire Backed, list the 68 new Reality names, seed whatever is readable. Idempotent; rerun to seed names as feeds are entitled. About 640 transactions and 110M gas (≈ 0.002–0.0025 ETH on Arbitrum). Fork-tested 2026-12-07 |
| `script/arbitrum/c-cycle.sh` | One user cycle on rAAPL: supply, escrow, borrow with the fee leg, repay, unwind. Plus checks that FeeShort, AllCash and SkimDisabled block what they should. Stage S0 only |
| `script/arbitrum/c-stage.sh S0\|S1 [--check-only]` | Move C between configuration stages (POP-98): P1 `setHub` first, then one EVC batch of escrow `setHookConfig`; read back, record `C-v2.stage`. Idempotent. Live needs `CONFIRM=1`. Fork-tested 2026-12-10: S0 → S1 → S0 → S1 (89-escrow batch 2.26M gas) |
| `script/arbitrum/c-check.sh` | The stage checklist on rAAPL, for whichever stage the chain is in: user cycle, AllCash, FeeShort (S0) or no fee leg (S1), skim (`SkimDisabled` or `E_OperationDisabled`), P1 guardian pause, liquidation by an LTV cut (20/25, then restored) with seizure, unwind and a clean end state. Live needs `CONFIRM=1`. Passed on a fork in S0 and S1, 2026-12-10 |
| `script/arbitrum/sunset-ab.sh` | Recover A/B funds and sunset both instances |
| `script/arbitrum/verify.sh` | Verify every contract from the deploy broadcasts on Arbiscan; `deploy-c.sh` runs it after a live deploy |
| `script/arbitrum/state.sh A\|B\|C` | Read-only snapshot of an instance |
| `script/arbitrum/reality-api-snapshot.py [--csv OUT]` | Read-only, no `MODE`. Reality's public RFQ per-trade limits and ticker status for the listed names; exits 2 if a listed name is inactive or its RFQ is off (RE-19). Snapshots in `docs/issuerResearch/data/reality/` |
| `script/arbitrum/reality-open-actions.py [--json OUT]` | Read-only, no `MODE`. Open (never executed or cancelled) registry actions, flagged LISTED, SUPPLY, PAST, DUP; needs `ARBISCAN_API_KEY` (RE-19, POP-99) |

**Hosted keeper (demo, POP-104):** Fly app `poppie-arb-keeper` (personal org), built from the local oracleSystem checkout (`deploy/arb-keeper/`). It runs the same loop as `arb-keeper-c.sh` every 30 min, keeps state on volume `keeper_data`, and serves `/status` on Fly's private network. The admin UI's Keeper page reads that status (`KEEPER_STATUS_URL`). **Running since 2026-12-04 01:01 UTC** (card added; the local loop is stopped). Never run both, since they share one key. To fall back to the local loop, stop the machine first (`fly machine stop 8530d0a4562e48 -a poppie-arb-keeper`). The original switchover was:
1. `kill $(cat ~/.local/state/poppie-arb-c/loop.pid)`
2. `fly machine start 8530d0a4562e48 -a poppie-arb-keeper`
3. Redeploy after keeper changes, from the oracleSystem root: `fly deploy . -c deploy/arb-keeper/fly.toml --dockerfile deploy/arb-keeper/Dockerfile`

**Live sequence (human: on-chain writes):**
1. `MODE=live script/arbitrum/sunset-ab.sh` (POP-102).
2. `MODE=live script/arbitrum/deploy-c.sh`. 233 transactions, about 44M gas, about 0.001 ETH. Run it in market hours, so the seed prices are current.
3. Fund the keeper `0xf9E5aD9959547864bD490b849D5c312C243F3064` with at least 0.02 ETH; it refuses to push below 0.005. Then start the hosted keeper (above). The local fallback is `oracleSystem/scripts/v2/local/arb-keeper-c.sh` with `RPC=https://arb1.arbitrum.io/rpc` (Reality log scans) and `LOOP=1`; never run it while the Fly machine runs.
4. Verification runs automatically at the end of a live `deploy-c.sh`; re-run `script/arbitrum/verify.sh` if it reports a failure. In liteUi `admin/`, run `node scripts/sync-deployment.mjs`, then commit; deploy the Fly app.
5. Optional smoke test: `MODE=live CONFIRM=1 script/arbitrum/c-check.sh` (any stage).
6. **Reality only (POP-98):** top up the dev wallet to at least 0.004 ETH. Then run `MODE=live script/arbitrum/c-reality-only.sh` in market hours. It records the result in `deployments/arbitrum-c.json`; then resync the admin UI (`node scripts/sync-deployment.mjs` in liteUi `admin/`).

## Instance A: zero-contract (2026-11-25, commit `656bbda`)

**Status:** retired 2026-12-03 (POP-102). Before retirement it still held every test position, despite the note below: 5.00 USDC in the hub, 0.029012 AAPLx-wrapper shares in sub-account 1 and 0.004816 rAAPL in sub-account 2. `script/arbitrum/sunset-ab.sh` recovers all of it to the dev wallet, sets every cap to 0 and pauses the oracle assets. Earlier note: "Its collateral and loan were moved to instance B on 2026-11-26." Write-ups: `FirstBorrow.md`, `RealityBorrow.md`.

| Contract | Address | Role holder |
| --- | --- | --- |
| PoppieEulerOracle | [0x4651…0177](https://arbiscan.io/address/0x4651d9C39786fd9e1e0801B5B4a7F4713B410177) | admin and keeper: dev wallet |
| PoppieEulerAdapter | [0xE2cC…FbAb](https://arbiscan.io/address/0xE2cCa96ccF150Edd6c64e6963913fBa8804FFbAb) | admin: dev wallet |
| FixedRateOracle USDC/USD | [0x304f…Fa3A](https://arbiscan.io/address/0x304f2DBbdf3c1f85813a376aB1CD131Dc362Fa3A) | — |
| EulerRouter | [0x7d48…36a7](https://arbiscan.io/address/0x7d48bbcAf0bD29d67D2864458368Ec02B4B636a7) | governor: dev wallet |
| Kink IRM | [0x0C7b…565e](https://arbiscan.io/address/0x0C7b013cA1d546FCfad91ef984C68aF67740565e) | — |
| USDC hub | [0xC008…31fe](https://arbiscan.io/address/0xC008349b206f5457F8Ed9d0FAFAdF2A1A48e31fe) | governor: dev wallet; no hook |
| AAPLx escrow | [0x3b30…6b4F](https://arbiscan.io/address/0x3b305f7fE4234f3B787a7c725F13FCB0D4806b4F) | no hook |
| rAAPL escrow | [0x20f2…6d1b](https://arbiscan.io/address/0x20f2e3AbB5FDdc26B15D4EcED00D7182E2626d1b) | no hook |

## Instance B: peripheral (2026-11-26, commit `b86cbf3`)

**Status:** retired 2026-12-03 (POP-102). It was empty on-chain on 2026-12-03, apart from about 1 wei of USDC in the hub. Sunset sets its caps to 0 and pauses its oracle assets through P3. Write-up: `PeripheralDemo.md`.

**Source for verification:** P1–P5 were deployed from the flat `src/peripheral/` layout. Since 2026-11-30 the code lives in `src/peripheral/capability/` (P1, P2, split into modules) and `src/peripheral/hardening/` (P3–P5), which changes compiler metadata. Verify these deployments from commit `f1445d5` or earlier. The deployed P2 has no `skim` block; the rAAPL escrow here doesn't disable `skim`. Closed 2026-12-07 as not applicable (retired and empty): source verification, `skim` on the rAAPL escrows and the keeper soak. The soak moved to instance C (POP-98).

| Contract | Address | Role holder |
| --- | --- | --- |
| PoppieEulerOracle | [0xEb08…6bd2](https://arbiscan.io/address/0xEb08689A09A85874bE9705868245e01f8f9e6bd2) | admin: **P3**; keeper: **P4** |
| PoppieEulerAdapter | [0x7af3…13e3](https://arbiscan.io/address/0x7af35968F2aD50C71A606D73EB4e58BA5FdD13e3) | admin: dev wallet |
| FixedRateOracle USDC/USD | [0x7945…808d](https://arbiscan.io/address/0x79455eE083D1dA7E9CDce6ED2A14bdC54cE2808d) | — |
| EulerRouter | [0x1C63…3729](https://arbiscan.io/address/0x1C63A6263c2715284A99FC29149B30cAC62d3729) | governor: **P5** |
| Kink IRM | [0xbD9E…d810](https://arbiscan.io/address/0xbD9E1Ab2d2a2892af581432Cb6A94E858463d810) | — |
| USDC hub | [0x65A6…8490](https://arbiscan.io/address/0x65A66AF68B5A6baCd6Ae5Ae0691E921cA0098490) | governor: dev wallet; hook: **P1** (ops 20579) |
| AAPLx escrow | [0xb52B…FD93](https://arbiscan.io/address/0xb52Bd82A59A3F0E38Aff00625f871fc74a85FD93) | hook: **P2** (ops 63) |
| rAAPL escrow | [0xdB3e…2639](https://arbiscan.io/address/0xdB3e2EA01381A2f4cDfc37eE14D94Bfe04B02639) | hook: **P2** (ops 63) |
| P1 HubGuard | [0x5D74…36c8](https://arbiscan.io/address/0x5D748E2572bC1a9521761819E38100Aff26936c8) | owner, guardian, denylister: dev wallet |
| P2 EscrowGuard | [0x94eE…2769](https://arbiscan.io/address/0x94eE3c3C8508a0E3C5CbD3fd220A1A0eE45D2769) | owner, guardian, scheduler, denylister: dev wallet |
| P3 OracleAdminGuard | [0x7759…398a](https://arbiscan.io/address/0x7759B9f207Caaf8a2549017d7AE7646cD99b398a) | safe, secondSafe, guardian, backupKeeper: dev wallet |
| P4 KeeperForwarder | [0xF145…5865](https://arbiscan.io/address/0xF145f3bDa778B0D71a56b664Cd7f402a1f575865) | admin, guardian, keeper: dev wallet |
| P5 RouterGovernor | [0xa640…AD16](https://arbiscan.io/address/0xa640f25957AAdab2C5F3Cf5F98c5bc76e16dAD16) | opsSafe and timelock: dev wallet |

Parameters:
- **P1:** fee 50 bps (maximum 100); borrow limit 3 USDC per hour, counted net; flash loans off; pause at most 1 day.
- **P2:** windows at most 1 h long, at most 3 per day; pause at most 1 day.
- **P3:** instant band 5%; delay 10 min; long delay 30 min.
- **P4:** 1 keeper pause per hour.
- **Oracle:** max price age 1 h; breaker 20%; cumulative cap 30%.
- **Hub:** caps 100 / 50 USDC; LTV 50% borrow, 60% liquidation.

**Operating instance B (historical; retired 2026-12-03):**
- **Prices:** push through P4 (`P4.push(address[],uint128[])`) from the dev wallet. The Go keeper can't run against B: its preflight requires the signer to be the oracle's `keeper`, which here is P4.
- **Oracle admin changes:** go through `P3.submit`.
- **New routes:** go through `P5.addRoute` / `P5.addResolvedVault`.
- **Borrows:** must include a fee leg to the Oku agent wallet in the same EVC batch.
- **Scripts:** `script/arbitrum/peripheral-run.sh` holds the full sequence.
