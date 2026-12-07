# Arbitrum test instances

Every address the test instances use on Arbitrum One. The machine-readable copy is `deployments/arbitrum.json`; update both when an instance changes. All instances are test-only: one EOA, the dev wallet, sits behind every role.

**Internal testing only.** Instance C is the one live instance; A and B are retired. The keeper (oracleSystem) and admin UI (liteUi `admin/`) that drive it are internal test tooling, not the production build. The production keeper and monitor are undecided (POP-77, POP-78). The test plan for C, including the staged peripheral configurations, is POP-98.

**Accounts:**
- Dev wallet: [0x3CB6…79A0](https://arbiscan.io/address/0x3CB68a6762041aA05E762814A8791CA9d98E79A0).
- EVC sub-accounts: 1 (borrower for AAPLx) [0x3CB6…79A1](https://arbiscan.io/address/0x3CB68A6762041aa05E762814a8791ca9D98e79A1); 2 (borrower for rAAPL) [0x3Cb6…79a2](https://arbiscan.io/address/0x3Cb68A6762041aa05e762814A8791ca9d98e79a2).
- Oku agent wallet: [0x6449…f500](https://arbiscan.io/address/0x644950c41beb265ecbb3c093f83f7f5303e6f500). It receives instance C's P1 origination fee (formerly B's).

## Instance C: v2 (POP-101) — replaces A and B

**Status:** live since 2026-12-03 (commit `e31643a`). Addresses are in `deployments/arbitrum.json` as `C-v2`; the key ones are the oracle [0x9F9C…d3A2](https://arbiscan.io/address/0x9F9C71aDf39Fa22d588011e8f664A6Cefb7Cd3A2), the USDC hub [0x1296…F9Ec](https://arbiscan.io/address/0x1296b5d145CC0F54C23896F37570D477e22EF9Ec), P1 [0x24D6…cd11](https://arbiscan.io/address/0x24D6feb47CDb9b4f177c0C3c351941dC2c0Bcd11) and P2 [0x8EBB…C75b](https://arbiscan.io/address/0x8EBB38F46526b8F85EB617fE67bB4Aa4172CC75b). Seed prices are the 2026-12-03 closing prices. The keeper holds 0.014 ETH. Verified on Arbiscan, including P1 and P2 (the factory-created vaults and IRM are matched automatically). The admin UI (liteUi `v2` branch, `admin/`, https://poppie-arb-admin.fly.dev) and the hosted keeper (Fly app `poppie-arb-keeper`, below) read the addresses from the registry. `oracleSystem/scripts/v2/local/arb-keeper-c.sh` is a local fallback only.

**Design:**
- Audited oracle and adapter; stock Euler.
- P1 HubGuard on the USDC hub and P2 EscrowGuard on every escrow, built from the current role-based code.
- No P3–P5. The dev wallet holds the oracle admin and router governor roles. The keeper has its own key, `0xf9E5…3064`, which sits directly in the oracle keeper slot.
- Skim is blocked on every escrow (P2 `setSkimDisabled`).
- **C is an internal test of P1 and P2, not the D19 launch configuration.** D19 launches with no Poppie contracts (`HookTargetGuardian` on the hub, `setHookConfig(address(0), OP_SKIM)` on Reality escrows), then adds P1; P2 is parked. POP-98 stages C through those configurations (below).

**Configuration stages (POP-98).** Each stage changes only hook configs and passes the same checks (user cycle, guardian pause, liquidation and seizure, skim) before the next. Install order: configure first, then hook.

| Stage | Hub hook | Escrow hooks | Status |
|---|---|---|---|
| S0 | P1 | P2 (all 21) | current (2026-12-03) |
| S1: P1-only | P1 | none; `OP_SKIM` disabled on the 16 Reality escrows | planned |
| S2: zero-contract launch config | `HookTargetGuardian` (evk-periphery `96b83f8`) | as S1 | planned |
| S3: back to P1 | P1 | as S1 | planned |

**Collateral:** `deployments/arbitrum-c-assets.json` lists 21 assets, each with a Data Streams v8 feed the dev keys can read:
- Backed: AAPLx, NVDAx, SPYx, QQQx, TSLAx.
- Reality: rAAPL, rNVDA, rSPY, rQQQ, rTSLA, rMETA, rAMZN, rMSFT, rGOOGL, rCOIN, rCRCL, rNFLX, rORCL, rINTC, rHOOD, rMSTR.

**Test parameters:**
- Oracle: max price age 24 h, because the v8 feeds only cover regular hours. Breaker 20%; cumulative cap 30%.
- P1: fee 50 bps to the Oku agent; borrow limit 10 USDC per hour; flash loans off.
- P2: groups 1 (Backed) and 2 (Reality).
- Hub: caps 1,000 / 500 USDC; LTV 50% borrow, 60% liquidation.
- Escrows: supply cap of 10 tokens each.

**Scripts** (all accept `MODE=fork` or `MODE=live`; fork is the default):

| Script | What it does |
|---|---|
| `script/arbitrum/deploy-c.sh` | Deploy and list. Seed prices come from `seed-prices.py`, which reads Data Streams and checks each feed against the Candlestick API |
| `script/arbitrum/c-cycle.sh` | One user cycle: supply, escrow, borrow with the fee leg, repay, unwind. Plus checks that FeeShort, AllCash and SkimDisabled block what they should |
| `script/arbitrum/sunset-ab.sh` | Recover A/B funds and sunset both instances |
| `script/arbitrum/verify.sh` | Verify every contract from the deploy broadcasts on Arbiscan; `deploy-c.sh` runs it after a live deploy |
| `script/arbitrum/state.sh A\|B\|C` | Read-only snapshot of an instance |

**Hosted keeper (demo, POP-104):** Fly app `poppie-arb-keeper` (personal org), built from the local oracleSystem checkout (`deploy/arb-keeper/`). It runs the same loop as `arb-keeper-c.sh` every 30 min, keeps state on volume `keeper_data`, and serves `/status` on Fly's private network. The admin UI's Keeper page reads that status (`KEEPER_STATUS_URL`). **Running since 2026-12-04 01:01 UTC** (card added; the local loop is stopped). Never run both, since they share one key. To fall back to the local loop, stop the machine first (`fly machine stop 8530d0a4562e48 -a poppie-arb-keeper`). The original switchover was:
1. `kill $(cat ~/.local/state/poppie-arb-c/loop.pid)`
2. `fly machine start 8530d0a4562e48 -a poppie-arb-keeper`
3. Redeploy after keeper changes, from the oracleSystem root: `fly deploy . -c deploy/arb-keeper/fly.toml --dockerfile deploy/arb-keeper/Dockerfile`

**Live sequence (human: on-chain writes):**
1. `MODE=live script/arbitrum/sunset-ab.sh` (POP-102).
2. `MODE=live script/arbitrum/deploy-c.sh`. 233 transactions, about 44M gas, about 0.001 ETH. Run it in market hours, so the seed prices are current.
3. Fund the keeper `0xf9E5aD9959547864bD490b849D5c312C243F3064` with at least 0.02 ETH; it refuses to push below 0.005. Then start the hosted keeper (above). The local fallback is `oracleSystem/scripts/v2/local/arb-keeper-c.sh` with `RPC=https://arb1.arbitrum.io/rpc` (Reality log scans) and `LOOP=1`; never run it while the Fly machine runs.
4. Verification runs automatically at the end of a live `deploy-c.sh`; re-run `script/arbitrum/verify.sh` if it reports a failure. In liteUi `admin/`, run `node scripts/sync-deployment.mjs`, then commit; deploy the Fly app.
5. Optional smoke test: `MODE=live script/arbitrum/c-cycle.sh`.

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
