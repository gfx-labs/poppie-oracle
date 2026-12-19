# Production keeper specification

This document sets out what the production keeper for Poppie v2 on Arbitrum must do. It covers the run loop, price selection, the D11 stock-price gate, the per-issuer multiplier gates, chunked pushes, the sequencer gate, the halt latch, keeper state, signing, failover, the D21 emergency pause path and observability. It also catalogues every skip, alert and page code, every configuration knob, the deployment manifest the keeper reads, the corporate-action calendar, the data vendors the keeper needs, and the recommendations for the production build. The rationale is `../design/Design.md` ("Prices and closed markets", "Corporate actions", "Issuer pause windows", D11, D14, D21). The evidence comes from `../evidence/Keeper.md` (KEEP-*), `../issuerResearch/Reality.md` (RE-*) and test instance C (`../evidence/TestInstanceC.md`).

**Status:** guideline for the production build. Reference implementation: oracleSystem branch `v3` (github.com/jbarber13/poppieKeeper): `cmd/poppie`, `internal/keeper`, `internal/decide`, `internal/datastreams`, `internal/quotes`, `internal/reality`, `internal/issuer`, `internal/state`, `internal/chain`, `internal/alert`, `internal/profile`, `internal/authority`, `deploy/`. Code references give the file and the function (or the constant or type) in that branch. Values here are recommendations with a method; risk values belong to `Parameters.md`, alerts to `Monitor.md`, runbooks to `Operations.md`.

## 1. Scope and posture

### What the keeper is

- One long-lived service that pushes prices to `PoppieEulerOracle.keeperPushPrices` from one KMS key (D14). It owns the state, the signer and the nonce. It calls no other contract, except `pauseAssets` on the D21 emergency path (requirement K-60).
- Price per token = Chainlink Data Streams stock price × the issuer multiplier read on-chain at one pinned block (D11).
- Launch scope: Reality rTokens only, one hub (D10, D20). xStocks is a parked module and does not gate launch.
- The keeper is trusted. A wrong push within the breaker and cumulative cap goes live at once (`../design/Design.md`, "What the oracle enforces [v1]"). Its blocking gates are the defence. When in doubt it skips the name and lets the price go stale; it never pushes a second source's price.

### What the reference implementation is

oracleSystem `v3` is a functional MVP and proof of concept, handed to the production team. It replaces the deleted `v2` keeper, a batch job run every 30 minutes with separate binaries. It implements the gates in this document, passes `make check` (gofmt, vet, staticcheck, govulncheck, race tests including anvil tests) and the fork suite `make test-fork` (26 scenarios on an anvil fork of Arbitrum, `test/arbfork`), and has run hosted against instance C with live Data Streams since 2026-12-18 (Fly app `poppie-arb-keeper`; the first push priced 61 names in one transaction). The `v2` keeper was rehearsed on a Tenderly VNet through a real Reality split (KEEP-29) and ran on C from 2026-12-04 to 2026-12-18. Soak of v3: POP-122.

It is not meant to be production-ready as it stands. The production team makes it production-ready mainly by swapping in paid tiers and real credentials (the table in `../README.md`, "MVP to production: what to swap"). The keeper encodes this as tiers (`internal/keeper/status.go` `Relaxed`, `Gaps`; `cmd/poppie/main.go` `configCmd`):

- **`test`** (instance C) starts with one WARN that lists every relaxed guarantee.
- **`production`** refuses to start while any of these is missing: a KMS signer (not a local key); at least one second price source (D11); two or more RPCs with a quorum (not implemented); a shared state store (not implemented); a Discord webhook; Data Streams DON signature verification (POP-123, not implemented). `poppie config validate --tier production` prints the list.

This document is the requirement and the reference code is the worked example. Owner, repository and infrastructure of the production build: POP-119.

### What production must close

| Gap in the reference implementation | Where | Production requirement |
| --- | --- | --- |
| Signer is a local key (`KEEPER_PRIVATE_KEY`); the GCP KMS signer is implemented and tested but not deployed | `cmd/poppie/main.go` `newSigner`; `internal/chain/kms.go` `NewKMS`, `KMS.SignTx` | A KMS HSM key on a dedicated key ring (K-56, K-59) |
| Keeper state is one file `state.json` on the Fly volume: flock, generation compare-and-swap, atomic replace, volume snapshots kept 30 days. One machine, one writer | `internal/state/store.go` `Store.Save`, `Store.Load`, `Store.Init`; `deploy/fly.toml` | A shared store with conditional writes and versioned backups: GCS, POP-124 (K-50 to K-54) |
| One RPC endpoint (`POPPIE_RPC_URL`); no quorum code. The test keeper uses the public arb1 RPC with a 1M-block `eth_getLogs` range, because Alchemy's free tier caps `eth_getLogs` at 10 blocks (live finding, 2026-12-18) | `internal/chain/client.go` `Dial`; profile `follower.max_range_blocks` | At least two independent providers for the read quorum, plus a paid RPC for the registry log scan (K-71, K-72) |
| Second source: `internal/quotes` has Alpha Vantage and Polygon clients, but the test tier runs with `stock_gate: off`, so D11 is not enforced there (logged as `stock_gate_off`) | `internal/quotes/quotes.go` `NewAlphaVantage`, `NewPolygon`; profile `stock_gate` | One or two contracted real-time vendors, gate on (K-15 to K-22, section 6) |
| Data Streams reports are read over TLS with HMAC authentication; the DON signatures in `fullReport` are not verified | `internal/datastreams/datastreams.go` `Decode` | Signature verification, POP-123 (K-14) |
| Pages go to a Discord webhook (optional in the test tier) | `internal/alert/alert.go` `Discord` | A paging tool with escalation, acknowledgement and an API (`Monitor.md`, section 8) |
| Operator tool: `poppie state ...` appends to `operator.log` with operator and reason, and the service applies it. No second person approves a clear | `internal/state/oplog.go` `Store.AppendOp`, `ApplyOps` | Second-person approval of clears (K-55) |
| D21 trigger and pause run in the keeper (F1). There is no intent registry and no market-reference deviation test: every `AdminPriceForced` on an unpaused asset is unexpected | `internal/keeper/d21.go` `Keeper.trigger`, `processPauses` | Where the production trigger lives, intents and the deviation test: POP-119 (K-60, K-66; `Monitor.md`, section 5) |
| Reorgs in the Reality log scan: the cursor holds a block number and hash, and `reorg_detected` pages | `internal/state/state.go` `Cursor`; `internal/decide/codes.go` | Re-check the trailing range each run, keyed by block hash, or scan only to a confirmed block (K-35; POP-99) |
| Calendar is part of `state.json`, edited through the operator log; no second-person review | `internal/state/state.go` `CalendarEvent`; `internal/state/oplog.go` `applyOp` | Reviewed calendar entries (section 5) |

## 2. Requirements

Each requirement has an ID (K-n), the rule ("must" or "should") with its reason, an acceptance criterion, and the evidence. "Ref" points at the reference implementation (oracleSystem `v3`) and says whether the requirement is met there; fork scenarios are in `test/arbfork` (`make test-fork`).

### 2.1 Run loop and schedule

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-1 | **Must** run as one long-lived process on a fixed cadence (profile `cadence`, 30 minutes), one cycle at a time. Reason: `maxPriceAge` is 1 h, so one missed cycle still leaves the price fresh. | One process owns the loop; a second writer's save fails with `state_conflict`. | BSC schedule. Ref (changed from v2: the `:15`/`:45` batch job, run lock and `run_overlap` are gone): `internal/keeper/keeper.go` `Keeper.Run`; `internal/state/store.go` `Store.Save` |
| K-2 | **Must** bound each cycle (profile `keeper.run_timeout`, 1 m 50 s in the reference) so it ends before the next. Every external call must have its own timeout inside that budget. | A hung vendor or RPC call ends the cycle cleanly, as a classified failure. | KEEP-9; ref `internal/keeper/cycle.go` `Keeper.Cycle`; `internal/httpx/httpx.go` `New` (per-call timeout) |
| K-3 | **Must** follow this order each cycle: halt latch → keeper-address and balance checks → sequencer gate → pin a block → oracle reads → Data Streams fetch → issuer reads at the pinned block → second-source fetch → per-name decision → chunked submit → save state. Reason: the latch and the checks stop a bad keeper before any vendor work; the gates need every input from one moment. | Code review against this order; fork scenario `TestCleanPush`. | Ref: `internal/keeper/cycle.go` `Keeper.Cycle`, `gather`, `push`; `internal/decide/decide.go` `Run` |
| K-4 | **Must** do vendor and issuer work only for names configured and seeded on the oracle. Names in the keeper's list that the oracle does not know are planned skips (`not_configured`, `unseeded`). Drift between the deployment manifest and the oracle is not the keeper's job (K-75). | Run against an oracle with 2 of 3 names configured: no Data Streams or issuer calls for the third. | Ref: `internal/decide/codes.go` (`not_configured`, `unseeded`: Info); `internal/chain/oracle.go` `Oracle.Configs` |
| K-5 | **Must** isolate names. Any per-name failure (feed, quote, issuer read, gate) skips only that name. Only run-level failures fail the run (K-44). | One name's issuer read fails; every other name pushes; the run succeeds. | KEEP-8; ref `internal/decide/decide.go` `decideName`; fork scenarios `TestFailedChunkSkipsOnlyItsNames`, `TestBatchRevertDropsAndPages` |
| K-6 | **Must** count unplanned skips per name across cycles, page when a name is skipped on `keeper.skip_page_streak` (2) consecutive cycles in a priced session, and reset the count on a push or a planned skip. Planned skips (Info class in section 3: market closed, no session feed, regular-open grace, a session no second source covers, pending split, not configured, unseeded, operator hold) never page. | Two consecutive `no_fresh_second_source` skips produce `consecutive_skips/no_fresh_second_source`, class page; a `market_closed` in between resets it. | KEEP-12, KEEP-21; ref `internal/decide/decide.go` `recordSkip`, `Landed`, `SubmitSkip`; `internal/decide/codes.go` `StreakPrefix` |

### 2.2 Price selection (Data Streams)

