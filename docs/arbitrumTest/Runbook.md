# Arbitrum test instance

> All instance addresses: `Instances.md`, `deployments/arbitrum-c.json` (C) and `deployments/archive/arbitrum-ab.json` (A, B). Instance B (peripheral): `PeripheralDemo.md`.

A small, real-funds test on Arbitrum One: the audited oracle and adapter, the oracleSystem v2 test
keeper, and a one-hub Euler lending stack. Production pieces that need cloud or decisions (GCP KMS,
Safes, Euler Earn, emergency governor, Pulumi) are replaced or left out. **Internal testing only:**
oracleSystem and liteUi are test tooling, and the production keeper is undecided (POP-77).

**Status (2026-12-07):** instance C is the only live instance (`Instances.md`); A and B were retired on
2026-12-03. The keeper runs hosted on Fly (`poppie-arb-keeper`) with **live Data Streams v8** (dev keys)
and an **echo second source**, so the D11 gate checks nothing yet. The admin UI is
https://poppie-arb-admin.fly.dev. Open items and the test plan: POP-98.

> The sections "Minimum amounts" through "Operating it" record how instance A was funded, deployed and
> operated (2026-11-24/25). They are kept as history; A is retired.

## Pieces

| Piece | Where | Replaces |
| --- | --- | --- |
| Oracle + adapter deploy | `script/arbitrum/DeployOracleArb.s.sol` (default profile, audited bytecode; `guard.sh` passes) | `DeployDev.s.sol` (BSC) |
| Configure, seed, register | `script/arbitrum/ListAssetsArb.s.sol` | `ConfigureDev` / `SeedPrices` (BSC) |
| Lending stack + config check | `script-lending/DeployLendingArb.s.sol` (`FOUNDRY_PROFILE=arb-lending`) | POP-14 scripts (test subset) |
| Fork rehearsal (contracts) | `test-arb/ArbStackFork.t.sol` | — |
| Keeper signer | oracleSystem `cmd/kms-emu` + `cmd/pushv2-emu` (unchanged) | GCP KMS |
| Vendor stand-ins | oracleSystem `cmd/vendor-emu` | Data Streams (fake mode), Alpha Vantage / Polygon (echo) |
| End-to-end fork run | oracleSystem `scripts/v2/local/fork-e2e.sh` | Cloud Run + Scheduler |

The lending script creates, with the broadcaster as every admin and governor:
- a `FixedRateOracle` for USDC/USD;
- an `EulerRouter`;
- a kink IRM from Euler's factory, using the `scale` branch "Prime" placeholder curve;
- one USDC hub (oracle = router, unit = USD);
- one escrow vault per wrapper.

It then wires the hub:
- caps: 100 USDC supply, 50 borrow, 1 wrapper share per escrow;
- LTV: 50% borrow, 60% liquidation;
- 15% maximum liquidation discount and 10% interest fee;
- the fee receiver.

It also enables vault operations: EVK vaults are created with every operation disabled until `setHookConfig(0, 0)`. After deploying, it runs a config check: hub wiring, finite caps, routes through the adapter, wrappers never resolved (PATH-2), and escrows from the factory and resolved to their wrapper.

## Rehearse locally

```
# contracts only (forks Arbitrum via ALCHEMY_API_KEY in .env or ARB_RPC)
FOUNDRY_PROFILE=arb-lending forge test -vv

# full stack: anvil fork, scripts broadcast to the fork, kms-emu, vendor-emu, keeper runs
cd ../oracleSystem && scripts/v2/local/fork-e2e.sh      # Ctrl-C to stop; KEEP_UP=0 to exit after the runs
```

The fork tests cover:
- the deploy, listing and lending scripts;
- lend → wrap and escrow → borrow;
- a keeper price drop of 19%, then 8%;
- both on-chain guards rejecting moves: the breaker and the cumulative cap;
- a third-party liquidation as one EVC batch (liquidate, then repay), then exit to the xStock token;
- liquidation triggered by a governance LTV cut, which is the practical way to liquidate on mainnet;
- staleness blocking borrows.

## Minimum amounts

### Buying the collateral (checked 2026-11-24, quotes and fork simulation only)

There are no DEX pools for AAPLx on Arbitrum, but Enso routes to Backed's own issuance (protocol `xstocks`):

| Route | Size | Result |
| --- | --- | --- |
| USDC → AAPLx | $10.00 and up | via `xstocks` at $354.32/token, 2 bps impact |
| USDC → AAPLx | $9.90 and below | via `fly` at about $540/token, about 34% impact: **do not use** |
| USDC → AAPLx V2 wrapper (one tx) | $10.50 | `xstocks` then `wrapped-xstocks` at $355.66/wrapper share |
| AAPLx → USDC (exit) | ≥ $10 | via `xstocks` at $353.82, 13 bps |
| AAPLx → USDC (exit) | about $3 | via `kyberswap`, about 18% impact |

- **Minimum order:** Backed's is $10 (xStocks API `limitsPerPeriod.minOrderFiatValue = 1000`, in cents).
- **Trading hours:** there is no trading while the market period is `closed`, including weekends.
- **Round-trip cost:** about 0.15%.
- **Fork simulation:** the $10.50 buy, the buy straight into the wrapper and the $10.26 sell all executed from the dev wallet with no allowlisting. Enso router `0xF75584eF6673aD213a685a1B58Cc0330B8eA22Cf`; about 390k gas for a buy.
- **Scripts:**
  - `script/arbitrum/enso-route.sh` (quote only);
  - `script/arbitrum/enso-fork-sim.sh` (local anvil fork, impersonated wallet).

### Plan: one wallet

The dev wallet `0x3CB6…79A0` plays every role:
- deployer;
- oracle and adapter admin;
- router and vault governor;
- lender;
- liquidator (EVC account 0).

Its EVC sub-account 1 (`W ^ 1`) is the borrower.

Same-owner liquidation works. `test_arb_devWalletSubAccountCycle` runs the full cycle: lend $5.20, escrow $10.50 of AAPLx, borrow $5.00, cut the LTV, liquidate, repay and unwind. The wallet ends with all its USDC and AAPLx, less a few wei.

| Item | Amount | ≈ USD |
| --- | --- | --- |
| USDC: lend $5.20 + $0.10 rounding buffer | 5.30 USDC | $5.30 |
| USDC: Enso buy of AAPLx | 10.50 USDC | $10.50 |
| Deploy + user cycle + Enso gas (wallet holds 0.0012 ETH already) | about 0.0005 ETH | $0.80 (covered) |
| Keeper ETH: separate key K (0.005 ETH floor + gas) | 0.0055 ETH | $9.20 |
| **New funds** | | **≈ $25** |

**Actually spent:** gas under $1, plus the round-trip spread (about $0.03). The keeper ETH, USDC and AAPLx all come back.

**Getting under $20** means the keeper's ETH floor has to come down:
- **Use the dev wallet as keeper:** load its key into kms-emu. The wallet then needs ≥ 0.005 ETH plus gas, so add about 0.0045 ETH and the total is about $23. Downside: keeper runs and manual transactions share one nonce, so don't run both at once.
- **Lower the floor:** a test build with `KeeperBalanceMinWei` lowered (one line in `pkg/chains/arbitrum.go`) and the dev wallet as keeper. The total is about $16 of USDC; no new ETH is needed.

### Funded starting state (2026-11-25 00:15 UTC)

Dev wallet `0x3CB6…79A0` on Arbitrum:
- 0.02912 AAPLx token, bought for 10.30 USDC through Enso → Backed (`xstocks`) at $353.68 (tx `0x373fa493…315a`);
- 5.394 USDC;
- 0.00439 ETH for gas.

How it was funded:
- 0.013 ETH bridged from mainnet with the Oku CLI over LI.FI (tx `0x960e25f4…30d3`).
- 0.0095 ETH swapped to USDC with the Oku CLI (`akka` route, 7 bps; tx `0x737b9b94…ac89`). The Oku agent wallet `0x6449…f500` signs, so ETH goes dev wallet → agent and USDC comes back with `--recipient`.

Keeper decision: the dev wallet is also the keeper, and the 0.005 ETH floor stays. To cover it, the dev wallet's mainnet 3.38 USDC, 1.01 USDT and 0.0028 ETH went to the Oku agent, then Oku-bridged (Squid) to native ETH on Arbitrum:
- USDC: tx `0xd99a4fa6…fc77`;
- USDT: tx `0x57c62cdf…76ab`;
- ETH: tx `0xf4ce0ec1…e5b`;
- the agent's Arbitrum leftovers were returned with `oku send` (tx `0x2b89d67d…eaee`).