The selection follows Chainlink's 24/5 US Equities guide (POP-108, closed: its checks are in v3). Ref `internal/decide/select.go` `Select`, `check`; decoding in `internal/datastreams/datastreams.go`. Limits are in the profile `data_streams` block (section 4.2).

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-7 | **Must** take the report schema from the feed ID prefix (`0x0008` v8, `0x000b` v11) and require the exact blob length (288 or 448 bytes). Read fields at Chainlink's fixed word positions: v11 mid 6, `lastSeenTimestampNs` 7, bid 8, ask 10, `marketStatus` 13; v8 `lastUpdateTimestamp` 6, mid 7, status 8. Never use `lastTradedPrice`. Reason: the BSC keeper guessed the schema from length and once read a timestamp as a price. | Offline decoder tests on saved real reports for each schema; a wrong-length blob is rejected. | KEEP-15; POP-108; ref `internal/datastreams/datastreams.go` `Decode`, `Normalize` |
| K-8 | **Must** fetch feeds concurrently with a bound (8 in flight), summarise unentitled feeds (HTTP 401/403) in one warning per run, and retry HTTP 429 with backoff. **Should** use a separate Data Streams key per consumer (keeper, admin UI, tools): the admin dashboard sharing the keeper's key caused 429s on instance C. | 83 names × up to 4 feeds fetched inside the run budget; one `feed_not_entitled` line per run. | KEEP-15, KEEP-16; POP-106 ("Rate limit"); ref `internal/datastreams/datastreams.go` `Client.Fetch` (profile `data_streams.fetch_concurrency` 8), `StatusNotEntitled`; `internal/httpx/httpx.go` `retryable` |
| K-9 | **Must** match each feed to its own session by its reported `marketStatus`: the v11 regular feed only in regular hours, extended in pre- and post-market, overnight overnight; the v8 all-hours feed whenever it reports open (regular hours in practice). Reason: outside its session a v11 feed reports the current status with its own stale price (AMD overnight +3.5% vs regular during post-market, 2026-12-07). Of the in-session reports that pass K-10, the one whose mid changed most recently wins. | Selection unit tests per session; a post-market run never uses the overnight feed. | POP-108; ref `internal/decide/select.go` `SessionFeed.Serves`, `Select` |
| K-10 | **Must** reject an in-session report on any of: report age over `data_streams.report_max_age` (`no_fresh_primary`); a zero mid (`zero_mid`, pages); mid age by `lastSeenTimestampNs` (v8: `lastUpdateTimestamp`) over the session limit (`mid_stale`); spread (ask − bid)/mid over the session limit when bid and ask are non-zero (`wide_spread`). Reason: a report can be fresh while its mid is frozen. When every feed fails, report the most serious reason (zero mid, then spread, mid age, report age). | Selection tests for each case; fork scenario where a frozen mid is skipped, not pushed. | POP-108; ref `internal/decide/select.go` `check`, `rank`; `internal/datastreams/datastreams.go` `Report.Spread`; fork scenarios `TestFrozenMidSkipped`, `TestWideSpreadAndZeroMid` |
| K-11 | **Must** treat status 0 (unknown) with no serving feed as an unplanned skip at Warn (`market_status_unknown`), not as closed. **Must** treat "market open but no readable feed for this session" as planned (`no_session_feed`) and "every feed closed" as planned (`market_closed`). | Unit tests. | POP-108 decisions (2026-12-09); ref `internal/decide/select.go` `Select` (`market_status_unknown` Warn, `no_session_feed` and `market_closed` Info); fork scenario `TestMarketClosedIsQuiet` |
| K-12 | **Must**, for `data_streams.regular_open_grace` (10 min) after 09:30 ET, treat a regular-session mid last updated before the open as a planned skip (`regular_open_pending`); after the grace it is `mid_stale`. Reason: the regular feed can carry the previous close for seconds to minutes after the open. No fallback to the extended feed. | Unit test at 09:31 and 09:41 ET. | POP-108; ref `internal/decide/select.go` `check` (applies to the regular and all-hours feeds only) |
| K-13 | **Must** report a failed check in a session the keeper does not price (no second source covers it: overnight today) as the planned `no_second_source_for_session`, not `mid_stale`. Reason: otherwise frozen overnight mids during the exchanges' 20:00–21:00 ET pause would warn on every name. | Overnight run with a frozen mid logs Info only. | Ref v3: met when the stock gate is on (production tier): `internal/decide/decide.go` `decideName` turns a failed Data Streams check in a session the gate does not price into the planned `no_second_source_for_session` (`decide_test.go`). The test tier runs `stock_gate: off`, which prices every session (`internal/profile/profile.go` `StockGate.Prices`), so on instance C a frozen overnight mid is `mid_stale` (Warn) |
| K-14 | **Should** verify Data Streams report signatures, by an off-chain verification method or an `eth_call` to the Arbitrum verifier proxy, and record the method chosen. Reason: the reference trusts the REST response over TLS and HMAC authentication; it does not check the DON signatures in `fullReport`. The production tier refuses to start until it does. | If implemented, a tampered report is rejected. | Ref `internal/datastreams/datastreams.go` `Decode` reads the blob only; POP-123 (not implemented) |

### 2.3 D11 stock-price gate