Dev wallet on Arbitrum after funding: 0.01023 ETH, 5.394 USDC, 0.02912 AAPLx. Deploy and the user cycle need about 0.0005 ETH, which leaves about 0.0097 ETH: above the 0.005 floor, but below the 0.02 warning level, so the keeper logs a low-balance warning each run. While the keeper runs, don't send manual transactions from the dev wallet: they share one nonce.

No contract was deployed at that point.

## Live deployment: instance A (Arbitrum One, 2026-11-25; retired 2026-12-03)

Deployed from commit `656bbda` (poppieOracle) and `fa24821` (oracleSystem). The dev wallet `0x3CB6…79A0` holds every role: oracle and adapter admin, keeper, router and vault governor, fee receiver, and lender (EVC account 0). The borrower is its EVC sub-account 1, `0x3CB68A6762041aa05E762814a8791ca9D98e79A1`.

| Contract | Address | Notes |
| --- | --- | --- |
| PoppieEulerOracle | `0x4651d9C39786fd9e1e0801B5B4a7F4713B410177` | Verified on Arbiscan. maxPriceAge 3600, anchorWindow 86400 |
| PoppieEulerAdapter | `0xE2cCa96ccF150Edd6c64e6963913fBa8804FFbAb` | Verified on Arbiscan. Unit of account USD (`0x…0348`), 18 dp |
| FixedRateOracle USDC/USD | `0x304f2DBbdf3c1f85813a376aB1CD131Dc362Fa3A` | Verified on Arbiscan |
| EulerRouter | `0x7d48bbcAf0bD29d67D2864458368Ec02B4B636a7` | Verified on Arbiscan |
| Kink IRM (Euler factory) | `0x0C7b013cA1d546FCfad91ef984C68aF67740565e` | `scale` branch "Prime" placeholder curve |
| USDC hub (EVK) | `0xC008349b206f5457F8Ed9d0FAFAdF2A1A48e31fe` | Caps 100 / 50 USDC; LTV 50/60 on the escrow; 15% max discount; 10% interest fee |
| AAPLx escrow (EVK) | `0x3b305f7fE4234f3B787a7c725F13FCB0D4806b4F` | Holds the AAPLx V2 wrapper `0x943B…De8f`; cap 1 share; no oracle |

Listing: AAPLx wrapper, 20% circuit breaker, 30% cumulative cap. Seeded at AAPL $356.14 (Yahoo, 18:49 UTC) × wrapper multiplier 1.003802 = $357.494.

| Step | Txs |
| --- | --- |
| Deploy oracle and adapter | `0xdc1f05a4…9698`, `0x998a6f51…b938` |
| configureAssets, adminSetPrice, registerBase | `0xb6dcb651…7b7e`, `0xac4dee87…cfca8`, `0x3de4bb46…11db` |
| Lending stack (18 txs) | `0x5357cea0…d335` … `0xbae29e52…8a53` (`broadcast/DeployLendingArb.s.sol/42161/run-latest.json`) |
| First keeper push, AAPL $356.035 → $357.389 | `0x719c5733…a1c6` (43.5k gas) |
| Lend 5 USDC; wrap 0.029123 AAPLx; escrow 0.029012 shares for sub-account 1 | `0x97178e32…`, `0x56a06622…`, `0x91071b6b…`, `0xa5b186a0…`, `0xcb2e758e…`, `0xda37f27f…` |
| EVC batch: enable collateral and controller, borrow 4.50 USDC | `0x0fd4584c…f3a7` |

**End state (2026-11-25 ~19:00 UTC): active borrow.**
- **Sub-account 1:** owes 4.500001 USDC and holds 0.029012 escrow shares (≈ $10.37).
  - Against the borrow limit: $5.18 capacity vs $4.50 owed.
  - Against the liquidation limit: $6.22 vs $4.50.
- **Hub:** 5.00 USDC supplied, 4.50 borrowed, 0.50 cash.
- **Dev wallet:** 4.894 USDC, 0.01006 ETH, 5.0 hub shares.

### Operating it (instance A, historical)

- **Keeper:** each run was one-shot, fed a hand-entered price; there was no Data Streams feed yet. (Instance C uses the hosted keeper with live Data Streams; see `Instances.md`.)
  1. Write the AAPL stock price from a web quote into `~/.local/state/poppie-arb-test/prices.json`.
  2. Run `ORACLE=0x4651…0177 PRICES=~/.local/state/poppie-arb-test/prices.json ../oracleSystem/scripts/v2/local/arb-keeper-once.sh`.

  Keeper state and logs are in `~/.local/state/poppie-arb-test`.