D11 (amended 2026-12-11): the second source is mandatory, the gate blocks, and it fails closed. Ref `internal/decide/gates.go` `Stock`, `GateSession`; clients in `internal/quotes`. The test tier runs with `stock_gate: off` (D11 not enforced, logged as `stock_gate_off`); the production tier refuses to start without a second source (K-15).

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-15 | **Must**, in the production tier, refuse to start with no second source configured. The test tier starts with the gate off, logs `stock_gate_off` (Info) and lists the relaxed guarantee in its start-up WARN. Reason: a keeper that runs with no source can only skip every name, and an operator could mistake it for a healthy idle keeper. | `poppie config validate --tier production` with no second source fails and lists it. | D11 amended; ref `internal/keeper/status.go` `Relaxed`, `Gaps`; `internal/decide/codes.go` (`no_second_sources` page, `stock_gate_off` Info). Changed from v2: tiered |
| K-16 | **Must** compare the Data Streams stock price with each second source's quote of the same ticker **before** the multiplier. Pass only if at least one fresh source agrees within the session tolerance and no fresh source disagrees. Never push the second source's price. | Fork scenario: one source 5% off blocks and pages; one stale and one agreeing pushes. | `../design/Design.md`, "Price sources and cross-check"; ref `internal/decide/gates.go` `Stock`; fork scenario `TestSecondSources` |
| K-17 | **Must** use the vendor's own quote timestamp, drop quotes older than the session's maximum age (placeholders: 5 min regular, 15 min extended; profile `stock_gate`, per session) and drop quotes dated ahead of now by more than the future skew. A stale or missing quote is no data, never agreement. Outside regular hours an Alpha Vantage quote counts only from `extended_hours_quote`; the previous `close` is never used. | Vendor client tests on session fields; a stale quote alone fails closed. | KEEP-3, KEEP-18, KEEP-21; ref `internal/decide/gates.go` `Stock` (stale, future, missing); `internal/quotes/quotes.go` `AlphaVantage.Quotes`, `inRegularSession` |
| K-18 | **Must** fail closed: no fresh agreeing quote → skip (`no_fresh_second_source`, Warn, pages on the second run). A disagreement → skip and page now (`second_source_disagrees`). Every configured source failing during a priced session → one page per cycle (`second_sources_unavailable`); the cycle itself still succeeds and the latch is untouched. | Both sources down: no push, one page, latch streak 0. | KEEP-8; ref `internal/decide/gates.go` `Stock`; `internal/decide/codes.go`; fork scenario `TestSecondSources` |
| K-19 | **Must** price only the sessions that have a tolerance and quote age configured; any other session is the planned `no_second_source_for_session`. Overnight has no entry today, because no contracted vendor quotes it. Add an overnight entry only together with a vendor that covers it. | Overnight run: every name planned-skipped, nothing pages. | KEEP-18; ref `internal/decide/gates.go` `Stock` (`no_second_source_for_session`); see K-13 for the selection checks that run first |
| K-20 | **Must** use calibrated tolerances, per session, before launch. The v2 reference values (2% regular, 3% extended) were placeholders; the v3 test tier has none (gate off). Method: at least two weeks of shadow recordings of the contracted vendors against Data Streams; regular hours about 2% from first data (99th percentile 0.17%, max 0.82% Yahoo vs Nasdaq); extended hours by liquidity band, since the extended 99th percentile was 1.4% and the maximum 6.6%. Values go in `Parameters.md`. | Tolerance table in `Parameters.md` with the shadow data cited. | KEEP-18; POP-118 |
| K-21 | **Must** refuse a non-positive or infinite primary price inside the gate (`invalid_primary_price`, pages), as a backstop to K-10. | Unit test. | POP-108; ref `internal/decide/gates.go` `Stock` (`invalid_primary_price`, page) |
| K-22 | **Should** be configurable as one or two vendors with the rule "at least one agrees, none disagrees". Recommended: two, so one vendor outage does not stop pricing (at `maxPriceAge` 1 h every name goes stale within the hour of a sole vendor's outage). | Config with two vendors; one down → pushes continue. | `../design/Design.md` ("Price sources and cross-check"); ref `internal/decide/gates.go` `StockInput.Sources`; clients `internal/quotes` (Alpha Vantage, Polygon) |

### 2.4 Multiplier gates (per issuer)

The keeper is issuer-agnostic. Each issuer is a module with one interface: a per-run read of its configured names at the pinned block, per-name notices, a per-name gate returning the multiplier, a skip code, alerts and whether the skip is planned or pages, and a hook after a push lands (`internal/issuer/issuer.go` `Issuer`, `Registry`; KEEP-23). Each profile asset names its issuer (`reality`); an asset whose issuer has no module is `no_issuer` (page); `Registry.Check` validates every asset against the modules. Reality is the only module in v3.

#### Reality (launch issuer)

The rToken is the oracle base. Price = equity × `uiMultiplier()` / 1e18. The multiplier carries splits only and steps when Reality's admin Safe executes a registry action; nothing is scheduled on-chain (RE-1, RE-2). Ref `internal/reality` (`issuer.go`, `gate.go`, `book.go`, `events.go`, `reader.go`); state in `internal/state/reality.go`.

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-23 | **Must** read, at the pinned block, the beacon's `implementation()` and, per token, `uiMultiplier`, `paused`, `rebaseIndex`, ERC-165 `0xa60bf13d`, `actionOracle()` (`0x7b377df0`) and `isDelisted()` (`0x4ad09aa5`), in batched multicalls. A failed call fails only that token (`issuer_read_failed`, pages); an RPC failure fails the run. | Unit and fork tests. | RE-1, RE-20; ref `internal/reality/reader.go` `read`, `decodeState` (multicalls of at most profile `multicall_max_calls` 400) |
| K-24 | **Must** check steps, never levels. Compare only the multiplier step since the last accepted push with one executed registry action and one calendar entry. Never compare a Reality multiplier with a cumulative split factor or another issuer's multiplier. Reason: rHON's multiplier is 0.25 against HON's real factor 0.5, and Reality keeps it (mint and redemption price rHON at HON × 0.25). | No code path reads a cumulative factor; rHON prices at its current multiplier. | KEEP-30; RE-4, RE-19, RE-21; ref `internal/reality/gate.go` `Gate` |
| K-25 | **Must** accept a step only if exactly one executed Rebase action since the last accepted push matches it within 0.1%, **and** an unused calendar `split`, `reverse_split` or `approval` within 4 days of the action's effective time has the same ratio. Each action and each calendar entry explains one step only; a dividend never explains a step. Anything else skips and pages (`unexplained_multiplier_change`). | Fork scenario `TestRealityDuplicateExecution` (rHON double execution pages). | KEEP-25; RE-4; ref `internal/reality/gate.go` `Gate` (profile `reality.ratio_tolerance` 0.001, `calendar_window` 96 h) |
| K-26 | **Must** hold, never price through the gap between Reality's step and split-adjusted equity: push as usual before the effective time; `split_pending` (planned) from the effective time until executed, for up to 4 h; after execution, `split_regime_pending` (planned) while equity × new multiplier is closer to last × ratio than to last; page if that hold lasts past 09:30 New York on the ex-date + 2 h. Push the 0% move once equity is split-adjusted. | `TestRealitySplitRegime`, `TestRealityReverseSplit`; VNet rehearsal. | KEEP-24, KEEP-29; RE-5, RE-13; ref `internal/reality/gate.go` `Gate`, `regime` (`split_pending`, `split_regime_pending` Info; `split_regime_overdue` page; profile `pending_grace` 4 h, `regime_grace` 2 h) |
| K-27 | **Must** page once when an action is past effective + 4 h and unexecuted (`registry_action_unexecuted`), keep pricing while equity is unmoved, and hold with a page (`split_not_executed`) if the equity source is already post-split. Watch open actions for the registry's full execution window (120 days after the action date; 24 h before it is also allowed). | Open actions older than 4 h still tracked at day 100. | RE-4, RE-20 (`ActionNotInExecutionWindow`); ref `internal/reality/gate.go` `Config.Open` (profile `reality.execution_window` 2880 h = 120 days) |
| K-28 | **Must** page once per action when an open Rebase action repeats the ratio of an action already executed on the same token (`registry_duplicate_open`). Reason: Reality's cancellation bug left 33 such actions executable on 2026-12-10; executing one applies the step twice. The check is non-blocking until the action executes, when K-25 pages. **Must** also run the open-action sweep (`script/arbitrum/reality-open-actions.py`) as a listing check. | Unit test with an executed and an open duplicate; page fires once. | RE-14, RE-19; KEEP-30; ref `internal/reality/gate.go` `DuplicateOpen`; `internal/reality/issuer.go` `Issuer.Gate` |
| K-29 | **Should** page when an `ActionUpdated` changes the ratio, date or status of an action already seen (`registry_action_updated`, proposed). Reason: `updateAction()` can change a `Valid` action in place; status `Invalid` cancels without an `ActionCanceled` event. The reference takes the latest update per id and treats `Invalid` as cancelled, but does not alert on the change. | Unit test with two updates to one id. | RE-20; POP-99. Ref v3: not implemented (no `registry_action_updated` code in `internal/decide/codes.go`) |
| K-30 | **Must** stop pricing a name `isDelisted()` turns true (`reality_delisted`, pages; repeated by the 24 h reminder, K-69) and keep it held after a relist (`reality_relisted`, pages) until a person clears it with `poppie state clear-delisted` (K-55). Reason: a delisted token is worthless; the flag is reversible by Reality's admin Safe and blocks no transfer, so a relist must not resume pricing on its own. The Oracle Safe then pauses the asset and the name is wound down (`Operations.md`). | Fork test on rEA or a VNet `delist()`. | RE-18, RE-20; ref `internal/reality/issuer.go` `Issuer.Gate`, `halt`; `internal/reality/reader.go` `decodeState`; `internal/state/oplog.go` `applyOp` (`clear-delisted`) |
| K-31 | **Must** halt every Reality name and page when the beacon returns an implementation other than the reviewed one (`reality_beacon_changed`), and halt a token whose `actionOracle()` differs from the configured registry, whose `rebaseIndex` ≠ 1e18, or which loses ERC-8056 (`reality_registry_replaced`, `reality_rebase_index_set`, `reality_not_erc8056`). Reason: one Safe can upgrade all 3,338 tokens at once with no timelock, to code that may change balances (RE-3, RE-7). | `TestRealityBeaconUpgrade`, `TestRealityRegistryReplaced`. | KEEP-26; RE-3, RE-7; ref `internal/reality/issuer.go` `Issuer.halt`, `Issuer.Gate`; `internal/decide/codes.go` (all four codes page) |
| K-32 | **Must** record a beacon `Upgraded` event to an implementation other than the reviewed one, or a registry replacement, as a persistent trip that halts until a person clears it (`poppie state clear-trip`), even if reverted on-chain. A beacon upgrade to the reviewed implementation (profile `reality.implementation`) or before state init is not a trip (`reality_beacon_upgraded`, Info). A registry set from the zero address is token creation (`reality_registry_initialised`, Info), not a trip. | Both fork tests stay halted after the on-chain revert; an upgrade to the reviewed implementation does not trip. | KEEP-26, KEEP-28; RE-16; ref `internal/reality/issuer.go` `Issuer.Apply`, `beaconHistory`; `internal/reality/book.go` `Book.Apply`; oracleSystem commit `c48008c`. Changed from v2: the reviewed implementation no longer trips |
| K-33 | **Must** scan the registry, the beacon and the listed tokens for `ActionUpdated`, `ActionExecuted`, `ActionCancelled`, registry replaced, `Upgraded`, `Delisted`, `Relisted` and `ExpirationDurationUpdated`, counting each event only from the contract that emits it. A changed execution window pages (`reality_execution_window_changed`) without halting. An undecodable log pages (`reality_log_undecodable`, new in v3). | Decoder tests against real logs. | RE-20; ref `internal/reality/events.go` `Decode`; `internal/reality/issuer.go` `Issuer.emits`, `Issuer.Filter`; `internal/chain/follower.go` `Follower` |
| K-34 | **Must** hold every Reality name (`reality_registry_incomplete`, unplanned, pages on the second run) while the scan is behind head or failed. Reason: an unseen execution would look unexplained. | Fork scenarios; scan error mid-cycle holds. | KEEP-26; ref `internal/reality/issuer.go` `Issuer.halt`; `internal/decide/codes.go` (`reality_registry_incomplete` Warn; `follower_catching_up` Info) |
| K-35 | **Must** handle reorgs in the registry scan. Recommended: scan to head each run (so executions are seen promptly), then re-scan a trailing window each run and replace that window's events by block hash; the window must reach at least Arbitrum's `safe` block (measure the usual lag on the chosen RPC providers). A step whose executing block is not yet below `safe` and not yet seen should hold, not page. | Fork test: an event removed by a reorg is dropped from the book. | POP-99; KEEP-27 ("No reorg handling yet"). Ref v3: the cursor holds the block number and hash (`internal/state/state.go` `Cursor`), the profile sets `follower.pin_depth` 20, and `reorg_detected` pages (`internal/decide/codes.go`); the trailing-range replacement above is not claimed |
| K-36 | **Must** bootstrap a fresh book from far enough back to see every action still executable: the reference looks back 125 days (120-day window plus margin: profile `follower.initial_lookback_blocks` 43,200,000) and prunes actions 125 days after their effective time (`reality.prune_after` 3000 h). **Should** make bootstrap fast: with the v3 profile (`follower.max_range_blocks` 1,000,000 per `eth_getLogs`) catch-up takes about 45 requests on the public arb1 RPC, during which every Reality name is held (`follower_catching_up`). Alchemy's free tier caps `eth_getLogs` at 10 blocks, which is why the test keeper does not use it (live finding, 2026-12-18); a paid log RPC is a production item (K-72). | Measured time from empty state to all names priced, under 1 cycle with the chosen method. | POP-99; RE-20; ref `internal/chain/follower.go` `Follower.step`, `rangeLimited`; `internal/reality/book.go` `Book.Prune`; oracleSystem commit `d420340` |
| K-37 | **Must** warn ahead of a calendar dividend whose expected ex-date drop (amount ÷ equity, or 1 − 1/ratio) exceeds the per-push breaker (`dividend_exceeds_breaker`), **once per dividend** (the v2 reference repeated it every run, KEEP-29; v3 keeps one-shot marks, `Book.AlertOnce`). Reason: Reality dividends never touch the multiplier, so the drop goes through the stock gate and breaker; a drop over the breaker leaves the name stale until `adminSetPrice`. | Unit test: one warning per dividend. | KEEP-27, KEEP-29; RE-9, RE-15; POP-99; ref `internal/reality/gate.go` `DividendWarnings` (profile `reality.dividend_lookahead` 24 h); `internal/decide/codes.go` (`dividend_exceeds_breaker` Warn) |
| K-38 | **Should** cross-check calendar dividends against registry `Distribution` actions for the warning only, never to accept a price. | Unit test. | RE-15; POP-99 |
| K-39 | **Must** treat a paused rToken as `issuer_paused` (unplanned, pages on the second run). Reason: since 2026-10-17 Reality pauses only issuance around actions; a transfer pause is unplanned. Never pause the oracle for an issuer pause. | Fork test on an rToken pause. | RE-8; D8; `../design/Design.md`, "Issuer pause windows"; ref `internal/decide/codes.go` (`issuer_paused` Warn) |
| K-40 | **Must** support a per-deployment Reality entry (registry, beacon, reviewed implementation, scan start block) and refuse to price a deployment without one. Ethereum (RE-17) needs its own entry before any Ethereum rToken is used. | Validation error for a profile with no entry. | RE-17; POP-99; ref v3: profile `reality` block (`registry`, `beacon`, `implementation`, `follower.start_block`), `internal/profile/profile.go` `Reality.validate`, `Profile.Validate` |

**Listing checks the keeper relies on:** `Operations.md`, section 3.1. The keeper enforces the delisted and control checks every run; the others are checked before listing.

#### xStocks (parked; not at launch)

The v2 module was removed from the reference in v3 (oracleSystem commit `8149ac4`; `internal/issuer` has only Reality). Summary of its rules, kept as the requirement for when xStocks is listed (POP-72):

- Price the V2 wrapper with `convertToAssets(1e18)`, which must equal the token's `getCurrentMultiplier()`; else skip and page (`wrapper_token_mismatch`).
- Poll `newMultiplier` and `newMultiplierActivationTime` (87% of tokens emit no schedule events, KEEP-5). Call Backed's multiplier API only for a name with a pending schedule, a changed multiplier or no stored reference (KEEP-6).
- Skip while a `Split` or `ReverseSplit` is pending (planned), and when activation is within 5 min of the read block (planned) (KEEP-10, KEEP-12).
- Page on a schedule missing from the API, an API mismatch, an `Administrative` reason (pending or activated since the last push), or a change with no calendar match (KEEP-11, KEEP-12, KEEP-21).
- Accept exact management-fee steps, (1 − fee)^k (KEEP-13); dividends without a ratio up to +5% (KEEP-14).
- Page on Backed's wind-down signals (`Issuance` missing from `allowedOperations`, or trading halted) without stopping pricing (KEEP-20).
- Known gaps of the v2 module: calendar entries were not marked used, so one entry could explain several steps inside the 7-day lookback; Backed's status catalogue walk cost 35–55 s per run.

### 2.5 Breaker preflight

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-41 | **Must** simulate the oracle's per-push breaker and cumulative cap off-chain, including anchor rotation, for each name at the pinned block's time, and skip names that would fail (`guard_skip`, unplanned, pages on the second run). Reason: one failing entry reverts the whole batch. | `CheckGuardsAt` tests; a name the contract accepts after anchor rotation is not dropped. | KEEP-21 (8); ref `internal/decide/gates.go` `CheckGuards`, `CheckGuardsAt`; `internal/decide/decide.go` `decideName` (`guard_skip` Warn) |
| K-42 | **Must**, if a chunk reverts on a guard error anyway, drop the name the revert names, page for it at once (`batch_revert`), and retry the chunk once without it. | Fork scenario `TestBatchRevertDropsAndPages`. | KEEP-22; ref `internal/chain/errors.go` `DecodeRevert`, `RevertError.HasAsset`; `internal/keeper/cycle.go` `Keeper.sendChunk`, `submit`; `internal/chain/sender.go` `Sender.estimate` (revert decoded at estimate) |

### 2.6 Chunking and gas

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-43 | **Must** chunk pushes (profile `sender.max_batch`, 100 in the reference) and send chunks in sequence from one nonce stream (the sender is the sole nonce owner). A failed chunk skips only its names (`chunk_failed`, counted in their streaks); the run fails only if no chunk lands. Size check: a 500-asset push measured 3.55M gas (A7), 14.7k gas per asset on a first push after seeding (KEEP-16), far under Arbitrum's 32M per-transaction limit, so 100 per chunk (at most about 1.5M gas) leaves wide margin and limits the blast radius of one failure. Estimate gas per chunk, add the limit buffer (`sender.gas_limit_buffer_bps` 5000 = 50%) up to `sender.max_gas_limit` (10M), and cap the fee at `sender.max_fee_per_gas_wei` (1 gwei). | Fork scenarios `TestChunking`, `TestFailedChunkSkipsOnlyItsNames`. | KEEP-16; A7; ref `internal/keeper/cycle.go` `Keeper.push`, `sendChunk`; `internal/chain/sender.go` `Sender.Submit`, `GasLimit`, `Fees`. The v2 retry at 2 × gas used is not in v3 (resend is in `Sender.broadcast`) |

### 2.7 Sequencer gate and grace

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-47 | **Must** read Chainlink's Arbitrum sequencer uptime feed (`0xFdB6…697D`, profile `sequencer_feed`) each cycle and not push while it reports down, while its round has `startedAt = 0`, or within the grace period after it comes back (profile `keeper.sequencer_grace`, 20 min placeholder). Reason: users need time to repay or add collateral before liquidations resume. Downtime logs at Error. **Must** log the grace period at Warn, not Error, so a restart pages once (for the downtime), not every run of the grace. An undecodable feed is a run failure. | Fork scenarios `TestSequencerGate`, `TestSequencerRoundNotStarted`. | KEEP-17, KEEP-21 (7); ref `internal/decide/decide.go` `sequencer`; `internal/chain/oracle.go` `Oracle.Sequencer`, `decodeSequencer`; codes `sequencer_gate` (page) and `sequencer_grace` (Warn); grace value: `Parameters.md` |

### 2.8 Halt latch

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-44 | **Must** trip a durable halt latch after `keeper.halt_failure_streak` (3) consecutive failed runs; while tripped, every cycle exits at once with a page (`halted`) until a person clears it. A successful run resets the streak. The latch is a field of the keeper state (`halt`); unreadable state refuses to start (K-52). **Counts as a failed run:** preflight keeper-address mismatch, keeper balance below the minimum, RPC failure on any run-level read (head, oracle states, anchor window, sequencer feed, issuer multicall), undecodable sequencer feed, unreadable keeper state, and no chunk landing when names were priced (signer, nonce, revert, timeout). **Does not count:** any per-name skip, a run where every name is planned-skipped, the sequencer gate holding, every second source down, a run overlap. | Three consecutive KMS outages trip the latch; three closed-market runs do not. | KEEP-8, KEEP-9; ref `internal/state/state.go` `State.RecordFailure`, `RecordSuccess`; `internal/decide/decide.go` `Settle`; `internal/keeper/cycle.go` `Keeper.finish`, `failureCode` |
| K-45 | **Must** store the latch in the durable keeper state (K-51), where the keeper can read and conditionally write it and a person can clear it with an audited command (`poppie state halt` and `unhalt`, with operator and reason). **Must not** run with the latch disabled. | The latch cannot be disabled: it is part of `state.json`, which the keeper refuses to start without. | Ref `internal/state/state.go` `Halt`; `internal/state/oplog.go` `applyOp` (`halt`, `unhalt`). Changed from v2: the GCS or directory latch, `halt_disabled` and `runlock_disabled` are gone |
| K-46 | **Must not** let the latch block the D21 emergency pause path (K-62). | Tripped latch; emergency request still lands. | D21; ref `internal/keeper/d21.go` `processPauses` (reads no latch) |

### 2.9 Keeper state

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-50 | **Must** persist, per chain: per name the last accepted multiplier, push time, push price, pinned push block, skip streak, last skip code and time (and, for xStocks, schedules seen while pending with Backed's reason); per issuer, Reality's book: scan cursor, Rebase actions (latest update per id, execution, cancellation), trips, consumed actions, used calendar entries, one-shot alert marks, and the delisted set. Add the D21 frozen set (K-64). Reason: the multiplier gate needs the last accepted multiplier (on-chain history is missing for 87% of xStocks tokens; Reality's steps need the last push block). In v3 the document `state.json` (schema 1) also holds the halt latch, the follower cursor (block number and hash), the calendar, the alert dedupe marks, the last 10 run summaries and the operator-log offset with its audit trail. | Schema documented; round-trip test. | KEEP-7; ref `internal/state/state.go` `State`, `Name`, `D21`, `Cursor`, `Operator`; `internal/state/reality.go` `RealityBook` |
| K-51 | **Must** write state with a conditional write (generation match) so two writers cannot silently overwrite each other; a conflict pages and stops the run. **Must** keep versioned backups (object versioning, at least 30 days). **Must** page on a failed save (`state_save_failed`). | Concurrent write test returns a conflict. | KEEP-7; ref `internal/state/store.go` `Store.Save` (flock, generation compare-and-swap, atomic replace: temp file, fsync, rename, fsync of the directory), `ErrConflict`; codes `state_conflict`, `state_save_failed` (page). Backups in the reference: Fly volume snapshots kept 30 days; the shared store with object versioning is POP-124 (not built) |
| K-52 | **Must** treat unreadable state as a refusal to start, never as empty state. | Corrupt the object: the keeper does not start. | Ref `internal/state/store.go` `Store.Load` (`ErrCorrupt`, `ErrSchema` for an unknown schema, `ErrProfile` for another profile). Changed from v2: a start-up refusal, not a run failure |
| K-53 | **Must** fail closed on state loss. If state is missing, refuse to price until an operator either restores a backup or explicitly acknowledges a bootstrap (`poppie state init --ack-bootstrap --operator NAME --reason WHY`). The v3 keeper waits for state instead of exiting: it pages once and answers 503 until state exists. Reason: bootstrap accepts every current multiplier unchecked (a rogue change during the loss would pass), and it silently drops human-review holds: Reality trips, the delisted set and D21 freezes. | Delete state: the keeper does not price and says why. | KEEP-7; ref `internal/state/store.go` `ErrMissing`, `Store.Init` (refuses without `--ack-bootstrap`, an operator and a reason, or when state exists); `cmd/poppie/serve.go` `awaitState`; oracleSystem commit `49eb0d2`. Changed from v2: any missing state refuses, with or without history |
| K-54 | **Must**, on an acknowledged bootstrap: accept current multipliers with one Error per run listing them (`multiplier_bootstrapped`); for Reality, consider executions within the 4-day calendar window and hold (`split_regime_pending`) if equity is still on the other side; rebuild the registry book per K-36 before pricing; and re-apply known delistings from `isDelisted()`. The operator checks every listed multiplier against Reality's registry history before clearing. | `TestCleanPush` bootstrap alert; Reality bootstrap unit test. | KEEP-7, KEEP-21 (4); ref `internal/state/state.go` `Name.LastMultiplierValue` (no reference: bootstrap); `multiplier_bootstrapped` (page) |
| K-55 | **Must** provide an operator tool for state changes: hold and release a name, halt and unhalt, clear a Reality trip, clear a delisted or relisted hold, clear a D21 freeze (release), add a calendar entry, mark a calendar entry used or unused, show state. Each action takes a reason, is logged with the operator's identity, and is written with a conditional write. **Should** require a second person for clears. | Tool exists and is the only documented path in `Operations.md`. | Ref v3, met at MVP level: `poppie state show`, `hold`, `release`, `halt`, `unhalt`, `clear-trip`, `clear-delisted`, `calendar-add`, `calendar-use`, `calendar-unuse`. Each command appends to `operator.log` with operator and reason and the service applies it and records it in the state's audit trail (last 100 entries); `internal/state/oplog.go` `Store.AppendOp`, `ApplyOps`, `applyOp`. No second-person approval (the **should** is not met); a rejected entry pages `operator_command_rejected` (Warn) |

### 2.10 Signing

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-56 | **Must** sign with one Google Cloud KMS secp256k1 key (HSM protection level) on a dedicated key ring, with `cloudkms.signer` IAM granted only to the keeper's service account, and KMS audit logs (data access) alerted on any use by another principal. Low-S normalisation and recovery-id derivation must be tested. The test tier signs with a local key (`KEEPER_PRIVATE_KEY`); the production tier refuses to start with one. | IAM review; signature tests against the KMS test fake. | D14; KEEP-9; ref `internal/chain/kms.go` `NewKMS`, `KMS.SignTx`, `ethSignature` (implemented and tested, not deployed); `internal/kmsfake/kmsfake.go` (test fake); `cmd/poppie/main.go` `newSigner`; `poppie key address` prints a key's address |
| K-57 | **Must** bound each signature, client retries included (profile `sender.sign_timeout`, 15 s). Reason: the KMS client retries `Unavailable` for up to 60 s per call, most of a 110 s run. | Fork scenario `TestKMSOutage` fails fast. | KEEP-9; ref `internal/chain/kms.go` `NewKMS` (timeout argument) |
| K-58 | **Must** refuse to run when the signer's address is not the oracle's `keeper()` and the profile's `expected_keeper` (start-up refusal; `keeper_mismatch` pages as a run-level failure). **Must** refuse to push below a balance floor (`insufficient_funds`) and warn below a higher level. Floor and warning follow the one balance rule in `Parameters.md`, section 6 (floor = one day of runs at the 99th-percentile gas price plus the pause reserve of K-63; warning = floor plus seven days of runs). The reference's profile values (`keeper.balance_floor_wei` 0.005 ETH, `balance_warn_wei` 0.02 ETH) were sized for 71 names at 0.00009 ETH per run (KEEP-16). The low-balance warning has its own code, `keeper_balance_low` (Warn). | Wrong key: the keeper does not start. | KEEP-8; ref `internal/decide/codes.go` (`keeper_mismatch`, `insufficient_funds` page; `keeper_balance_low` Warn); `internal/chain/sender.go` `NewSender`; `internal/chain/oracle.go` `Oracle.Read` (takes the signer address); profile `expected_keeper` |
| K-59 | **Must** refuse a local-key signer in production. Emulator wiring and a KMS endpoint override no longer exist in v3. | `poppie config validate --tier production` fails with a local key. | KEEP-21 (10); ref `internal/keeper/status.go` `Relaxed`, `Gaps`; `internal/config/config.go` `CheckSigner` (exactly one of `KEEPER_PRIVATE_KEY` and `POPPIE_KMS_KEY_NAME`). Changed from v2: tier check replaces `POPPIE_ENV` |

### 2.11 One process per key, and failover

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-59A | **Must** run exactly one keeper process per key. Never two, even with nonce coordination. Reason: one nonce stream, one writer of keeper state, and the emergency path's preemption (K-61) all assume a single process. | Deployment config allows one instance; a second writer's save fails with `state_conflict`. | D14; ref `deploy/fly.toml` (one machine, one volume); `internal/state/store.go` `Store.Save` |
| K-59B | **Must** fail over by the Oracle Safe calling `setKeeper` to a standby key, after the primary process is stopped. The standby process stays stopped (or in a standby mode that does not count the keeper mismatch as a failure) until `setKeeper` lands. The standby uses the same state store; the conditional state write and the keeper-address check stop the old process if it comes back. On the reference the store is the one Fly volume, so the standby is the same machine with the key secret changed; a standby on another machine needs the shared store (POP-124). Rehearse the runbook (`Operations.md`, R4) before launch. | Rehearsal record: stop, `setKeeper`, standby pushes, old process refuses (mismatch). | D14; ref `internal/state/store.go`; `internal/decide/codes.go` (`keeper_mismatch`) |

### 2.12 Emergency pause path (D21)

D21 freezes a market with no human step, tighten-only. Case (1), an `AdminPriceForced` on an unpaused asset, is answered by `pauseAssets` from the keeper key. The keeper service is the single writer of that key's nonce, so the pause must go through it.

**Built in the reference (F1, in-process).** The keeper's log follower sees the `AdminPriceForced` on an asset that was not paused at that block and sends `pauseAssets([asset])` from the keeper key (`internal/keeper/d21.go` `Keeper.trigger`, `processPauses`). The trigger and the pause are in one process: there is no separate monitor-to-keeper request channel, no intent registry and no market-reference deviation test at launch, so every such event is unexpected. An `AdminPriceForced` on an already-paused asset is a re-seed and sends nothing; events in blocks before the keeper's first start (`state.D21.Since`) are not acted on. The pause is sent at most 5 times per rolling hour (profile `d21.max_pauses_per_hour`; beyond that `emergency_pause_rate_limited` pages and nothing is sent). It ignores the halt latch, the balance floor and the second sources, waits while the sequencer is down, and preempts a running push before its next chunk. A landed pause pages `emergency_pause_sent` and holds the name until `poppie state release`. The monitor's own freeze service (F1 fallback, F2) is specified in `Monitor.md`, section 5; where the production trigger lives, and whether it adds intents and the deviation test, is POP-119.

**Gap-fix flow.** A legitimate price fix goes: pause the asset (`pauseAssets`, admin or keeper); `adminSetPrice` while it is paused (a forced price on a paused asset is a re-seed, not a trigger); `poppie state release --label ...`; the keeper's next push within the breaker of the re-seed unpauses the asset on-chain. A new listing is seeded the same way: `configureAssets` creates an unpaused asset, so configure, pause, `adminSetPrice`, release. Fork-verified on instance C (2026-12-11): after a keeper `pauseAssets(rAAPL)` the router quote reverts `AssetIsPaused` (`0x96b87820`); the admin re-setting the price does not unpause; a keeper push at market then reverts `CircuitBreakerTriggered` (`0x249ffe6a`) against the attacker's price. Alert rules and the freeze service are in `Monitor.md`.

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-60 | **Decided for the reference:** no authenticated request channel is needed while the trigger runs in the keeper. The pause path can only call `pauseAssets`; it can never push, unpause or call anything else. **Required if production moves the trigger to the monitor:** the keeper must then accept emergency pause requests over an authenticated channel (for example Pub/Sub with one IAM-restricted publisher, or OIDC-authenticated HTTPS), each naming the asset, the trigger (event tx hash and log index) and a reason. Production choice: POP-119. | In the reference, a pause request is built only from a decoded `AdminPriceForced` log. If the trigger moves: a request from another principal is rejected; a request for a push is impossible by construction. | D21; ref `internal/keeper/d21.go` `pauseReq`, `Keeper.trigger`; `internal/chain/oracle.go` `EncodePauseAssets` (the only call `d21.go` sends). Changed from v2: monitor-sends-request design replaced by an in-process trigger (`Monitor.md`, section 5.5) |
| K-61 | **Must** preempt scheduled work: a pause request is submitted within 10 s of receipt, inside the freeze budget of `Monitor.md`, section 3.3. If a push run is in progress it stops before its next chunk, and the pause takes the next nonce. **Must** run as a long-lived service that owns the nonce and serves both the cadence and the pause queue: one-shot jobs cannot preempt. | Request during a 5-chunk run: pause lands before chunk 3. | D21 ("single writer of the keeper key nonce"); ref v3, met: `internal/keeper/cycle.go` `Keeper.preempt`; `internal/keeper/d21.go` `processPauses`; fork scenario `TestD21PreemptsPush` |
| K-62 | **Must** send the pause regardless of the halt latch, the second sources, the sequencer gate (queue it and send as soon as the sequencer accepts transactions) and the push balance floor. | Each condition tested. | D21 (tighten-only); ref v3, met: `internal/keeper/d21.go` `processPauses` (waits while `seq.Down`; reads no latch, floor or quote); fork scenarios `TestD21PausesForcedPrice`, `TestSequencerGate` |
| K-63 | **Must** keep a gas reserve for pauses above the push floor (K-58), and page if the balance falls below the reserve. | Balance below floor: pushes refused, pause still sent. | Ref v3: **not met**. `processPauses` sends whatever the balance; the profile has only `keeper.balance_floor_wei` and `balance_warn_wei`. Production sets the reserve (`Parameters.md`, section 6; POP-118) |
| K-64 | **Must** record each paused asset as frozen in keeper state and not push it until a person clears it with K-55, after a trusted re-seed by the Oracle Safe. Reason: without a hold, a keeper pushes a paused asset whose price was re-set by the admin, so a market push within the breaker of the admin price would unpause it on the next cycle; a compromised Safe could then repeat the attack. **Implemented in the reference:** a pause the keeper sends is recorded in `state.D21.Frozen` and sets a hold with code `d21_freeze` on the name; an asset seen paused on the oracle otherwise gets an operator hold (`operator_hold_set`, page); while held the name skips as planned `operator_hold`; `poppie state release` marks it released, the next push unpauses it, and the keeper drops the hold once it sees the asset unpaused. | Fork scenarios `TestD21PausesForcedPrice` and `TestOraclePauseHoldsUntilCleared` (oracleSystem `test/arbfork`): pause, admin re-seed at market, next cycle does not push; after release it pushes. | D21; instance C fork check; ref `internal/keeper/d21.go` `processPauses` (`HoldD21`); `internal/state/state.go` `Hold`; `internal/state/oplog.go` `applyOp` (`release` clears `D21.Frozen`) |
| K-65 | **Must** be idempotent: a request for an already-paused asset is logged and not sent. **Must** rate-limit: at most 5 pauses per rolling hour (profile `d21.max_pauses_per_hour`); beyond that, page (`emergency_pause_rate_limited`) and send nothing. Reason: a compromised trigger can freeze the market (a denial of service, not a theft), and a person should know at once. | Fork scenarios `TestD21AlreadyPaused`, `TestD21RateLimit`. | D21 limits; ref `internal/keeper/d21.go` `processPauses` (`pauseWindow` 1 h; 3 send attempts, `emergency_pause_failed` pages). Changed from v2: a rate limit replaces the share-of-assets page |
| K-66 | **Not needed while the trigger runs in the keeper:** with no intent registry and no deviation test, the keeper publishes no market reference for D21. **Required if production adds intents or the deviation test, or moves the trigger to the monitor:** publish, each cycle, the keeper's market reference per name (the gated stock price, the multiplier and the session, with the block and time), because the monitor's deviation trigger compares `AdminPriceForced` with it using the stock-gate tolerance. Production choice: POP-119. | If required: the monitor reads the reference for every priced name. | D21 (1); ref v3: `internal/keeper/d21.go` `Keeper.trigger` (every `AdminPriceForced` on an unpaused asset is queued). Changed from v2 |

### 2.13 Observability

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-67 | **Must** log structured JSON with, on every skip, alert and failure: `event` (`alert` for alerts), `code` (the code), `class`, `paged`, `asset` (label), `asset_address`, `reason`, `skip_streak`, `block`, `tx_hash`; run summaries in `/status` carry `pushed`, `skipped`, `txs`, `errors`, `duration`. Codes are stable identifiers; a renamed code is a breaking change for `Monitor.md`. | Log schema test. | Ref `internal/alert/alert.go` `Router.route` (field names); `internal/state/state.go` `Run`. Changed from v2: the field is `code`, not `error_kind`; there are no `op`, `chain` or per-chunk fields in the alert line |
| K-68 | **Must** map severities to actions: **page** = Error log and a Discord message (a person now); **alert** = Warn, which pages only after the skip streak or is reviewed in working hours; **log** = Info. Every code in section 3 has one fixed class; an unknown code pages. Planned skips are Info and never page. | Section 3 table matches code. | KEEP-21; ref `internal/decide/codes.go` `codes`, `ClassOf`, `Known`; `internal/alert/alert.go` `Router.route` (page → Error, warn → Warn, info → Info). Run-level failures always page whatever the class of their code |
| K-69 | **Should** de-duplicate pages: one page per incident with a reminder (daily), not one per run, for persistent holds such as `reality_delisted`, `reality_relisted`, `paused_unseeded`, and the D21 frozen set. | Alert history over a held name shows one page. | Ref v3, met: `internal/alert/alert.go` `Router.Route`, `Router.Cycle`, `Reminder` (dedupe by code and subject, 24 h reminder; a cycle condition that cleared and returns pages again; one grouped Discord message per cycle; `Retry-After` honoured by `Discord.Run`, `post`; queue `QueueSize` 64) |
| K-70 | **Must** export run metrics (success, names pushed, skips by code, Reality scan lag in blocks, run duration, balance) and be covered by a dead-man check in the monitor: no successful run within 45 min during a priced session pages. Reason: a keeper that stops running logs nothing. | Monitor rule in `Monitor.md` (M-23). | Ref v3, partly met: `/status` (liteUi-compatible, last 10 runs) and `/healthz` over HTTP, and a Fly health check on `/healthz` (`deploy/fly.toml`); no metrics endpoint. `internal/keeper/status.go` `Keeper.Handler`, `statusOf`, `unhealthy` |

### 2.14 RPC and pinned reads

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-71 | **Must** read through at least two independent Arbitrum RPC providers, with a strict-majority quorum on calls and receipts (three providers gives a quorum of two that survives one outage). Endpoints on the wrong chain fail start-up. Dissent is logged. Reason: one RPC can lie or lag. The production tier refuses to start without two or more RPCs with a quorum. | Start-up log shows two healthy endpoints; a test endpoint returning a wrong value is outvoted. | POP-119 (second provider). Ref v3: **not met**. One endpoint, `POPPIE_RPC_URL`, no quorum code (`internal/chain/client.go` `Dial`); `poppie config validate --tier production` lists it. The v2 quorum client and the codes `rpc_dissent` and `rpc_no_quorum_protection` are gone |
| K-72 | **Must** run the Reality log scan on a paid RPC that allows wide `eth_getLogs` ranges with address and topic filters. Reason: Alchemy's free tier caps `eth_getLogs` at 10 blocks per call (live finding, 2026-12-18), so the test keeper uses the public arb1 RPC with a 1M-block range (profile `follower.max_range_blocks`). Logs come from the one endpoint, so **should** cross-check the scan cursor's block hash against a second provider. | Fresh-book scan completes in one cycle (K-36). | KEEP-27; POP-119 (paid log RPC); ref `internal/chain/follower.go` `Follower.step`, `rangeLimited`; `internal/chain/client.go` `Client.Logs`; oracleSystem commit `d420340` |
| K-73 | **Must** pin one block per cycle by hash, at a height every quorum endpoint has (head minus a small margin), and make every gate input that comes from the chain (oracle states, anchor window, issuer reads, balance) at that block, using EIP-1898 block-hash reads. Reason: the gates pair the multiplier with oracle state and equity; mixing blocks breaks that pairing. | Reads in one cycle carry one block hash. | KEEP-12 ("read at one pinned block"); RE-5; ref v3, met on one endpoint: `internal/chain/client.go` `Client.Pin`, `CallAt`, `BalanceAt`, `CodeAt`, `Aggregate` (block-hash pinned reads); `stale_head` pages when the head is too old (profile `keeper.max_head_lag` 2 m). Changed from v2: no median-header pin, no reads at latest |

### 2.15 Deployment profile and drift

The deployment manifest (`deployments/arbitrum-prod.json` in poppieOracle; `Operations.md`, section 3.2) is the reviewed record of the expected on-chain state. The v3 keeper does not read it. It reads an embedded profile (`internal/profile/profiles/<name>.json`, here `arbitrum-c`) holding the chain ID, oracle, expected keeper, sequencer feed, Multicall3, the Reality addresses, the asset list with feed IDs, and every threshold (`internal/profile/profile.go` `Load`, `Validate`). The profile ships in the binary, so a change to it is a reviewed code change.

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-74 | **Must** read the oracle address and the listed names from a reviewed source (the embedded profile in the reference; the production manifest in a production build), and **must** refuse to start when its chain ID differs from the chain, or when the oracle address has no code. Reason: a keeper pointed at the wrong chain or a stale address must fail before it signs anything. | Each case: the process exits non-zero with one Error line. | Ref v3: profile `chain_id`, `oracle`, `assets`; `internal/chain/client.go` `Dial` (takes the profile); `internal/chain/oracle.go` `Oracle.HasCode`; `internal/profile/profile.go` `Validate`. Changed from v2: no `POPPIE_MANIFEST` or `POPPIE_ORACLE_ADDRESS` |
| K-75 | **Must** have drift between the manifest and the chain detected each run, paged only when the set of drifted items changes, and **must never** block or delay a push because of drift. Reason: drift is a review signal; the on-chain guards and the gates protect the price. **Not the keeper's job in v3:** drift is checked by `script-lending/CheckConfig.s.sol` (this repo; `Operations.md`, section 3.2) and by the monitor (M-17). The `manifest_drift` codes are gone from the keeper. | Drift present for three runs: one page from the monitor; pushes unaffected throughout. | Ref v3: none in the keeper (`internal/decide/codes.go` has no drift code). `script-lending/CheckConfig.s.sol`; `Monitor.md`, M-17. Changed from v2 |

## 3. Code catalogue

Every skip, alert and page code the reference keeper emits is in one table, `internal/decide/codes.go` `codes`. `ClassOf` gives a code's class; an unknown code pages. Class **info** is planned: it resets the skip streak and never pages. Class **warn** is unplanned: a per-name skip counts toward the streak and pages as `consecutive_skips/<code>` (class page) on the second consecutive cycle in a priced session (profile `keeper.skip_page_streak`). Class **page** pages now. Run-level failures always page whatever the class of their code (`primary_unavailable` is warn as a per-name skip). Every alert is logged as slog JSON (info, warn and page map to the INFO, WARN and ERROR levels); a page also goes to the Discord webhook, deduplicated by (code, subject) with a 24 h reminder, and one grouped message per cycle (`internal/alert/alert.go` `Router`). "New" marks a code that did not exist in v2. Codes of v2 that no longer exist are listed in section 3.5.

### 3.1 Run level (`internal/keeper`, `internal/state`, `internal/chain`, `internal/alert`)

| Code | Class | Meaning | Operator action |
| --- | --- | --- | --- |
| `halted` | page | Halt latch tripped; the cycle exits | Find the cause, fix it, `poppie state unhalt` |
| `halt_tripped` | page | Latch just tripped (3 failed cycles, or `poppie state halt`) | As `halted` |
| `keeper_mismatch` (new) | page | The signer is not the oracle's `keeper()` or the profile's `expected_keeper` | Check `setKeeper` and which key runs (R4, R5) |
| `insufficient_funds` | page | Keeper balance below the floor, or a send failed for funds | Fund the keeper key |
| `keeper_balance_low` (new) | warn | Balance below the warning level | Fund within days |
| `rpc` | page | RPC failure on a run-level read | Check the provider; add or replace one |
| `stale_head` (new) | page | The chain head is older than `keeper.max_head_lag` | Check the provider |
| `sequencer_gate` | page | Sequencer down or round not started; nothing pushed; the cycle does not count toward the latch | None while down; confirm the restart time |
| `sequencer_grace` | warn | Inside the restart grace; nothing pushed | None |
| `second_sources_unavailable` | page | Every second source failed in a priced session; every name fails closed | Check vendor status and keys; names go stale within `maxPriceAge` |
| `second_source_failed` | warn | One second source failed this cycle | Watch; the page comes from the per-name streak or the line above |
| `no_second_sources` | page | No second source configured | Production tier: configure one (K-15) |
| `stock_gate_off` (new) | info | The profile runs with `stock_gate: off` (D11 not enforced) | Test tier only |
| `feed_not_entitled` | warn | Data Streams 401/403 for some feeds | Entitlement request (POP-106); check subscription end dates |
| `multiplier_bootstrapped` | page | Multipliers accepted with no reference (first cycle after `state init`, or state lost) | Check each against the issuer's history (K-54) |
| `multiplier_change_accepted` | warn | A multiplier step was explained and accepted | Review the explanation |
| `operator_hold_set` | page | The asset is paused on the oracle and the keeper placed an operator hold (K-64) | Review (D21 freeze or admin pause), trusted re-seed, then `poppie state release` |
| `state_conflict` (new) | page | The conditional write lost: the file's generation changed (a second writer?) | Check for a second process; restore |
| `state_save_failed` | page | State not saved | Fix the store; the next cycle reuses the previous state |
| `state_unavailable` (new) | page | State cannot be read; the keeper waits and answers 503 | `poppie state init --ack-bootstrap` or restore (K-53) |
| `reorg_detected` (new) | page | The follower saw a reorg | Review the Reality book against the registry |
| `follower_catching_up` (new) | info | The log follower is behind head; Reality names are held | None; see K-36 |
| `operator_log_truncated` (new) | page | `operator.log` is shorter than the applied offset; the service stops applying commands | A person repairs the log |
| `operator_command_rejected` (new) | warn | An operator log entry was recorded but not applied (bad label, unknown command, missing argument) | Read the error in the state's audit trail (`poppie state show`); re-issue |

### 3.2 Per-name runner and selection codes (`internal/decide`, `internal/datastreams`)

| Code | Class | Meaning | Operator action |
| --- | --- | --- | --- |
| `not_configured` | info | In the profile, not configured on the oracle | Remove from the profile, or finish the listing |
| `unseeded` | info | Configured, never seeded | Oracle Safe `adminSetPrice` (listing step 3) |
| `paused_unseeded` | page | Oracle-paused, price wiped | If intended (wind-down, D21): expected; else investigate, re-seed |
| `no_issuer` | page | No issuer module for the asset | Configuration error; fix the profile or the build |
| `operator_hold` | info | The name is under an operator hold (oracle pause, D21 freeze, or `poppie state hold`) | `poppie state release` after review |
| `market_closed` | info | Every feed reports closed (weekend, holiday) | None |
| `no_session_feed` | info | Market open; no readable feed for this session | Entitlement (POP-106) if unexpected |
| `regular_open_pending` | info | Regular mid predates 09:30 ET, within the grace | None |
| `market_status_unknown` | warn | A feed reports status 0 and none serves the session | Ask Chainlink if persistent |
| `no_fresh_primary` | warn | In-session report older than `data_streams.report_max_age` | Check Data Streams status |
| `mid_stale` | warn | Mid unchanged longer than the session limit | Check the name (halt?) and the feed |
| `wide_spread` | warn | Spread above the session limit | Check liquidity; review the limit (`Parameters.md`) |
| `primary_unavailable` (new) | warn | A feed that could serve the name failed to fetch (never read as a closed market) | Check Data Streams status |
| `zero_mid` | page | In-session feed reports a zero mid | Raise with Chainlink |
| `no_second_source_for_session` | info | The stock gate has no entry for the session | None |
| `no_fresh_second_source` | warn | No fresh quote from any second source | Check vendor coverage of the ticker |
| `second_source_disagrees` | page | A fresh second source differs beyond tolerance | Compare the sources; check splits, symbol mapping, decimals |
| `invalid_primary_price` | page | Primary not a positive finite price | As `zero_mid` |
| `zero_price` | warn | Price × multiplier rounds to zero | Check decimals and multiplier |
| `guard_skip` | warn | Off-chain breaker or cumulative cap would reject | Confirm the move is real; Oracle Safe `adminSetPrice` for a real gap |
| `batch_revert` | page | The chain rejected the name in a batch; retried without it | As `guard_skip`; investigate why the preflight passed it |
| `chunk_failed` | page | The name's chunk failed to land | Read the chunk log and the sender error |
| `consecutive_skips/<code>` | page | Unplanned skip on the second consecutive cycle | Act on the underlying code |

### 3.3 Reality (`internal/reality`, `internal/issuer`)

| Code | Class | Meaning | Operator action |
| --- | --- | --- | --- |
| `split_pending` | info | Split due or pending; held | None; check the calendar entry exists |
| `split_regime_pending` | info | Split executed and explained; equity still pre-split | Check the equity source switched; check Reality's execution |
| `split_regime_overdue` (new) | page | The regime hold lasts past 09:30 New York on the ex-date + 2 h | As `split_regime_pending` |
| `split_not_executed` | page | Past effective + 4 h, unexecuted, equity already post-split | Ask Reality; the name stays stale until executed |
| `registry_action_unexecuted` | page | Action past effective + 4 h, unexecuted; the name is still priced | Ask Reality whether it will execute or cancel |
| `registry_duplicate_open` | page | Open action repeats an executed ratio on the same token (RE-14, RE-19) | Ask Reality to cancel; consider an LTV or cap freeze on the name |
| `registry_actions_net_zero` | info | Executions since the last push net to no change | Review the record |
| `registry_action_executed_early` | page | Executed before its effective time | Expect `split_regime_pending`; check equity |
| `registry_action_executed_twice` | page | A second execution of one id seen | Investigate with Reality |
| `registry_action_executed_unseen` | warn | Execution of an id never seen created (scan gap) | Check scan coverage (K-36) |
| `unexplained_multiplier_change` | page | Multiplier step not explained by one action and one unused calendar entry | Investigate; if legitimate, add a reviewed `approval` (section 5) |
| `issuer_read_failed` | page | The issuer's on-chain read for this name failed | Check the token (upgrade? revert?) and the RPC |
| `issuer_paused` | warn | Token paused by the issuer | Check the issuer's notice; app and SDK windows (D8) |
| `reality_control_changed` | page | Trip recorded: beacon `Upgraded` or registry replaced | Review the new code or registry; `poppie state clear-trip` |
| `reality_beacon_changed` | page | Beacon implementation differs from the reviewed one, or a beacon trip is active; all Reality names halt | Review the upgrade (RE-7); update the reviewed implementation in the profile; clear |
| `reality_beacon_upgraded` (new) | info | Beacon upgraded to the reviewed implementation (or before state init); no trip | None |
| `reality_registry_replaced` | page | Token's registry differs from the profile, or a token trip is active | As `reality_beacon_changed` |
| `reality_rebase_index_set` | page | `rebaseIndex` ≠ 1e18: balances no longer static (RE-3) | Treat as a balance-changing event; freeze the escrow |
| `reality_not_erc8056` | page | ERC-8056 interface lost | As above |
| `reality_registry_incomplete` | warn | Scan behind head or failed; all Reality names held | Check the log RPC; see K-36, K-72 |
| `reality_registry_initialised` | info | New rToken created with its first registry | None |
| `reality_log_undecodable` (new) | page | A watched log could not be decoded | Compare with the registry ABI; ask Reality |
| `reality_delisted` | page | `isDelisted()` true; name not priced | Oracle Safe pauses the asset; wind down (`Operations.md`) |
| `reality_relisted` | page | Delisted earlier, now relisted; held | Review with Reality; `poppie state clear-delisted` |
| `reality_execution_window_changed` | page | `ExpirationDurationUpdated` on the registry | Re-check open actions and K-27's window |
| `dividend_exceeds_breaker` | warn | Calendar dividend drop larger than the breaker | Prepare `adminSetPrice` for the ex-date |
| (proposed) `registry_action_updated` | page | An action's ratio, date or status changed in place (K-29, POP-99) | Review the change |

### 3.4 D21 emergency pause (`internal/keeper/d21.go`)

| Code | Class | Meaning | Operator action |
| --- | --- | --- | --- |
| `emergency_pause_sent` (new) | page | `pauseAssets` landed after an `AdminPriceForced` on an unpaused asset; the name is held (`d21_freeze`) | R3: decide real or false positive; re-seed, then `poppie state release` |
| `emergency_pause_failed` (new) | page | A pause attempt failed (up to 3 attempts per trigger) | Pause by hand (Oracle Safe) and investigate |
| `emergency_pause_rate_limited` (new) | page | An unpaused asset was forced, but 5 pauses were already sent in the last hour; nothing sent | Pause by hand (R3); a person decides |

### 3.5 Codes dropped from v2

Gone with the batch job, the quorum client and the file-based state: `halt_disabled`, `halt_record_failed`, `run_overlap`, `runlock_disabled`, `rpc_no_quorum_protection`, `rpc_dissent`, `manifest_drift`, `manifest_drift_unchanged`, `manifest_drift_cleared`, `corporate_action_calendar_unavailable`, `reality_state_corrupt`, and the run failure kinds `config`, `signer`, `nonce`, `tx_revert`, `tx_out_of_gas`, `tx_timeout`, `circuit_breaker`. Gone with the xStocks module: `issuer_api_unavailable`, `wrapper_token_mismatch`, `issuer_api_mismatch`, `schedule_not_in_api`, `multiplier_activation_imminent`, `administrative_multiplier_scheduled`, `issuer_wind_down_signal`, `issuer_status_unavailable`. The sender's failure detail (`internal/chain/sender.go` `FailedError`, `UnconfirmedError`) now travels in an alert's `reason`.

## 4. Configuration

The environment carries only endpoints and secrets; every threshold is in the embedded profile `internal/profile/profiles/<name>.json` (`arbitrum-c` for instance C). "Status" says whether the reference value is a **placeholder** (must be set before launch), **calibrated** (backed by data), or **fixed** (structural, change only with code review). Risk-facing values are owned by `Parameters.md`; this table states the method and a recommended starting point.

### 4.1 Environment (`internal/config/config.go` `Load`)

Secrets are unset from the environment after they are read.

| Variable | Default | Meaning |
| --- | --- | --- |
| `POPPIE_PROFILE` | required | Embedded profile name (`arbitrum-c`) |
| `POPPIE_RPC_URL` | required | Arbitrum RPC: one endpoint, a secret (it carries the API key). A quorum is not implemented (K-71) |
| `POPPIE_STATE_DIR` | `/data` | State directory (`state.json`, `state.lock`, `operator.log`) |
| `KEEPER_PRIVATE_KEY` or `POPPIE_KMS_KEY_NAME` | exactly one | Signer: local key (deployed on instance C) or a GCP KMS key version (production tier) |
| `STREAMS_USER_ID`, `STREAMS_SECRET` | required | Chainlink Data Streams credentials; use a keeper-only key (K-8) |
| `POPPIE_DISCORD_WEBHOOK` | — | Pager for page-class alerts; optional in the test tier, required in the production tier |
| `POPPIE_LISTEN` | `:8080` | HTTP address for `/status` and `/healthz` |
| `POPPIE_LOG_LEVEL` | `INFO` | `DEBUG`, `INFO`, `WARN`, `ERROR` |

Second-source API keys have no environment variable in `config.go`; the clients take a key in their constructors (`internal/quotes/quotes.go` `NewAlphaVantage`, `NewPolygon`).

### 4.2 Profile (`internal/profile/profiles/arbitrum-c.json`)

| Key | Value on C | Status | Production recommendation | Owner |
| --- | --- | --- | --- | --- |
| `tier` | `test` | fixed | `production`: refuses to start while a relaxed guarantee remains | this doc |
| `chain_id`, `oracle`, `expected_keeper`, `sequencer_feed`, `multicall`, `multicall_max_calls` | 42161, `0x9F9C…d3A2`, `0xf9E5…3064`, `0xFdB6…697D`, Multicall3, 400 | fixed | The production manifest's values (K-74) | `Operations.md` |
| `cadence` | 30m | calibrated (design) | 30 min with `maxPriceAge` 1 h; two cycles per `maxPriceAge` | this doc |
| `keeper.run_timeout` | 1m50s | placeholder | Under the cadence; measure p99 at the launch list size and set to about 2× | this doc |
| `keeper.skip_page_streak` | 2 | calibrated (design) | 2 (about 30 min) | this doc |
| `keeper.halt_failure_streak` | 3 | calibrated (BSC practice) | 3 (90 min of failures at a 30-min cadence) | this doc |
| `keeper.sequencer_grace` | 20m | placeholder | 20–30 min: long enough for users to repay or add collateral, short against staleness | `Parameters.md` |
| `keeper.max_head_lag` | 2m | placeholder | Measure the usual lag on the chosen RPCs | this doc |
| `keeper.max_future_skew` | 30s | placeholder | Reports and quotes dated further ahead are rejected | this doc |
| `keeper.balance_floor_wei`, `balance_warn_wei` | 0.005 ETH, 0.02 ETH | placeholder | Rule and values: `Parameters.md`, section 6 | `Parameters.md` |
| `sender.gas_buffer_bps`, `gas_limit_buffer_bps` | 2000, 5000 | calibrated (fork runs) | Keep | this doc |
| `sender.max_fee_per_gas_wei`, `max_gas_limit` | 1 gwei, 10,000,000 | placeholder | Caps on a send; measure Arbitrum fees | this doc |
| `sender.max_batch` | 100 | calibrated (A7, KEEP-16) | 100 | this doc |
| `sender.confirm_timeout`, `sign_timeout` | 30s, 15s | placeholder, calibrated (KEEP-9) | Measure receipt time on the chosen RPCs; 15 s for KMS | this doc |
| `follower.pin_depth` | 20 | placeholder | Measure against Arbitrum's `safe` block (K-35) | this doc |
| `follower.start_block`, `initial_lookback_blocks` | 0, 43,200,000 | fixed (window + margin) | 125 days; or set `start_block` to the registry's deployment block | this doc |
| `follower.max_range_blocks` | 1,000,000 | placeholder | As wide as the paid log RPC allows (K-36, K-72) | this doc |
| `data_streams.report_max_age` | 10m | placeholder | Keep 10 min unless report cadence data says less | `Parameters.md` |
| `data_streams.mid_max_age` regular / extended / overnight | 5m / 15m / 15m | placeholder | From the mid-update distribution per liquidity band | `Parameters.md` |
| `data_streams.max_spread` regular / extended / overnight | 0.01 / 0.03 / 0.05 | placeholder | 95th–99th percentile of observed spread per session and band, below the stock-gate tolerance | `Parameters.md` |
| `data_streams.regular_open_grace` | 10m | placeholder | Measure the regular feed's first mid update after 09:30 ET; keep under 15 min | `Parameters.md` |
| `data_streams.fetch_concurrency` | 8 | calibrated (KEEP-16) | 8; raise only within the Data Streams rate limit | this doc |
| `stock_gate` | `off` | placeholder | On, with a tolerance and a maximum quote age per session (regular, extended; overnight only with a covering vendor, K-19); calibrate (K-20) | `Parameters.md` |
| `reality.registry`, `beacon`, `implementation` | `0xd01f…40F1`, `0x9a57…4948`, `0x752C…C764` | fixed | Re-review on every beacon upgrade notice from Reality (about a month ahead, RE-19) | this doc |
| `reality.lookahead` | 0s | calibrated (KEEP-24) | 0: hold from the effective time | this doc |
| `reality.dividend_lookahead` | 24h | placeholder | ≥ 24 h, so the warning lands before the ex-date session; 72 h gives the Oracle Safe time | this doc |
| `reality.pending_grace` | 4h | calibrated (RE-13: executions 1.5–3.5 h after effective) | 4 h | this doc |
| `reality.regime_grace` | 2h | placeholder | 2 h after ex-date 09:30 NY | this doc |
| `reality.ratio_tolerance` | 0.001 | calibrated (registry ratios are exact bps) | 0.001 | this doc |
| `reality.calendar_window` | 96h | calibrated (RE-2: created about 3 days ahead) | 4 days | this doc |
| `reality.execution_window` | 2880h | fixed by Reality's registry (RE-20) | 120 days; track `ExpirationDurationUpdated` | this doc |
| `reality.prune_after` | 3000h | fixed | 125 days; keep > `execution_window` | this doc |
| `d21.max_pauses_per_hour` | 5 | fixed (D21) | 5 | this doc |
| `assets` | 83 Reality names | placeholder | The launch list from the manifest (K-74), each name with its feed IDs | `Operations.md` |

### 4.3 Compiled-in knobs

| Knob | Where | Value | Note |
| --- | --- | --- | --- |
| Alert reminder | `internal/alert/alert.go` `Reminder` | 24 h | Dedupe window per (code, subject) |
| Discord queue | `internal/alert/alert.go` `QueueSize` | 64 | A full queue drops the oldest message and logs `discord_dropped` |
| D21 rate window, send attempts | `internal/keeper/d21.go` `pauseWindow`, `pauseAttempts` | 1 h, 3 | |
| Run summaries kept, audit entries kept | `internal/state/state.go` `MaxRuns`, `MaxAudit` | 10, 100 | |
| Oracle `maxPriceAge`, breaker, cumulative cap, anchor window | on-chain | 1 h; per band | `Parameters.md`; the keeper reads them, never sets them |

## 5. Corporate-action calendar

### Schema

A list of events in the keeper state (`state.json`, key `calendar`; `internal/state/state.go` `CalendarEvent`, `Validate`), added with `poppie state calendar-add --ticker AAPL --type split --ex-date 2027-01-05 --ratio 4 [--amount A --note N] --operator NAME --reason WHY`. The tool rejects a bad entry and a duplicate (same key: ticker, type, ex-date, ratio) without touching other entries (`internal/state/oplog.go` `calendarArgs`, `applyOp`):

| Field | Type | Meaning |
| --- | --- | --- |
| `ticker` | string | Underlying equity ticker (case-insensitive) |
| `type` | `split`, `reverse_split`, `dividend`, `spin_off`, `approval` | Event type |
| `ex_date` | `YYYY-MM-DD` or RFC 3339 | Ex-date (a bare date is read as UTC midnight) or an exact time. A bad entry is rejected at `calendar-add`, so it cannot fail every name |
| `ratio` | number | Expected multiplier ratio new/old: > 1 for a split, < 1 for a reverse split; for xStocks dividends, 1 + dividend/price **net of withholding**. Required for `split`, `reverse_split`, `approval`; optional for `dividend` and `spin_off` |
| `amount` | number | Cash dividend per share in USD (optional); Reality uses it for the breaker warning |
| `note` | string | Free text: source, reviewer, ticket |

### Semantics

- **Reality:** a multiplier step needs one executed registry action **and** one unused `split`, `reverse_split` or `approval` entry with the same ratio (0.1%) within 4 days of the action's effective time. The entry is then marked used (`poppie state calendar-use` and `calendar-unuse` set or clear the mark by hand; `State.Reality.CalendarUsed`) and explains no other step. Dividends never explain a step; they only feed the breaker warning (K-37).
- **xStocks (parked; v2 module, removed in v3):** a step must match any entry in the window from 7 days before the last push to 24 h after the read block; a dividend or spin-off without a ratio explains a rise of up to 5%. Entries are not marked used.
- **`approval` (KEEP-11):** a manual approval of one specific multiplier change, with its exact ratio. Use it when an issuer's change is legitimate but no market corporate action explains it, for example HONx's reset to a value 2.44% below the last accepted multiplier, or a Reality correction agreed with Reality. It is the only manual override of the multiplier gate, so it needs the strongest review.

### Operations

- **Who enters:** the risk operations owner (`Operations.md`), from market data and the issuer's notices. **Review:** a second person checks every entry against a primary source (exchange or company announcement) and, for Reality, the registry action (ratio, effective time). Approvals need sign-off by an `MS_OPS` signer. The MVP tool records operator and reason but has no second-person approval (K-55).
- **Deadline:** an entry must exist before the step it explains. For Reality, actions are usually created about 3 days ahead (RE-2) and executed 1.5–3.5 h after a 07:00 UTC effective time (RE-13), so enter the split as soon as the registry action appears, and at the latest by 06:00 UTC on the effective date. A late entry is safe (the name holds and pages, it never misprices) but leaves it stale. For xStocks dividends, Backed activates overnight (01:30 UTC for AAPLx), so entries must exist before the overnight session (KEEP-19).
- **Source of entries for Reality at launch:** a reviewed manual calendar is enough. Splits on about 80 names are a handful a month (14 Rebase actions across all 3,338 tokens from 2026-11-05 to 12-01, RE-13), and the registry gives about 3 days' notice with the ratio on-chain. A tool should draft entries from new `ActionUpdated` events for listed names; a person confirms each against market data. Never accept an entry from the registry alone: the registry is the thing being checked.
- **Store:** versioned (object versioning or a git repository with protected review), validated on entry (types, required ratios, timestamps), with every change logged. In v3 the calendar is part of the state document, so a cycle works from one snapshot, every change is in `operator.log` with operator and reason, and the store's versioning is the state store's (K-51).
- **Dividend amounts for Reality warnings:** needed for every listed name that pays dividends. A vendor feed is the practical source (section 6).

## 6. Data vendors

### Primary: Chainlink Data Streams

| Need | Requirement | Test environment (instance C, dev keys, 2026-12-11) | Ticket |
| --- | --- | --- | --- |
| Entitlements | Every launch name readable in every session it is priced in; at minimum the regular-hours v11 stream. Subscription end dates recorded | 73 of the 83 listed names seeded. AVGO, GLD, GLXY, JPM, KWEB, PG, SGOV, VTI, WMT and XOM unreadable with the dev keys; nine of them have no production regular-hours stream on Arbitrum | POP-106 |
| List size | 83 Reality names today (rUSO dropped, RE-21); up to about 500 later | The generator lists every rToken with a production stream | — |
| v8 vs v11 | v11 24/5 streams (regular, extended, overnight) are the primary; v8 (regular only) as an extra feed where entitled. Use the canonical overnight stream where Chainlink publishes two | The keeper carries both per name and selects per K-9 | POP-106 |
| 24/7 streams | Not used at launch. A weekend price would also need a weekend second source under D11, and none exists | — | POP-106 (coverage and cost) |
| Rate limit, transport | About 330 REST requests per run at 83 names × 4 feeds; about 2,000 at 500 names. A dedicated key for the keeper (K-8); a bulk endpoint or WebSocket if the rate limit requires it | Cloudflare 429s when the admin UI shared the key | POP-106 |
| Report signatures | K-14 | Not verified | POP-123 |

### Second source (D11, mandatory)

**Requirements:**

- Covers every priced name (83 now, about 500 later): equities, ETFs (QQQ, SPY, SLV, IAU, TLT, SGOV and others on the Reality list) and ADRs (BABA, TSM, ASML).
- Real-time (not 15-minute delayed), for every name, every 30 minutes; regular quote age ≤ 5 minutes.
- Each quote carries the vendor's own trade or quote timestamp, and extended-hours prices in a field distinct from the previous close (KEEP-3).
- Pre-market and after-hours coverage (04:00–20:00 ET). Overnight is a bonus: no candidate is known to cover it, so names go stale overnight (D11, K-19).
- Known split-adjustment timing (normally at the ex-date open, together with Data Streams; KEEP-10).
- Licence that allows automated, non-display use in a commercial system that publishes derived prices on-chain. The second source's price is never published, but exchange non-display fees and terms may still apply; check each vendor's terms.
- Batch endpoints and rate limits that fit about 500 tickers per run within the run budget; an SLA and a status page.

**Candidates** (check each against the requirements before contracting; POP-119):

| Vendor | What we know | Check before contracting |
| --- | --- | --- |
| Alpha Vantage (premium) | `REALTIME_BULK_QUOTES`, up to 100 symbols per call, fields `close`, `extended_hours_quote`, `timestamp` (US Eastern); covers 04:00–20:00 ET. Reference client implemented (`internal/quotes/quotes.go` `AlphaVantage`). Whether BSC's key returns live data is unconfirmed (KEEP-3) | Real-time entitlement on the plan; ETF and ADR coverage of the list; rate limit; licence |
| Polygon / Massive | Stock snapshot with last trade and SIP timestamp. Reference client (`internal/quotes/quotes.go` `Polygon`) fetches one ticker per call (`Polygon.one`); the multi-ticker snapshot endpoint would cut that to one call | Real-time tier and its licence; overnight coverage; last-trade vs mid: on thin names a last trade can lag the Data Streams mid, so tolerances must allow for it |
| Pyth (Hermes) | Independent publishers; 771 of the USD xStocks names (KEEP-4); Hermes now needs an API key | Coverage of the Reality list; overnight sessions; licence |
| Reality's market price endpoint | Published (`/info/ref/markets/latest_price`, RE-21) | Not independent of the issuer; at most a tertiary sanity check, never the D11 source |
| Chainlink Candlestick API | Same vendor as the primary | Not independent: do not use as the second source |

**Recommendation:** contract two of Alpha Vantage premium, Polygon/Massive and Pyth, after a two-week shadow on the full list (coverage, latency, agreement with Data Streams), and calibrate K-20 from that shadow (POP-119, POP-118).

### Corporate-action vendor

Needs: splits and reverse splits with ratios and ex-dates (and announcement dates, for lead time); cash dividends with amount per share and ex-date; for xStocks later, reinvestment ratios net of withholding; spin-offs. Coverage of every listed name including ETFs and ADRs. Candidates: Polygon/Massive (`/v3/reference/splits`, `/v3/reference/dividends`) and Alpha Vantage (`SPLITS`, `DIVIDENDS`), both untested without keys (KEEP-14). At Reality launch the split side can stay manual (section 5); the dividend amounts for K-37 are where a vendor pays off first.

### Test environment limits

- Instance C has no second source: the test tier runs with `stock_gate: off`, so the D11 gate checks nothing there (`../evidence/TestInstanceC.md`). The v2 vendor echo emulator is gone.
- Data Streams dev keys with partial entitlement (POP-106); no DON signature verification (POP-123).
- One public RPC (arb1), no quorum; no paid log RPC (Alchemy's free tier caps `eth_getLogs` at 10 blocks).
- Local signer key; keeper state on a Fly volume; calendar entries in the state, entered by one operator.
- These are test limits, not production designs.

## 7. Recommendations for the production build

Each item is a Recommended decision for the receiving team; the requirement it rests on is cited. Items that depend on a third party or a later decision point to their Linear ticket.

| Topic | Recommended | Ticket |
| --- | --- | --- |
| Build | Extend oracleSystem `v3` into the production service: the gates, the Reality module, D21, the state store, the alerting and the fork scenarios exist. Swap in the production tier items (section 1) and close the gaps there first | POP-119, POP-122 |
| Process model | One long-running service that owns the nonce and serves both the 30-minute cadence and D21 (built: K-61). Whether the D21 trigger stays in the keeper or moves to the monitor | POP-119 |
| Overnight | Accept stale names overnight at launch (D11). Add an overnight session only with a vendor that covers it (K-19) | POP-119 |
| Weekends | No Chainlink 24/7 streams at launch: without a weekend second source D11 still blocks | POP-106 |
| Second sources | Two contracted vendors (K-22) | POP-119 |
| Tolerances and Data Streams limits | From a two-week shadow of the contracted vendors; extended-hours tolerances per liquidity band; recorded in `Parameters.md` (K-20) | POP-118 |
| Cadence | 30 minutes with `maxPriceAge` 1 h. If `maxPriceAge` is shortened, shorten the cadence to keep two runs per `maxPriceAge`. Gas is negligible (KEEP-16) | — |
| Sequencer grace | 20–30 minutes, logged at Warn (K-47) | POP-118 |
| After a D21 pause | Hold the asset until a person clears it (K-64) | — |
| State store | A shared store with conditional writes and versioned backups (K-51); the reference is one file on a Fly volume | POP-124 |
| State loss | Refuse to price until an operator restores or acknowledges (K-53; built) | — |
| Reorgs in the Reality scan | Re-scan back to the `safe` block each run, keyed by block hash (K-35) | POP-99 |
| Data Streams signatures | Verify if Chainlink offers a practical method; record the method (K-14). The production tier refuses to start without it | POP-123 |
| Page repetition | One page per incident plus a daily reminder (K-69; built) | — |
| `registry_action_updated` | Implement before launch (K-29) | POP-99 |
| Calendar | Two-person review; approvals signed off by an `MS_OPS` signer; versioned store (section 5; the MVP tool has no second-person approval) | POP-119 |
| Standby keeper | A second key in the same key ring with the same IAM, never running until `setKeeper` lands (K-59B) | POP-119 |
| Asset list | The reviewed deployment manifest; drift checked by `CheckConfig` and the monitor, not the keeper (K-74, K-75) | — |
| Issuer pause schedules | Not needed for Reality (it pauses issuance only, RE-8); required before listing an issuer whose published windows exceed one run | POP-72 |
| Reality on Ethereum | Out of scope at launch; a deployment entry before any Ethereum rToken (K-40) | POP-99 |
| Reality RFQ limits and ticker status | Read hourly in the monitor, never in the keeper; never gate pricing on them (`Monitor.md`, M-101 to M-104) | — |