- **Staleness:** the price goes stale 1 h after the last push. Every account-health check then reverts: borrow, withdraw, and liquidation. Repay still works.
- **Keep the price fresh before any user action:** run the keeper within the hour before it, and never at the same time as a manual transaction (they share one nonce).
- **Next test steps:**
  - liquidate via an LTV cut, as in `test_arb_devWalletSubAccountCycle`;
  - or repay and unwind.

## Mainnet sequence (reference)

1. Dev wallet `0x3CB6…79A0` (key in `.env` as `MAINNET_PRIVATE_KEY`; import into a Foundry keystore before broadcasting). Generate keeper key K for kms-emu, or reuse the dev wallet (see above).
   Buy collateral in market or extended hours: ≥ $10 USDC → AAPLx via Enso (`enso-route.sh` gives the tx).
2. Get live keys (below). Start `vendor-emu` with `VENDOR_EMU_PRIMARY=live`. Its Alpha Vantage echo also gives today's Data Streams price for seeding:
   `curl '127.0.0.1:9022/query?function=REALTIME_BULK_QUOTES&symbol=AAPL'`.
3. `DeployOracleArb` with `KEEPER=<K>`. Then `ListAssetsArb` for AAPLx only, seeded from step 2, minutes before the first keeper run.
4. `DeployLendingArb` with `COLLATERALS=<AAPLx wrapper>`. Verify all contracts on Arbiscan.
5. Run the keeper every 30 min (:15/:45) with the env from `fork-e2e.sh`'s `keeper.env`:
   - point `POPPIE_RPC_URL_ARBITRUM` at real RPCs;
   - remove `POPPIE_CHAINLINK_BASE_URL`;
   - use real Chainlink secrets;
   - point `POPPIE_ALPHAVANTAGE_URL` at the echo until real second-source keys exist.
6. Run the user cycle as in `test_arb_devWalletSubAccountCycle`: the borrower is the dev wallet's EVC sub-account 1. Do it in market hours, or the keeper won't price and borrows revert on staleness.

## Known limits and findings

- **Second-source safety check disabled:** the echo always agrees with the primary, so the gate checks nothing. Replace it with Alpha Vantage premium or Polygon before trusting any price.
- **Market hours only:** prices go stale after 1 h of no pushes (weekends, overnight). Borrowing and liquidation then revert, by design.
- **Run time:** each keeper run spends about 35–55 s walking Backed's whole asset catalogue (`xstocks.API.Statuses`, about 15 pages of about 1–3 s each), out of a 110 s run timeout. It also fetches Data Streams for all 71 names, not just the configured ones. Tracked in POP-77.
- **First keeper run:** it logs `multiplier_bootstrapped` (ERROR) because there is no keeper state yet. This is expected.
- **Empty wrappers:** the AAPLx and SPYx V2 wrappers have zero supply on Arbitrum, so our deposit would be the first.
- **Not production:** EOA admins, no timelocks, no Earn or emergency governor, and a placeholder IRM. Instance A had no hooks; instance C runs P1 on the hub, which is the launch configuration (D19, amended 2026-12-10); its escrows move from P2 (S0) to the stock skim block (S1) with `c-stage.sh` (POP-98). All of this is test-only (POP-50, POP-14, POP-43).

## External asks

Tracked in Linear: POP-84 (Chainlink, second source, RPC) and POP-70 (Backed / Enso route).

- **Chainlink:**
  - ~~Data Streams username and HMAC secret~~ Received 2026-12-02 as a dev set, plus a Candlestick API key (see "Chainlink dev keys" below).
  - **Still open:** entitlement to the Arbitrum equity feed IDs in oracleSystem `pkg/issuers/xstocks/arbitrum_gen.go` and `pkg/issuers/reality/arbitrum_gen.go`. At minimum we need AAPL's and NVDA's regular, extended and overnight v11 feeds; the dev keys can't read any of them yet.
- **Second source:**
  - Alpha Vantage: a premium key with `REALTIME_BULK_QUOTES`; is the BSC `poppie-alphavantage-api-key` on that plan?
  - Polygon: any key with stock snapshots.
- **Backed / Enso:** can an ordinary wallet buy about $4 of AAPLx on Arbitrum, and through which route? Is there a minimum size?
- **RPC:** a second Arbitrum RPC provider, so the keeper's majority check across endpoints actually checks something.

## Chainlink dev keys (2026-12-03)

**Where the keys live:** oracleSystem `.env` (gitignored, mode 600). It holds `STREAMS_USER_ID`, `STREAMS_SECRET` and `CANDLESTICK_API_KEY`. It also has three name mappings so the Go env provider (`pkg/secrets/env.go`) reads those values:
- `POPPIE_CHAINLINK_USER_SECRET=streams-user-id`
- `POPPIE_CHAINLINK_PASSWORD_SECRET=streams-secret`
- `POPPIE_CHAINLINK_APIKEY_SECRET=candlestick-api-key`

The file must use LF line endings: a trailing `\r` breaks authentication when shell scripts source it.

**Data Streams (`api.dataengine.chain.link`, HMAC login):**
- The login works through the production code path (`config` → `EnvProvider` → `chainlink.New`). `go test ./pkg/chainlink/ -run TestFetchLive -v -live` passes. That test reads `POPPIE_CHAINLINK_USERNAME` / `_PASSWORD`, so for now pass `STREAMS_USER_ID` / `STREAMS_SECRET` under those names.
- The account can read **51 feeds**, all of which returned current prices: 19 v8 and 32 v11. `/api/v1/feeds` gives no names.
- We identified the v8 feeds by matching them to candlestick closes: AAPL, NVDA, META, AMZN, MSFT, GOOGL, TSLA, COIN, CRCL, QQQ, SPY, NFLX, ORCL, INTC, HOOD and MSTR (16). Three are unidentified (closes ≈ $183.89, $139.45 and $98.83; not in the candlestick equities list). The v11 feeds can't be matched this way because they report extended-hours prices.
- **Gap: these are mostly not the feeds our keeper config uses.**

| Config | Configured feed IDs readable | Assets fully covered (all 3 sessions) | Partial | None |
|---|---|---|---|---|
| Arbitrum xStocks (71 names) | 22 / 193 | 1 (BLSH, which has a single configured feed) | 16 (AMD, ASML, BABA, BMNR, BX, CBRS, CLSK, CRCL, CSCO, GOOGL, IBM, PLTR, QCOM, SPY, TBLL, UNH) | 54 |
| Reality rAAPL / rNVDA | 0 / 6 | 0 | 0 | 2 |

  - The configured AAPL v11 regular feed returns **HTTP 401**, so the problem is entitlement, not a missing feed.
  - 26 of the readable feeds appear nowhere in our config.
- **What this means:** with these keys, the configured v11 feeds can't price AAPLx, rAAPL or rNVDA. The options:
  - Ask Chainlink to entitle the configured v11 feed IDs (preferred; still open, POP-84).
  - For dev only, point the assets at the readable v8 feeds. v8 has a single feed with no extended or overnight sessions, and the keeper selects the schema from the feed-ID prefix. Instance C did this from 2026-12-03. Since 2026-12-07 (POP-98), every name carries both its v11 session feeds and its v8 all-hours feed. The keeper prices from whichever one the keys can read, so no override is needed (`deployments/arbitrum-reality-assets.json`).

**Candlestick API (`priceapi.dataengine.chain.link`):**
- Login is `POST /api/v1/authorize` with `login=<STREAMS_USER_ID>`, `password=<CANDLESTICK_API_KEY>`. It returns a JWT valid for 24 h.
- Requests need a `User-Agent` header; Cloudflare rejects requests without one (error 1010).
- 162 symbols, in the groups crypto, forex and equities. The 28 equities are AAPL, AMZN, AVGO, COIN, COST, CRCL, GLD, GOOGL, HOOD, INTC, JPM, LLY, META, MRK, MSFT, MSTR, NFLX, NVDA, ORCL, PG, QQQ, SPY, TSLA, UNH, VTI, V, WMT and XOM, each with a `USD` suffix.
- `/api/v1/history` returns open/high/low/close bars as 1e18-scaled integers. Daily bars for AAPL and NVDA were checked.
- Planned uses: back-testing the second-source and tolerance thresholds, split handling, and the rehearsal windows. No Go client exists yet; the client's unused `apiKey` field is the intended slot.
