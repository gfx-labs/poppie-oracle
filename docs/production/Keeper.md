# Production keeper specification

This document sets out what the production keeper for Poppie v2 on Arbitrum must do. It covers the run loop, price selection, the D11 stock-price gate, the per-issuer multiplier gates, chunked pushes, the sequencer gate, the halt latch, keeper state, signing, failover, the D21 emergency pause path and observability. It also catalogues every skip, alert and page code, every configuration knob, the deployment manifest the keeper reads, the corporate-action calendar, the data vendors the keeper needs, and the recommendations for the production build. The rationale is `../design/Design.md` ("Prices and closed markets", "Corporate actions", "Issuer pause windows", D11, D14, D21). The evidence comes from `../evidence/Keeper.md` (KEEP-*), `../issuerResearch/Reality.md` (RE-*) and test instance C (`../evidence/TestInstanceC.md`).

**Status:** guideline for the production build. Reference implementation: oracleSystem `v2` (github.com/jbarber13/poppieKeeper): `pkg/pushv2`, `pkg/gates`, `pkg/issuers/reality`, `pkg/chainlink`, `pkg/keeperstate`, `pkg/halt`, `pkg/signer`, `pkg/manifest`; `V2.md` in that repo. Code references give the file and the function (or the constant or type) in that branch. Values here are recommendations with a method; risk values belong to `Parameters.md`, alerts to `Monitor.md`, runbooks to `Operations.md`.

## 1. Scope and posture

### What the keeper is

- One service that pushes prices to `PoppieEulerOracle.keeperPushPrices` from one KMS key (D14). It calls no other contract, except `pauseAssets` on the D21 emergency path (requirement K-60).
- Price per token = Chainlink Data Streams stock price × the issuer multiplier read on-chain at one pinned block (D11).
- Launch scope: Reality rTokens only, one hub (D10, D20). xStocks is a parked module and does not gate launch.
- The keeper is trusted. A wrong push within the breaker and cumulative cap goes live at once (`../design/Design.md`, "What the oracle enforces [v1]"). Its blocking gates are the defence. When in doubt it skips the name and lets the price go stale; it never pushes a second source's price.

### What the reference implementation is

oracleSystem `v2` is internal test tooling. It implements the gates in this document, passes `make test-v2` and the Arbitrum fork scenarios (`test/arbfork`), was rehearsed on a Tenderly VNet through a real Reality split (KEEP-29), and has run hosted against instance C with live Data Streams since 2026-12-04 (Fly app `poppie-arb-keeper`). It is not the production build. Recommended: extend oracleSystem `v2` into the production service, closing the gaps below first; either way, this document is the requirement and the reference code is the worked example. Owner, repository and infrastructure: POP-119.

### What production must close

| Gap in the reference implementation | Where | Production requirement |
| --- | --- | --- |
| Keeper state is a local JSON file, written by rename with no conditional write | `pkg/keeperstate/state.go` `File.Save`; Fly volume `/data` | Durable store with conditional writes (generation match, as the halt latch's GCS backend does, `pkg/halt/backends.go` `gcsBackend.Store`), versioned backups, and a defined recovery path (K-50 to K-54) |
| No Arbitrum production target: `arbitrum` is only in the `Dev` registry, and `cmd/server` runs only the v1 pipeline. The oracle address comes from the deployment manifest (`POPPIE_MANIFEST`, K-74) or `POPPIE_ORACLE_ADDRESS` | `pkg/chains/arbitrum.go` `init`; `pkg/chains/chains.go` `Resolve` | A `prod` chain target that reads the reviewed manifest, a production entry point, and infrastructure (service, secrets, KMS, state bucket) |
| One public RPC (`https://arb1.arbitrum.io/rpc`); the quorum logic warns `rpc_no_quorum_protection` | `deploy/arb-keeper/fly.toml`; `pkg/evm/module.go` `New` | At least two independent providers for the read quorum, plus a paid RPC for the registry log scan (K-71, K-72) |
| Registry scan has no reorg handling: it advances its cursor to head and only drops logs flagged `Removed` | `pkg/issuers/reality/watcher.go` `LogScanner.Scan`, `Sync` | Re-check the trailing range each run, keyed by block hash, or scan only to a confirmed block (K-35) |
| Pinned reads pin a block number taken from a median header; some reads (keeper, balance, anchor window) use latest | `pkg/pushv2/run.go` `Runner.runOnce`, `Runner.preflight`; `pkg/evm/quorum.go` `Quorum.HeaderByNumber` | Pin one block hash every quorum endpoint has, and read everything the gates use at it (K-73) |
| Clearing holds: the reference has `cmd/keeper-state` (`show`, `hold`, `clear-hold`, `clear-trip`, `clear-delisted`), but it edits a local file with no locking, identity or reason log | `cmd/keeper-state/main.go` `main` | An audited operator tool on the durable store, with operator identity and reason (K-55) |
| No emergency pause request path; `pauseAssets` is never called | — | A preempting, authenticated, tighten-only `pauseAssets` path through the keeper service (D21; K-60 to K-66) |
| Calendar is a local file, re-read on every lookup, with no review trail | `pkg/corpactions/corpactions.go` `File.Events` | Versioned, reviewed calendar store, loaded once per run (section 5) |
| Second source is a vendor-emu echo of the primary | `../evidence/TestInstanceC.md` ("Known limits") | One or two contracted real-time vendors (section 6) |

## 2. Requirements

Each requirement has an ID (K-n), the rule ("must" or "should") with its reason, an acceptance criterion, and the evidence. "Ref" points at the reference implementation.

### 2.1 Run loop and schedule

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-1 | **Must** run on a fixed schedule, every 30 minutes at :15 and :45, with one run at a time (run lock with a TTL longer than the run timeout). Reason: `maxPriceAge` is 1 h, so one missed run still leaves the price fresh. | Two overlapping triggers produce one run and one `run_overlap` warning. | BSC schedule; ref `pkg/runlock/runlock.go` `New` (TTL = run timeout + 30 s) |
| K-2 | **Must** bound each run (110 s in the reference) so it ends before the next trigger and before the lock TTL. Every external call must have its own timeout inside that budget. | A hung vendor or RPC call ends the run cleanly, as a classified failure. | `POPPIE_RUN_TIMEOUT`; KEEP-9 |
| K-3 | **Must** follow this order each run: lock → halt latch → keeper-address and balance preflight → sequencer gate → pin a block → oracle reads → Data Streams fetch → issuer reads at the pinned block → second-source fetch → per-name decision → chunked submit → save state. Reason: the latch and preflight stop a bad keeper before any vendor work; the gates need every input from one moment. | Code review against this order; fork scenario `TestCleanPush`. | Ref `pkg/pushv2/run.go` `Runner.Run`, `Runner.runOnce` |
| K-4 | **Must** do vendor and issuer work only for names configured and seeded on the oracle. Names in the keeper's list that the oracle does not know are planned skips (`not_configured`, `unseeded`). **Must** detect drift either way between the manifest and the oracle (K-75): a manifest name not configured on the oracle, or an oracle-configured name missing from the keeper list (it would go stale silently). | Run against an oracle with 2 of 3 names configured: no Data Streams or issuer calls for the third. | Ref `pkg/pushv2/run.go` `configuredAssets`; `pkg/pushv2/manifest.go` `driftItems` |
| K-5 | **Must** isolate names. Any per-name failure (feed, quote, issuer read, gate) skips only that name. Only run-level failures fail the run (K-44). | One name's issuer read fails; every other name pushes; the run succeeds. | KEEP-8; `TestIssuerAPIDown`, `TestFailedChunkSkipsOnlyItsNames` |
| K-6 | **Must** count unplanned skips per name across runs, page when a name is skipped on `POPPIE_SKIP_PAGE_STREAK` (2) consecutive runs in a priced session, and reset the count on a push or a planned skip. Planned skips (market closed, no session feed, regular-open grace, a session no second source covers, pending split, activation imminent, not configured, unseeded) never page. | Two consecutive `no_fresh_second_source` skips produce `consecutive_skips/no_fresh_second_source` at Error; a `market_closed` in between resets it. | KEEP-12, KEEP-21; ref `run.go` `Runner.runOnce`, `Runner.logSkip` |

### 2.2 Price selection (Data Streams)

The selection follows Chainlink's 24/5 US Equities guide (POP-108). Ref `pkg/chainlink/select.go` `Select`, `check`; docs in oracleSystem `docs/src/content/docs/keeper.md`, "Data Streams input checks".

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-7 | **Must** take the report schema from the feed ID prefix (`0x0008` v8, `0x000b` v11) and require the exact blob length (288 or 448 bytes). Read fields at Chainlink's fixed word positions: v11 mid 6, `lastSeenTimestampNs` 7, bid 8, ask 10, `marketStatus` 13; v8 `lastUpdateTimestamp` 6, mid 7, status 8. Never use `lastTradedPrice`. Reason: the BSC keeper guessed the schema from length and once read a timestamp as a price. | Offline decoder tests on saved real reports for each schema; a wrong-length blob is rejected. | KEEP-15; POP-108; ref `pkg/chainlink/client.go` `decodeReport` |
| K-8 | **Must** fetch feeds concurrently with a bound (8 in flight), summarise unentitled feeds (HTTP 401/403) in one warning per run, and retry HTTP 429 with backoff. **Should** use a separate Data Streams key per consumer (keeper, admin UI, tools): the admin dashboard sharing the keeper's key caused 429s on instance C. | 83 names × up to 4 feeds fetched inside the run budget; one `feed_not_entitled` line per run. | KEEP-15, KEEP-16; POP-106 ("Rate limit") |
| K-9 | **Must** match each feed to its own session by its reported `marketStatus`: the v11 regular feed only in regular hours, extended in pre- and post-market, overnight overnight; the v8 all-hours feed whenever it reports open (regular hours in practice). Reason: outside its session a v11 feed reports the current status with its own stale price (AMD overnight +3.5% vs regular during post-market, 2026-12-07). Of the in-session reports that pass K-10, the one whose mid changed most recently wins. | Selection unit tests per session; a post-market run never uses the overnight feed. | POP-108; ref `select.go` `SessionFeed.Serves` |
| K-10 | **Must** reject an in-session report on any of: report age over `POPPIE_FEED_FRESHNESS` (`no_fresh_primary`); a zero mid (`zero_mid`, pages); mid age by `lastSeenTimestampNs` (v8: `lastUpdateTimestamp`) over the session limit (`mid_stale`); spread (ask − bid)/mid over the session limit when bid and ask are non-zero (`wide_spread`). Reason: a report can be fresh while its mid is frozen. When every feed fails, report the most serious reason (zero mid, then spread, mid age, report age). | Selection tests for each case; fork scenario where a frozen mid is skipped, not pushed. | POP-108; ref `select.go` `check` |
| K-11 | **Must** treat status 0 (unknown) with no serving feed as an unplanned skip at Warn (`market_status_unknown`), not as closed. **Must** treat "market open but no readable feed for this session" as planned (`no_session_feed`) and "every feed closed" as planned (`market_closed`). | Unit tests. | POP-108 decisions (2026-12-09) |
| K-12 | **Must**, for `POPPIE_REGULAR_OPEN_GRACE` (10 min) after 09:30 ET, treat a regular-session mid last updated before the open as a planned skip (`regular_open_pending`); after the grace it is `mid_stale`. Reason: the regular feed can carry the previous close for seconds to minutes after the open. No fallback to the extended feed. | Unit test at 09:31 and 09:41 ET. | POP-108 |
| K-13 | **Must** report a failed check in a session the keeper does not price (no second source covers it: overnight today) as the planned `no_second_source_for_session`, not `mid_stale`. Reason: otherwise frozen overnight mids during the exchanges' 20:00–21:00 ET pause would warn on every name. | Overnight run with a frozen mid logs Info only. | Ref `run.go` `Runner.decide`; oracleSystem `assets-sessions.md` (NYSE extended hours) |
| K-14 | **Should** verify Data Streams report signatures, by an off-chain verification method or an `eth_call` to the Arbitrum verifier proxy, and record the method chosen. Reason: the reference trusts the REST response over TLS and HMAC authentication; it does not check the DON signatures in `fullReport`. | If implemented, a tampered report is rejected. | Ref `client.go` `decodeReport` reads the blob only; POP-119 |

### 2.3 D11 stock-price gate

D11 (amended 2026-12-11): the second source is mandatory, the gate blocks, and it fails closed. Ref `pkg/gates/stock.go` `Stock`.

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-15 | **Must** refuse to start with no second source configured, logging at Error with `error_kind=no_second_sources`. Reason: a keeper that runs with no source can only skip every name, and an operator could mistake it for a healthy idle keeper. | Start with no vendor keys: process exits non-zero after one Error line. | D11 amended; ref `pkg/pushv2/module.go` `NewFromConfig` |
| K-16 | **Must** compare the Data Streams stock price with each second source's quote of the same ticker **before** the multiplier. Pass only if at least one fresh source agrees within the session tolerance and no fresh source disagrees. Never push the second source's price. | Fork scenario: one source 5% off blocks and pages; one stale and one agreeing pushes. | `../design/Design.md`, "Price sources and cross-check"; `TestSecondSources` |
| K-17 | **Must** use the vendor's own quote timestamp and drop quotes older than the session's maximum age (placeholders: 5 min regular, 15 min extended). A stale or missing quote is no data, never agreement. Outside regular hours an Alpha Vantage quote counts only from `extended_hours_quote`; the previous `close` is never used. | `TestAlphaVantageSessionFields`; stale quote alone fails closed. | KEEP-3, KEEP-18, KEEP-21 |
| K-18 | **Must** fail closed: no fresh agreeing quote → skip (`no_fresh_second_source`, Warn, pages on the second run). A disagreement → skip and page now (`second_source_disagrees`). Every configured source failing during a priced session → one Error per run (`second_sources_unavailable`); the run itself still succeeds and the latch is untouched. | Both sources down: no push, one page, latch streak 0. | KEEP-8, `TestSecondSources` |
| K-19 | **Must** price only the sessions that have a tolerance and quote age configured; any other session is the planned `no_second_source_for_session`. Overnight has no entry today, because no contracted vendor quotes it. Add an overnight entry only together with a vendor that covers it. | Overnight run: every name planned-skipped, nothing pages. | KEEP-18; ref `stock.go` `DefaultStockConfig` |
| K-20 | **Must** use calibrated tolerances, per session, before launch. The reference values (2% regular, 3% extended) are placeholders. Method: at least two weeks of shadow recordings of the contracted vendors against Data Streams; regular hours about 2% from first data (99th percentile 0.17%, max 0.82% Yahoo vs Nasdaq); extended hours by liquidity band, since the extended 99th percentile was 1.4% and the maximum 6.6%. Values go in `Parameters.md`. | Tolerance table in `Parameters.md` with the shadow data cited. | KEEP-18; POP-118 |
| K-21 | **Must** refuse a non-positive or infinite primary price inside the gate (`invalid_primary_price`, pages), as a backstop to K-10. | Unit test. | POP-108; ref `stock.go` `Stock` |
| K-22 | **Should** be configurable as one or two vendors with the rule "at least one agrees, none disagrees". Recommended: two, so one vendor outage does not stop pricing (at `maxPriceAge` 1 h every name goes stale within the hour of a sole vendor's outage). | Config with two vendors; one down → pushes continue. | `../design/Design.md` ("Price sources and cross-check") |

### 2.4 Multiplier gates (per issuer)

The keeper is issuer-agnostic. Each issuer is a module with one interface: a per-run read of its configured names at the pinned block, per-name notices, a per-name gate returning the multiplier, a skip code, alerts and whether the skip is planned or pages, and a hook after a push lands (`pkg/issuer/issuer.go`; KEEP-23). A chain lists its issuer modules; a listed module that fails to build fails the keeper.

#### Reality (launch issuer)

The rToken is the oracle base. Price = equity × `uiMultiplier()` / 1e18. The multiplier carries splits only and steps when Reality's admin Safe executes a registry action; nothing is scheduled on-chain (RE-1, RE-2). Ref `pkg/issuers/reality`.

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-23 | **Must** read, at the pinned block, the beacon's `implementation()` and, per token, `uiMultiplier`, `paused`, `rebaseIndex`, ERC-165 `0xa60bf13d`, `actionOracle()` (`0x7b377df0`) and `isDelisted()` (`0x4ad09aa5`), in batched multicalls. A failed call fails only that token (`issuer_read_failed`, pages); an RPC failure fails the run. | Unit and fork tests. | RE-1, RE-20; ref `pkg/issuers/reality/reader.go` `Reader.Read`, `decodeState` |
| K-24 | **Must** check steps, never levels. Compare only the multiplier step since the last accepted push with one executed registry action and one calendar entry. Never compare a Reality multiplier with a cumulative split factor or another issuer's multiplier. Reason: rHON's multiplier is 0.25 against HON's real factor 0.5, and Reality keeps it (mint and redemption price rHON at HON × 0.25). | No code path reads a cumulative factor; rHON prices at its current multiplier. | KEEP-30; RE-4, RE-19, RE-21 |
| K-25 | **Must** accept a step only if exactly one executed Rebase action since the last accepted push matches it within 0.1%, **and** an unused calendar `split`, `reverse_split` or `approval` within 4 days of the action's effective time has the same ratio. Each action and each calendar entry explains one step only; a dividend never explains a step. Anything else skips and pages (`unexplained_multiplier_change`). | `TestRealityDuplicateExecution` (rHON double execution pages); `gate_test.go`. | KEEP-25; RE-4 |
| K-26 | **Must** hold, never price through the gap between Reality's step and split-adjusted equity: push as usual before the effective time; `split_pending` (planned) from the effective time until executed, for up to 4 h; after execution, `split_regime_pending` (planned) while equity × new multiplier is closer to last × ratio than to last; page if that hold lasts past 09:30 New York on the ex-date + 2 h. Push the 0% move once equity is split-adjusted. | `TestRealitySplitRegime`, `TestRealityReverseSplit`; VNet rehearsal. | KEEP-24, KEEP-29; RE-5, RE-13 |
| K-27 | **Must** page once when an action is past effective + 4 h and unexecuted (`registry_action_unexecuted`), keep pricing while equity is unmoved, and hold with a page (`split_not_executed`) if the equity source is already post-split. Watch open actions for the registry's full execution window (120 days after the action date; 24 h before it is also allowed). | `gate_test.go`; open actions older than 4 h still tracked at day 100. | RE-4, RE-20 (`ActionNotInExecutionWindow`); ref `gate.go` `RealityConfig.Open` |
| K-28 | **Must** page once per action when an open Rebase action repeats the ratio of an action already executed on the same token (`registry_duplicate_open`). Reason: Reality's cancellation bug left 33 such actions executable on 2026-12-10; executing one applies the step twice. The check is non-blocking until the action executes, when K-25 pages. **Must** also run the open-action sweep (`script/arbitrum/reality-open-actions.py`) as a listing check. | Unit test with an executed and an open duplicate; page fires once. | RE-14, RE-19; KEEP-30; ref `gate.go` `DuplicateOpen`; `issuer.go` `realityRun.Gate` |
| K-29 | **Should** page when an `ActionUpdated` changes the ratio, date or status of an action already seen (`registry_action_updated`, proposed). Reason: `updateAction()` can change a `Valid` action in place; status `Invalid` cancels without an `ActionCanceled` event. The reference takes the latest update per id and treats `Invalid` as cancelled, but does not alert on the change. | Unit test with two updates to one id. | RE-20; POP-99 (not implemented) |
| K-30 | **Must** stop pricing a name the run `isDelisted()` turns true (`reality_delisted`, pages every run) and keep it held after a relist (`reality_relisted`, pages) until a person clears it with the tool in K-55. Reason: a delisted token is worthless; the flag is reversible by Reality's admin Safe and blocks no transfer, so a relist must not resume pricing on its own. The Oracle Safe then pauses the asset and the name is wound down (`Operations.md`). | `issuer_test.go` delist and relist cases; fork test on rEA or a VNet `delist()`. | RE-18, RE-20; ref `issuer.go` `realityRun.Gate`; `reader.go` `decodeState` |
| K-31 | **Must** halt every Reality name and page when the beacon returns an implementation other than the reviewed one (`reality_beacon_changed`), and halt a token whose `actionOracle()` differs from the configured registry, whose `rebaseIndex` ≠ 1e18, or which loses ERC-8056 (`reality_registry_replaced`, `reality_rebase_index_set`, `reality_not_erc8056`). Reason: one Safe can upgrade all 3,338 tokens at once with no timelock, to code that may change balances (RE-3, RE-7). | `TestRealityBeaconUpgrade`, `TestRealityRegistryReplaced`. | KEEP-26; RE-3, RE-7 |
| K-32 | **Must** record a beacon `Upgraded` event or a registry replacement as a persistent trip that halts until a person clears it, even if reverted on-chain. A registry set from the zero address is token creation, logged at Info, not a trip. | Both fork tests stay halted after the on-chain revert; `TestBookRegistryInitialisedIsNotATrip`. | KEEP-26, KEEP-28; RE-16 |
| K-33 | **Must** scan the registry, the beacon and the listed tokens for `ActionUpdated`, `ActionExecuted`, `ActionCancelled`, registry replaced, `Upgraded`, `Delisted`, `Relisted` and `ExpirationDurationUpdated`, counting each event only from the contract that emits it. A changed execution window pages (`reality_execution_window_changed`) without halting. | `events_test.go` against real logs in `testdata/reality`. | RE-20; ref `watcher.go` `LogScanner.Scan`; `events.go` `Decode` |
| K-34 | **Must** hold every Reality name (`reality_registry_incomplete`, unplanned, pages on the second run) while the scan is behind head or failed. Reason: an unseen execution would look unexplained. | `TestRealityRegistry*`; scan error mid-run holds. | KEEP-26; ref `issuer.go` `Issuer.Prepare` |
| K-35 | **Must** handle reorgs in the registry scan. Recommended: scan to head each run (so executions are seen promptly), then re-scan a trailing window each run and replace that window's events by block hash; the window must reach at least Arbitrum's `safe` block (measure the usual lag on the chosen RPC providers). A step whose executing block is not yet below `safe` and not yet seen should hold, not page. | Fork test: an event removed by a reorg is dropped from the book. | POP-99; KEEP-27 ("No reorg handling yet") |
| K-36 | **Must** bootstrap a fresh book from far enough back to see every action still executable: the reference looks back 125 days (120-day window plus margin) and prunes actions 125 days after their effective time. **Should** make bootstrap fast: with the reference defaults (125 days ≈ 43.2M blocks, at most 2M blocks per run, 10,000 blocks per `eth_getLogs`), a fresh book takes about 22 runs (about 11 h) during which every Reality name is held. Recommended: a paid log RPC that accepts wide ranges with `POPPIE_REALITY_SCAN_CHUNK` and `POPPIE_REALITY_SCAN_MAX_BLOCKS` raised, a backfill tool run before the keeper starts, or reading open actions directly from the registry (`getActionStatus`, and `getActions` if confirmed). | Measured time from empty state to all names priced, under 1 run with the chosen method. | POP-99; RE-20; ref `watcher.go` `DefaultScanConfig`, `Book.Prune` |
| K-37 | **Must** warn ahead of a calendar dividend whose expected ex-date drop (amount ÷ equity, or 1 − 1/ratio) exceeds the per-push breaker (`dividend_exceeds_breaker`), **once per dividend** (the reference repeats it every run, KEEP-29). Reason: Reality dividends never touch the multiplier, so the drop goes through the stock gate and breaker; a drop over the breaker leaves the name stale until `adminSetPrice`. | Unit test: one warning per dividend. | KEEP-27, KEEP-29; RE-9, RE-15; POP-99 |
| K-38 | **Should** cross-check calendar dividends against registry `Distribution` actions for the warning only, never to accept a price. | Unit test. | RE-15; POP-99 |
| K-39 | **Must** treat a paused rToken as `issuer_paused` (unplanned, pages on the second run). Reason: since 2026-10-17 Reality pauses only issuance around actions; a transfer pause is unplanned. Never pause the oracle for an issuer pause. | `TestIssuerPause`-style fork test on an rToken. | RE-8; D8; `../design/Design.md`, "Issuer pause windows" |
| K-40 | **Must** support a per-chain Reality deployment entry (registry, beacon, reviewed implementation, scan start block) and refuse to price a chain without one. Ethereum (RE-17) needs its own entry before any Ethereum rToken is used. | Validation error for a chain with no entry. | RE-17; POP-99; ref `module.go` `init`, `validateAsset` |

**Listing checks the keeper relies on:** `Operations.md`, section 3.1. The keeper enforces the delisted and control checks every run; the others are checked before listing.

#### xStocks (parked; not at launch)

The module exists and passes its fork scenarios, but no chain lists it (`pkg/chains/arbitrum.go` `init`). Summary of its rules, for when it is listed (POP-72):

- Price the V2 wrapper with `convertToAssets(1e18)`, which must equal the token's `getCurrentMultiplier()`; else skip and page (`wrapper_token_mismatch`).
- Poll `newMultiplier` and `newMultiplierActivationTime` (87% of tokens emit no schedule events, KEEP-5). Call Backed's multiplier API only for a name with a pending schedule, a changed multiplier or no stored reference (KEEP-6).
- Skip while a `Split` or `ReverseSplit` is pending (planned), and when activation is within 5 min of the read block (planned) (KEEP-10, KEEP-12).
- Page on a schedule missing from the API, an API mismatch, an `Administrative` reason (pending or activated since the last push), or a change with no calendar match (KEEP-11, KEEP-12, KEEP-21).
- Accept exact management-fee steps, (1 − fee)^k (KEEP-13); dividends without a ratio up to +5% (KEEP-14).
- Page on Backed's wind-down signals (`Issuance` missing from `allowedOperations`, or trading halted) without stopping pricing (KEEP-20).
- Known gaps: calendar entries are not marked used, so one entry can explain several steps inside the 7-day lookback; Backed's status catalogue walk costs 35–55 s per run.

### 2.5 Breaker preflight

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-41 | **Must** simulate the oracle's per-push breaker and cumulative cap off-chain, including anchor rotation, for each name at the pinned block's time, and skip names that would fail (`guard_skip`, unplanned, pages on the second run). Reason: one failing entry reverts the whole batch. | `CheckGuardsAt` tests; a name the contract accepts after anchor rotation is not dropped. | KEEP-21 (8); ref `run.go` `Runner.decide`; `pkg/oracle/preflight.go` `CheckGuardsAt` |
| K-42 | **Must**, if a chunk reverts on a guard error anyway, drop the name the revert names (from JSON-RPC error data or either text format), page for it at once (`batch_revert`), and retry the chunk once without it. | `TestBatchRevertDropsAndPages`; `TestExtractRevertAddress`. | KEEP-22; ref `run.go` `Runner.submit`, `isGuardRevert`, `extractRevertAddress` |

### 2.6 Chunking and gas

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-43 | **Must** chunk pushes (`MaxPushBatch`, 100 in the reference) and send chunks in sequence from one nonce stream. A failed chunk skips only its names (`chunk_failed`, counted in their streaks); the run fails only if no chunk lands. Size check: a 500-asset push measured 3.55M gas (A7), 14.7k gas per asset on a first push after seeding (KEEP-16), far under Arbitrum's 32M per-transaction limit, so 100 per chunk (at most about 1.5M gas) leaves wide margin and limits the blast radius of one failure. Estimate gas per chunk, add the limit buffer (50% on Arbitrum), and retry once at 2 × gas used on out-of-gas. | `TestChunking`, `TestFailedChunkSkipsOnlyItsNames`. | KEEP-16; A7; ref `run.go` `Runner.submit`; `pkg/oracle/writer.go` `Writer.PushPrices` |

### 2.7 Sequencer gate and grace

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-47 | **Must** read Chainlink's Arbitrum sequencer uptime feed (`0xFdB6…697D`) each run and not push while it reports down, while its round has `startedAt = 0`, or within the grace period after it comes back (`POPPIE_SEQUENCER_GRACE`, 20 min placeholder). Reason: users need time to repay or add collateral before liquidations resume. Downtime logs at Error. **Must** log the grace period at Warn, not Error, so a restart pages once (for the downtime), not every run of the grace. An undecodable feed is a run failure. | `TestSequencerGate`, `TestSequencerRoundNotStarted`. | KEEP-17, KEEP-21 (7); ref `run.go` `Runner.sequencerUp`; grace value: `Parameters.md` |

### 2.8 Halt latch

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-44 | **Must** trip a durable halt latch after `POPPIE_HALT_FAILURE_STREAK` (3) consecutive failed runs; while tripped, every run exits at once with one Error (`halted`) until a person clears it. A successful run resets the streak. Corrupt latch state reads as tripped (fail closed). **Counts as a failed run:** preflight keeper-address mismatch, keeper balance below the minimum, RPC failure on any run-level read (head, oracle states, anchor window, sequencer feed, issuer multicall), undecodable sequencer feed, unreadable keeper state, and no chunk landing when names were priced (signer, nonce, revert, timeout). **Does not count:** any per-name skip, a run where every name is planned-skipped, the sequencer gate holding, every second source down, a run overlap. | Three consecutive KMS outages trip the latch; three closed-market runs do not. | KEEP-8, KEEP-9; ref `pkg/halt/halt.go` `Manager.RecordFailure`; `run.go` `Runner.Run` |
| K-45 | **Must** store the latch where the keeper can read and conditionally write it and a person can clear it with an audited command (`halt status|trip|clear` in the reference). **Must not** run with the latch disabled: the reference only warns (`halt_disabled`, `runlock_disabled`) when no bucket or directory is set; production must refuse to start. | Start with no latch backend: exits. | Ref `pkg/halt/backends.go` `New`; `cmd/halt/main.go` `main` |
| K-46 | **Must not** let the latch block the D21 emergency pause path (K-62). | Tripped latch; emergency request still lands. | D21 |

### 2.9 Keeper state

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-50 | **Must** persist, per chain: per name the last accepted multiplier, push time, push price, pinned push block, skip streak, last skip code and time (and, for xStocks, schedules seen while pending with Backed's reason); per issuer, Reality's book: scan cursor, Rebase actions (latest update per id, execution, cancellation), trips, consumed actions, used calendar entries, one-shot alert marks, and the delisted set. Add the D21 frozen set (K-64). Reason: the multiplier gate needs the last accepted multiplier (on-chain history is missing for 87% of xStocks tokens; Reality's steps need the last push block). | Schema documented; round-trip test. | KEEP-7; ref `pkg/keeperstate/state.go`; `pkg/issuers/reality/watcher.go` (type `Book`) |
| K-51 | **Must** write state with a conditional write (generation match) so two writers cannot silently overwrite each other; a conflict pages and stops the run. **Must** keep versioned backups (object versioning, at least 30 days). **Must** page on a failed save (`state_save_failed`). | Concurrent write test returns a conflict. | KEEP-7; halt latch GCS backend `backends.go` `gcsBackend.Store` |
| K-52 | **Must** treat unreadable state as a run failure (counts toward the latch), not as empty state. | Corrupt the object: run fails with `config`. | Ref `run.go` `Runner.runOnce` |
| K-53 | **Must** fail closed on state loss. If state is missing but the store shows a previous version existed (or a marker kept with the halt latch says the keeper has run before), refuse to price until an operator either restores a backup or explicitly acknowledges a bootstrap. Reason: bootstrap accepts every current multiplier unchecked (a rogue change during the loss would pass), and it silently drops human-review holds: Reality trips, the delisted set and D21 freezes. | Delete state with history present: keeper refuses with a clear Error. | KEEP-7; ref bootstrap path `reality/gate.go` `Gate`, `run.go` `Runner.runOnce` |
| K-54 | **Must**, on an acknowledged bootstrap: accept current multipliers with one Error per run listing them (`multiplier_bootstrapped`); for Reality, consider executions within the 4-day calendar window and hold (`split_regime_pending`) if equity is still on the other side; rebuild the registry book per K-36 before pricing; and re-apply known delistings from `isDelisted()`. The operator checks every listed multiplier against Reality's registry history before clearing. | `TestCleanPush` bootstrap alert; Reality bootstrap unit test. | KEEP-7, KEEP-21 (4) |
| K-55 | **Must** provide an operator tool for state changes (the reference's `cmd/keeper-state` is a local-file prototype with no identity or reason log): clear a Reality trip, clear a delisted or relisted hold, clear a D21 freeze, mark a calendar entry used or unused, show state. Each action takes a reason, is logged with the operator's identity, and writes with a conditional write. **Should** require a second person for clears. | Tool exists and is the only documented path in `Operations.md`. | Ref messages "clear issuers.reality.trips in keeper state" (`issuer.go` `Issuer.Prepare`), "clear issuers.reality.delisted" (`realityRun.Gate`) |

### 2.10 Signing

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-56 | **Must** sign with one Google Cloud KMS secp256k1 key (HSM protection level) on a dedicated key ring, with `cloudkms.signer` IAM granted only to the keeper's service account, and KMS audit logs (data access) alerted on any use by another principal. Low-S normalisation and recovery-id derivation must be tested. | IAM review; `TestGCPKMSSignerAgainstEmulator` (60 signatures, high-S half the time). | D14; KEEP-9 |
| K-57 | **Must** bound each signature, client retries included (`POPPIE_KMS_SIGN_TIMEOUT`, 15 s). Reason: the KMS client retries `Unavailable` for up to 60 s per call, most of a 110 s run. | `TestKMSOutage` fails fast as `signer`. | KEEP-9; ref `pkg/signer/gcpkms.go` `GCPKMSSigner.signDigest` |
| K-58 | **Must** refuse to push when the signer's address is not the oracle's `keeper()` (run failure, `config`). **Must** refuse to push below a balance floor (`insufficient_funds`) and warn below a higher level. Floor and warning follow the one balance rule in `Parameters.md`, section 6 (floor = one day of runs at the 99th-percentile gas price plus the pause reserve of K-63; warning = floor plus seven days of runs). The reference's 0.005 ETH floor and 0.02 ETH warning were sized for 71 names at 0.00009 ETH per run (KEEP-16). **Should** give the low-balance warning an `error_kind` (`keeper_balance_low`; the reference has none). | Wrong key: run fails before any vendor call. | KEEP-8; ref `run.go` `Runner.preflight` |
| K-59 | **Must** refuse emulator wiring and unauthenticated KMS endpoints in production (`POPPIE_KMS_ENDPOINT` with `POPPIE_ENV=prod`). | Start-up error. | KEEP-21 (10); ref `gcpkms.go` `NewGCPKMS` |

### 2.11 One process per key, and failover

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-59A | **Must** run exactly one keeper process per key. Never two, even with nonce coordination. Reason: one nonce stream, one writer of keeper state, and the emergency path's preemption (K-61) all assume a single process. | Deployment config allows one instance; the run lock is held per chain. | D14 |
| K-59B | **Must** fail over by the Oracle Safe calling `setKeeper` to a standby key, after the primary process is stopped. The standby process stays stopped (or in a standby mode that does not count the keeper mismatch as a failure) until `setKeeper` lands. The standby uses the same state store; the run lock and the conditional state write stop the old process if it comes back. Rehearse the runbook (`Operations.md`, R4) before launch. | Rehearsal record: stop, `setKeeper`, standby pushes, old process refuses (mismatch). | D14 |

### 2.12 Emergency pause path (D21)

D21 lets the monitor freeze a market with no human step, tighten-only. Case (1), an `AdminPriceForced` that matches no registered intent or deviates from the keeper's market reference beyond the stock-gate tolerance, is answered by `pauseAssets` from the keeper key. The keeper service is the single writer of that key's nonce, so the request must go through it. Fork-verified on instance C (2026-12-11): after a keeper `pauseAssets(rAAPL)` the router quote reverts `AssetIsPaused` (`0x96b87820`); the admin re-setting the price does not unpause; a keeper push at market then reverts `CircuitBreakerTriggered` (`0x249ffe6a`) against the attacker's price. Alert rules and the freeze service are in `Monitor.md`.

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-60 | **Must** accept emergency pause requests from the monitor over an authenticated channel (for example Pub/Sub with one IAM-restricted publisher, or OIDC-authenticated HTTPS). A request names assets, the trigger (event tx hash and log index) and a reason. The path can only call `pauseAssets`; it can never push, unpause or call anything else. | A request from another principal is rejected; a request for a push is impossible by construction. | D21 |
| K-61 | **Must** preempt scheduled work: a pause request is submitted within 10 s of receipt, inside the freeze budget of `Monitor.md`, section 3.3. If a push run is in progress it stops before its next chunk, and the pause takes the next nonce. **Must** run as a long-lived service that owns the nonce and serves both the schedule and the request queue: one-shot jobs cannot preempt. | Request during a 5-chunk run: pause lands before chunk 3. | D21 ("single writer of the keeper key nonce") |
| K-62 | **Must** send the pause regardless of the halt latch, the second sources, the sequencer gate (queue it and send as soon as the sequencer accepts transactions) and the push balance floor. | Each condition tested. | D21 (tighten-only) |
| K-63 | **Must** keep a gas reserve for pauses above the push floor (K-58), and page if the balance falls below the reserve. | Balance below floor: pushes refused, pause still sent. | — |
| K-64 | **Must** record each paused asset as frozen in keeper state and not push it until a person clears it with K-55, after a trusted re-seed by the Oracle Safe. Reason: without a hold, a keeper pushes a paused asset whose price was re-set by the admin, so a market push within the breaker of the admin price would unpause it on the next run; a compromised Safe could then repeat the attack. **Implemented in the reference (`run.go` `Runner.decide`):** an asset seen paused on the oracle gets an operator hold (`operator_hold_set`, Error once); while held the name skips as planned `operator_hold`; `keeper-state clear-hold` marks it released, the next push unpauses it, and the keeper drops the hold once it sees the asset unpaused. | Fork test `TestOraclePauseHoldsUntilCleared` (oracleSystem `test/arbfork`): pause, admin re-seed at market, next run does not push; after release it pushes. | D21; instance C fork check |
| K-65 | **Must** be idempotent: a request for an already-paused asset is logged and not sent. **Should** page when a request names more than a set share of assets (for example 10%): a compromised monitor can freeze the market (a denial of service, not a theft), and a person should know at once. | Unit tests. | D21 limits |
| K-66 | **Must** publish, each run, the keeper's market reference per name: the gated stock price (agreeing primary and second source), the multiplier and the session, with the block and time. Reason: the monitor's deviation trigger compares `AdminPriceForced` with it, using the stock-gate tolerance. | Monitor reads the reference for every priced name. | D21 (1) |

### 2.13 Observability

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-67 | **Must** log structured JSON with, on every skip, alert and failure: `op`, `error_kind` (the code), `asset` (label), `asset_address`, `chain`, `reason`, `skip_streak`; on run results: `block`, `pushed`, `skipped`, `txs`, `duration`; on chunks: `tx_hash`, `chunk_start`, `chunk_size`. Codes are stable identifiers; a renamed code is a breaking change for `Monitor.md`. | Log schema test. | Ref `run.go` `Runner.logSkip` |
| K-68 | **Must** map severities to actions: **page** = Error log (a person now); **alert** = Warn, which pages only after the skip streak or is reviewed in working hours; **log** = Info. Every code in section 3 has one fixed class. Planned skips are Info and never page. | Section 3 table matches code. | KEEP-21; "any ERROR log pages" (`V2.md`) |
| K-69 | **Should** de-duplicate pages: one page per incident with a reminder (for example daily), not one per run, for persistent holds such as `reality_delisted`, `reality_relisted`, `paused_unseeded`, and the D21 frozen set. **Should** log a paging issuer alert once: the reference logs `registry_duplicate_open` and `registry_action_unexecuted` twice, in the issuer and again in the runner (`issuer.go` `realityRun.Gate`, `run.go` `Runner.decide`). | Alert history over a held name shows one page. | — |
| K-70 | **Must** export run metrics (success, names pushed, skips by code, Reality scan lag in blocks, run duration, balance) and be covered by a dead-man check in the monitor: no successful run within 45 min during a priced session pages. Reason: a keeper that stops running logs nothing. | Monitor rule in `Monitor.md` (M-23). | — |

### 2.14 RPC and pinned reads

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-71 | **Must** read through at least two independent Arbitrum RPC providers, with a strict-majority quorum on calls and receipts (three providers gives a quorum of two that survives one outage). Endpoints on the wrong chain fail start-up. Dissent is logged (`rpc_dissent`). Reason: one RPC can lie or lag; with one endpoint the reference has no protection (`rpc_no_quorum_protection`). | Start-up log shows `endpoints_healthy >= 2`; a test endpoint returning a wrong value is outvoted. | POP-119 (second provider); ref `pkg/evm/quorum.go` `majority`; `module.go` `New` |
| K-72 | **Must** run the Reality log scan on a paid RPC that allows wide `eth_getLogs` ranges with address and topic filters. Reason: the Alchemy free tier allows 10 blocks per call. Logs come from the first healthy client (no quorum: `quorum.go` `Quorum.FilterLogs`), so **should** cross-check the scan cursor's block hash against the quorum. | Fresh-book scan completes in one run (K-36). | KEEP-27; POP-119 (paid log RPC) |
| K-73 | **Must** pin one block per run by hash, at a height every quorum endpoint has (head minus a small margin), and make every gate input that comes from the chain (oracle states, anchor window, issuer reads) at that block, using EIP-1898 block-hash reads. Keeper address and balance may be read at latest. Reason: the gates pair the multiplier with oracle state and equity; mixing blocks breaks that pairing. The reference pins a block number from a median-base-fee header (`quorum.go` `Quorum.HeaderByNumber`) and reads the anchor window at latest (`run.go` `Runner.runOnce`). | Reads in one run carry one block hash. | KEEP-12 ("read at one pinned block"); RE-5 |

### 2.15 Deployment manifest and drift

The deployment manifest (`deployments/arbitrum-prod.json` in poppieOracle; `Operations.md`, section 3.2) is the reviewed record of the expected on-chain state. The reference keeper reads it through `POPPIE_MANIFEST` (`pkg/manifest/manifest.go` `Load`).

| ID | Requirement | Acceptance | Evidence |
| --- | --- | --- | --- |
| K-74 | **Must** read the oracle address and the listed names from the manifest, and **must** refuse to start when the manifest's chain ID differs from the chain, when `POPPIE_ORACLE_ADDRESS` is also set and differs from the manifest, or when a manifest contract address has no code. Reason: a keeper pointed at the wrong chain or a stale address must fail before it signs anything. | Each case: the process exits non-zero with one Error line. | Ref `pkg/pushv2/module.go` `NewFromConfig`; `pkg/pushv2/manifest.go` `checkManifestCode` |
| K-75 | **Must** check drift oracle-side each run: compare the manifest's listed names and settings with what the oracle holds (`readOracle`, `driftItems`), page `manifest_drift` only when the set of drifted items changes (its hash differs from the last one recorded), and log `manifest_drift_unchanged` and `manifest_drift_cleared` without paging. **Must never** block or delay a push because of drift. Reason: drift is a review signal; the on-chain guards and the gates protect the price. | Drift present for three runs: one page; drift cleared: one log line; pushes unaffected throughout. | Ref `manifest.go` `checkManifestDrift`, `recordDrift` |

## 3. Code catalogue

Every skip, alert and page code the reference keeper emits, as `error_kind` in logs. "Planned" skips reset the skip streak and never page. "Unplanned" skips count toward the streak and page as `consecutive_skips/<code>` on the second consecutive run in a priced session (`POPPIE_SKIP_PAGE_STREAK`). Severity: **page** = Error log; **alert** = Warn; **log** = Info. "Proposed" codes do not exist yet and are recommended by this document. "Where" gives the file and the function (or constant) that emits the code in the reference.

### 3.1 Run level (`pkg/pushv2`, `pkg/halt`, `pkg/runlock`, `pkg/evm`, `pkg/oracle`, `pkg/signer`)

| Code | Where | Meaning | Planned | Severity | Operator action |
| --- | --- | --- | --- | --- | --- |
| `no_second_sources` | `pushv2/module.go` `NewFromConfig` | No second price source configured; the keeper refuses to start (D11) | — | page | Configure vendor keys; never start without one |
| `halted` | `pushv2/run.go` `Runner.Run` | Halt latch tripped; the run exits | — | page, every run | Find the cause, fix it, `halt clear` |
| `halt_tripped` | `halt/halt.go` `Manager.Trip`, `Manager.RecordFailure` | Latch just tripped (3 failed runs, or manual) | — | page | As `halted` |
| `halt_disabled` | `halt/backends.go` `New` | No latch backend configured | — | alert (production must refuse to start, K-45) | Configure the state bucket |
| `halt_record_failed` | `pushv2/run.go` `Runner.Run` | Could not record a failed run in the latch | — | page | Check the latch store; the streak may be undercounted |
| `run_overlap` | `runlock/runlock.go` `Manager.Acquire` | Another run holds the lock; this run exits | — | alert | Expected if a run overran; investigate if repeated |
| `runlock_disabled` | `runlock/runlock.go` `New` | No lock backend configured | — | alert (production must refuse to start) | Configure the state bucket |
| `insufficient_funds` | `pushv2/run.go` `Runner.preflight`; `oracle/writer.go` `classifySendError` | Keeper balance below the floor (preflight), or a send failed for funds | — | page; counts toward latch | Fund the keeper key |
| (no code) "keeper balance low" | `pushv2/run.go` `Runner.preflight` | Balance below the warning level | — | alert (should be `keeper_balance_low`, K-58) | Fund within days |
| `config` (run failure kind) | `pushv2/run.go` `Runner.runOnce`, `Runner.preflight` | Keeper-address mismatch, unreadable keeper state, bad push arguments | — | page; counts toward latch | Mismatch: check `setKeeper` and which key runs; state: restore (K-53) |
| `rpc` (run failure kind) | `evm/quorum.go` `majority`; `pushv2/run.go` `Runner.runOnce` | No quorum or RPC failure on a run-level read, sequencer feed, issuer multicall | — | page; counts toward latch | Check providers; add or replace one |
| `signer` (run failure kind) | `signer/gcpkms.go` `GCPKMSSigner.SignTx`, `signDigest` | KMS sign failed or timed out (15 s) | — | page; counts toward latch | Check KMS status and IAM; audit logs |
| `nonce`, `tx_revert`, `tx_out_of_gas`, `tx_timeout`, `circuit_breaker`, `not_configured` (run failure kinds) | Kinds defined in `perrors/errors.go` (constants); classified in `oracle/writer.go` `classifyEstimateError`, `classifySendError`, `Writer.waitMined` | A chunk's send, revert, gas or confirmation failure; with no chunk landed the run fails | — | page; counts toward latch | Read the chunk log and receipt; check gas and nonce |
| `rpc_no_quorum_protection` | `evm/module.go` `New` | One RPC endpoint configured | — | alert (production: at least two, K-71) | Add providers |
| `rpc_dissent` | `evm/quorum.go` `majority` | An endpoint disagreed with the quorum | — | alert | Check that provider; replace if repeated |
| `sequencer_gate` | `pushv2/run.go` `Runner.runOnce` (`sequencerUp`) | Sequencer down, round not started, or inside the restart grace; nothing pushed; run succeeds (does not count toward the halt latch) | planned (whole run) | Error (page) while down or round not started; Warn inside the restart grace | None while down; confirm the restart time |
| `second_sources_unavailable` | `pushv2/run.go` `Runner.runOnce` | Every second source failed during a priced session; every name fails closed | — | page | Check vendor status and keys; names go stale within `maxPriceAge` |
| `second_source_failed` | `pushv2/run.go` `Runner.fetchQuotes` | One second source failed this run | — | alert | Watch; page comes from the per-name streak or the line above |
| `multiplier_bootstrapped` | `pushv2/run.go` `Runner.runOnce` (one line listing names); issuers emit it per name at Info | Multipliers accepted with no reference (first run or state lost) | — | page, every run with bootstrapped names | Check each against the issuer's history (K-54) |
| `multiplier_change_accepted` | `pushv2/run.go` `Runner.decide` | A multiplier step was explained and accepted | — | alert | Review the explanation |
| `state_save_failed` | `pushv2/run.go` `Runner.runOnce`; `reality/issuer.go` `realityRun.Close` | Keeper state not saved | — | page | Fix the store; next run reuses the previous state |
| `feed_not_entitled` | `chainlink/client.go` `Client.GetLatestPricesConcurrent` | Data Streams 401/403 for some feeds (one line per run with a count) | — | alert | Entitlement request (POP-106); check subscription end dates |
| (no code) "chainlink feed fetch failed", "failed to decode chainlink report" | `chainlink/client.go` `Client.fetchOne` | One feed fetch or decode failed | — | alert | Watch; repeated decode failures mean a schema change |
| (proposed) `emergency_pause_sent`, `emergency_pause_failed`, `emergency_request_rejected` | — | D21 path (K-60 to K-65) | — | page | Per `Operations.md` D21 runbook |
| `operator_hold_set` | `pushv2/run.go` `Runner.decide` | The asset is paused on the oracle and the keeper has placed an operator hold (K-64) | — | Error once | Review (D21 freeze or admin pause), trusted re-seed, then `keeper-state clear-hold` |
| `operator_hold` | `pushv2/run.go` `Runner.decide` | The name is under an operator hold (oracle pause, or a manual `keeper-state hold`) | planned | log (the hold itself paged once) | As above |
| `manifest_drift` | `pushv2/manifest.go` `Runner.recordDrift` | The manifest and the oracle disagree; the set of drifted items changed (K-75) | — | page | Review the listed items; fix the chain or update the manifest through review |
| `manifest_drift_unchanged`, `manifest_drift_cleared` | `pushv2/manifest.go` `Runner.recordDrift` | Same drift set as last run; drift gone | — | log | None |
| (proposed) `state_conflict`, `state_missing` | — | Conditional write lost; state missing with history (K-51, K-53) | — | page; run stops | Check for a second process; restore |

### 3.2 Per-name runner and selection codes (`pkg/pushv2`, `pkg/chainlink`, `pkg/gates`)

| Code | Where | Meaning | Planned | Severity | Operator action |
| --- | --- | --- | --- | --- | --- |
| `not_configured` | `pushv2/run.go` `Runner.decide` | In the keeper list, not configured on the oracle | planned | log | Remove from the list, or finish the listing |
| `unseeded` | `pushv2/run.go` `Runner.decide` | Configured, never seeded | planned | log | Oracle Safe `adminSetPrice` (listing step 3) |
| `paused_unseeded` | `pushv2/run.go` `Runner.decide` | Oracle-paused, price wiped | — | page, every run | If intended (wind-down, D21): expected; else investigate, re-seed |
| `no_issuer` | `pushv2/run.go` `Runner.decide` | No issuer module for the asset's multiplier type | — | page | Configuration error; fix the build |
| `market_closed` | `chainlink/select.go` `Select` | Every feed reports closed (weekend, holiday) | planned | log | None |
| `no_session_feed` | `chainlink/select.go` `Select` | Market open; no readable feed for this session | planned | log | Entitlement (POP-106) if unexpected |
| `regular_open_pending` | `chainlink/select.go` `check` | Regular mid predates 09:30 ET, within the grace | planned | log | None |
| `market_status_unknown` | `chainlink/select.go` `Select` | A feed reports status 0 and none serves the session | unplanned | alert | Ask Chainlink if persistent |
| `no_fresh_primary` | `chainlink/select.go` `check` | In-session report older than the report age limit | unplanned | alert | Check Data Streams status |
| `mid_stale` | `chainlink/select.go` `check` | Mid unchanged longer than the session limit | unplanned | alert | Check the name (halt?) and the feed |
| `wide_spread` | `chainlink/select.go` `check` | Spread above the session limit | unplanned | alert | Check liquidity; review the limit (`Parameters.md`) |
| `zero_mid` | `chainlink/select.go` `check` | In-session feed reports a zero mid | unplanned | page | Raise with Chainlink |
| `no_second_source_for_session` | `gates/stock.go` `Stock` | Session not priced (no second source covers it: overnight) | planned | log | None |
| `no_fresh_second_source` | `gates/stock.go` `Stock` | No fresh quote from any second source | unplanned | alert | Check vendor coverage of the ticker |
| `second_source_disagrees` | `gates/stock.go` `Stock` | A fresh second source differs beyond tolerance | unplanned | page | Compare the sources; check splits, symbol mapping, decimals |
| `invalid_primary_price` | `gates/stock.go` `Stock` | Primary not a positive finite price | unplanned | page | As `zero_mid` |
| `zero_price` | `pushv2/run.go` `Runner.decide` | Price × multiplier rounds to zero | unplanned | alert | Check decimals and multiplier |
| `guard_skip` | `pushv2/run.go` `Runner.decide` | Off-chain breaker or cumulative cap would reject | unplanned | alert; pages on second run | Confirm the move is real; Oracle Safe `adminSetPrice` for a real gap |
| `batch_revert` | `pushv2/run.go` `Runner.submit` | The chain rejected the name in a batch; retried without it | unplanned | page | As `guard_skip`; investigate why the preflight passed it |
| `chunk_failed` | `pushv2/run.go` `Runner.submit` (skip entry; the log line is "push chunk failed" with the failure kind) | The name's chunk failed to land | unplanned | page (chunk line) | As the run failure kind |
| `consecutive_skips/<code>` | `pushv2/run.go` `Runner.logSkip` | Unplanned skip on the second consecutive run | — | page | Act on the underlying code |
| `issuer_read_failed` | `reality/issuer.go` `realityRun.Gate`; `xstocks/issuer.go` `xstocksRun.Gate` | The issuer's on-chain read for this name failed | unplanned | page | Check the token (upgrade? revert?) and the RPC |
| `issuer_paused` | `gates/codes.go` (constant) | Token (or wrapper) paused by the issuer | unplanned | alert; pages on second run | Check the issuer's notice; app and SDK windows (D8) |
| `split_pending` | `gates/codes.go` (constant) | Split due or pending; held | planned | log | None; check the calendar entry exists |
| `unexplained_multiplier_change` | `gates/codes.go` (constant) | Multiplier step not explained by one action and one unused calendar entry | unplanned | page | Investigate; if legitimate, add a reviewed `approval` (section 5) |
| `corporate_action_calendar_unavailable` | `gates/codes.go` (constant) | Calendar unreadable while a step needs it | unplanned | alert; pages on second run | Fix the calendar store |

### 3.3 Reality (`pkg/issuers/reality`)

| Code | Where | Meaning | Planned | Severity | Operator action |
| --- | --- | --- | --- | --- | --- |
| `split_regime_pending` | `gate.go` `Gate` | Split executed and explained; equity still pre-split | planned | log; page once held past ex-date 09:30 NY + 2 h | Check the equity source switched; check Reality's execution |
| `split_not_executed` | `gate.go` `Gate` | Past effective + 4 h, unexecuted, equity already post-split | unplanned | page | Ask Reality; name stays stale until executed |
| `registry_action_unexecuted` | `gate.go` `Gate`; logged in `issuer.go` `realityRun.Gate` | Action past effective + 4 h, unexecuted; name still priced | non-blocking | page once | Ask Reality whether it will execute or cancel |
| `registry_duplicate_open` | `gate.go` `DuplicateOpen`; logged in `issuer.go` `realityRun.Gate` | Open action repeats an executed ratio on the same token (RE-14, RE-19) | non-blocking | page once | Ask Reality to cancel; consider an LTV or cap freeze on the name |
| `registry_actions_net_zero` | `gate.go` `Gate` | Executions since the last push net to no change (rCRWD-style early execution and reversal) | non-blocking | log (recommend alert) | Review the record |
| `registry_action_executed_early` | `gate.go` `Gate`; notice `watcher.go` `Book.Apply`, `issuer.go` `realityRun.notice` | Executed before its effective time | non-blocking | page once | Expect `split_regime_pending`; check equity |
| `registry_action_executed_twice` | `watcher.go` `Book.Apply` | A second execution of one id seen | non-blocking | page | Investigate with Reality |
| `registry_action_executed_unseen` | `watcher.go` `Book.Apply` | Execution of an id never seen created (scan gap) | non-blocking | alert | Check scan coverage (K-36) |
| `reality_control_changed` | `watcher.go` `Book.Apply`; `issuer.go` `realityRun.notice` | Trip recorded: beacon `Upgraded` or registry replaced | — | page | Review the new code or registry; clear the trip with the tool |
| `reality_beacon_changed` | `gate.go` `Gate`; `issuer.go` `Issuer.Prepare` | Beacon implementation differs from reviewed, or a beacon trip is active; all Reality names halt | unplanned | page | Review the upgrade (RE-7); update the reviewed implementation; clear |
| `reality_registry_replaced` | `gate.go` `Gate` | Token's registry differs from configured, or a token trip is active | unplanned | page | As above |
| `reality_rebase_index_set` | `gate.go` `Gate` | `rebaseIndex` ≠ 1e18: balances no longer static (RE-3) | unplanned | page | Treat as a balance-changing event; freeze the escrow |
| `reality_not_erc8056` | `gate.go` `Gate` | ERC-8056 interface lost | unplanned | page | As above |
| `reality_registry_incomplete` | `gate.go` `Gate`; `issuer.go` `Issuer.Prepare` | Scan behind head or failed; all Reality names held | unplanned | alert; pages on second run | Check the log RPC; raise the scan limits |
| `reality_registry_initialised` | `watcher.go` `Book.Apply`; `issuer.go` `realityRun.notice` (logged without `error_kind`) | New rToken created with its first registry | — | log | None |
| `reality_delisted` | `gate.go` `Gate`; notice `watcher.go` `Book.Apply` | `isDelisted()` true; name not priced | unplanned | page, every run | Oracle Safe pauses the asset; wind down (`Operations.md`) |
| `reality_relisted` | `gate.go` `Gate`; notice `watcher.go` `Book.Apply` | Delisted earlier, now relisted; held | unplanned | page, every run | Review with Reality; clear `delisted` with the tool |
| `reality_execution_window_changed` | `watcher.go` `Book.Apply` | `ExpirationDurationUpdated` on the registry | — | page | Re-check open actions and K-27's window |
| `reality_state_corrupt` | `issuer.go` `Issuer.Prepare` | Reality book unreadable; rescanning, names held | — | page | Restore from backup (K-53) |
| `dividend_exceeds_breaker` | `gate.go` `RealityDividendWarnings`; `issuer.go` `realityRun.Gate` | Calendar dividend drop larger than the breaker | — | alert, every run (should be once, K-37) | Prepare `adminSetPrice` for the ex-date |
| (no code) "dividend check: calendar unavailable" | `issuer.go` `realityRun.Gate` | Calendar unreadable for the dividend check | — | alert | Fix the calendar store |
| (proposed) `registry_action_updated` | — | An action's ratio, date or status changed in place (K-29) | non-blocking | page | Review the change |

### 3.4 xStocks (parked; `pkg/issuers/xstocks`)

| Code | Where | Meaning | Planned | Severity | Operator action |
| --- | --- | --- | --- | --- | --- |
| `issuer_api_unavailable` | `gate.go` `Multiplier` | Backed's API down for a name that needs it (pending, changed or no reference) | unplanned | alert; pages on second run | Check Backed's API |
| `wrapper_token_mismatch` | `gate.go` `Multiplier` | Wrapper rate ≠ token multiplier | unplanned | page | Investigate the wrapper |
| `issuer_api_mismatch` | `gate.go` `Multiplier` | On-chain multiplier ≠ API | unplanned | page | Ask Backed |
| `schedule_not_in_api` | `gate.go` `Multiplier` | On-chain schedule missing or different in the API | unplanned | page | Ask Backed |
| `multiplier_activation_imminent` | `gate.go` `Multiplier` | Activation within 5 min of the read block | planned | log | None |
| `administrative_multiplier_scheduled` | `gate.go` `Multiplier` | Pending schedule with reason `Administrative` | non-blocking | page | Review before activation; the change will be rejected |
| `issuer_wind_down_signal` | `gate.go` `Multiplier`; `issuer.go` `xstocksRun.Notices` | `Issuance` missing or trading halted in Backed's API | non-blocking | page | `MS_OPS` wind-down decision (KEEP-20) |
| `issuer_status_unavailable` | `issuer.go` `Issuer.Prepare` | Backed's status catalogue unavailable | — | alert | Watch |
| `split_pending`, `unexplained_multiplier_change`, `corporate_action_calendar_unavailable`, `issuer_paused`, `issuer_read_failed`, `multiplier_bootstrapped` | shared, as above | As in 3.2 | as 3.2 | as 3.2 | as 3.2 |

## 4. Configuration

"Status" says whether the reference value is a **placeholder** (must be set before launch), **calibrated** (backed by data), or **fixed** (structural, change only with code review). Risk-facing values are owned by `Parameters.md`; this table states the method and a recommended starting point.

### 4.1 Environment parameters (`pkg/config/config.go`), v2

| Variable | Default | Status | Production recommendation | Owner |
| --- | --- | --- | --- | --- |
| `POPPIE_ENV` | `dev` | fixed | `prod`; refuses emulator wiring, unauthenticated KMS and `POPPIE_DEV_*` | this doc |
| `POPPIE_CHAIN` | — | fixed | `arbitrum` (a `prod` target must be added, section 1) | this doc |
| `POPPIE_MANIFEST` | — | fixed | Path to the reviewed deployment manifest; the oracle address and listed names come from it (K-74, K-75) | `Operations.md` |
| `POPPIE_ORACLE_ADDRESS` | — | fixed | Leave unset when `POPPIE_MANIFEST` is set; a value that differs from the manifest stops start-up (K-74) | `Operations.md` |
| `POPPIE_FEED_FRESHNESS` | 10m | placeholder | Data Streams report age. Keep 10 min unless report cadence data says less | `Parameters.md` |
| `POPPIE_MID_STALENESS_REG` / `_EXT` / `_ON` | 5m / 15m / 15m | placeholder | Set from the one-week instance C watch (POP-108) and the mid-update distribution per liquidity band | `Parameters.md` |
| `POPPIE_MAX_SPREAD_REG` / `_EXT` / `_ON` | 0.01 / 0.03 / 0.05 | placeholder | 95th–99th percentile of observed spread per session and band, below the stock-gate tolerance | `Parameters.md` |
| `POPPIE_REGULAR_OPEN_GRACE` | 10m | placeholder | Measure the regular feed's first mid update after 09:30 ET; keep under 15 min | `Parameters.md` |
| `POPPIE_KMS_KEY_NAME` | — | fixed | Full key version name of the dedicated keeper key | `Operations.md` |
| `POPPIE_KMS_ENDPOINT` | — | fixed | Empty in production (emulator only) | this doc |
| `POPPIE_KMS_SIGN_TIMEOUT` | 15s | calibrated (KEEP-9) | 15 s | this doc |
| `POPPIE_GCP_PROJECT` | — | fixed | Secret Manager project | `Operations.md` |
| `POPPIE_OPS_BUCKET` | — | fixed | Required: latch, lock and (recommended) keeper state, with object versioning | this doc |
| `POPPIE_HALT_DIR` | — | dev only | Empty in production | this doc |
| `POPPIE_HALT_FAILURE_STREAK` | 3 | calibrated (BSC practice) | 3 (90 min of failures at a 30-min cadence) | this doc |
| `POPPIE_RUN_TIMEOUT` | 110s | placeholder | Under the cadence and the lock TTL; measure p99 run time at the launch list size and set to about 2× | this doc |
| `POPPIE_CHAINLINK_BASE_URL` | `https://api.dataengine.chain.link` | fixed | Default (unset in production) | — |
| `POPPIE_CHAINLINK_USER_SECRET`, `_PASSWORD_SECRET`, `_APIKEY_SECRET` | — | fixed | Secret names for a keeper-only Data Streams key (K-8) | `Operations.md` |
| `POPPIE_ALPHAVANTAGE_API_KEY_SECRET`, `POPPIE_POLYGON_API_KEY_SECRET` | — | fixed | At least one required (K-15); two recommended | section 6 |
| `POPPIE_ALPHAVANTAGE_URL`, `POPPIE_POLYGON_URL` | vendor defaults | test only | Unset in production (fakes and the echo only) | — |
| `POPPIE_STATE_PATH` | `<HALT_DIR>/state-<chain>.json` | test only | Replace with the durable store (K-51) | this doc |
| `POPPIE_CORP_ACTIONS_FILE` | — (required) | test only | Replace with the versioned calendar store (section 5) | this doc |
| `POPPIE_SEQUENCER_GRACE` | 20m | placeholder | 20–30 min: long enough for users to repay or add collateral, short against staleness | `Parameters.md` |
| `POPPIE_FETCH_CONCURRENCY` | 8 | calibrated (KEEP-16) | 8; raise only within the Data Streams rate limit | this doc |
| `POPPIE_SKIP_PAGE_STREAK` | 2 | calibrated (design) | 2 (about 30 min) | this doc |
| `POPPIE_REALITY_SCAN_CHUNK` | 0 (= 10,000 blocks) | placeholder | As wide as the paid log RPC allows (K-36, K-72) | this doc |
| `POPPIE_REALITY_SCAN_MAX_BLOCKS` | 0 (= 2,000,000) | placeholder | High enough to bootstrap 125 days in one run, or bootstrap offline (K-36) | this doc |
| `POPPIE_LOG_LEVEL` | info | fixed | info | — |
| `POPPIE_DEV_REALITY_ASSETS`, `POPPIE_DEV_REALITY_START_BLOCK` | — | dev only | Refused outside `dev` | — |

**Secrets, not env:** the RPC URL list is the secret `poppie-rpc-url-arbitrum` (comma- or newline-separated; K-71).

**BSC-only or v1-only (not read by `pkg/pushv2`; leave unset):** `POPPIE_PUSH_MAX_ATTEMPTS`, `POPPIE_RETRY_BASE_DELAY` (v1 retry layer), `POPPIE_HERMES_URL`, `POPPIE_HERMES_API_KEY_SECRET`, `POPPIE_SESSIONS`, `POPPIE_ONDO_API_URL`, `POPPIE_ONDO_API_KEY_SECRET`, `POPPIE_SANITY_THRESHOLD_PCT`, `POPPIE_STALE_WARN_FRACTION`, `POPPIE_BREAKER_WARN_FRACTION` (v1 monitor), `POPPIE_XSTOCKS_API_URL` and `POPPIE_XSTOCKS_NETWORK` (parked xStocks module), `POPPIE_AUTHORITY_KMS_KEY_NAME` and `POPPIE_AUTHORITY_ALG` (post-quantum authority signer, not wired into push; POP-110).

### 4.2 Compiled-in knobs

| Knob | Where | Value | Status | Recommendation |
| --- | --- | --- | --- | --- |
| Stock-gate tolerance, regular / extended | `gates/stock.go` `DefaultStockConfig` | 2% / 3% | placeholder | Calibrate (K-20); extended by liquidity band; move to reviewed config. `Parameters.md` |
| Second-source max quote age, regular / extended | `gates/stock.go` `DefaultStockConfig` | 5 min / 15 min | placeholder | Set from vendor latency; regular ≤ 5 min. `Parameters.md` |
| Overnight session entry | `gates/stock.go` `DefaultStockConfig` | absent | fixed until a vendor covers overnight | Add with a covering vendor only (K-19) |
| `RealityConfig.Lookahead` | `reality/gate.go` `DefaultRealityConfig` | 0 | calibrated (KEEP-24) | 0: hold from the effective time |
| `RealityConfig.DividendLookahead` | same | 24 h | placeholder | ≥ 24 h, so the warning lands before the ex-date session; 72 h gives the Oracle Safe time |
| `RealityConfig.PendingGrace` | same | 4 h | calibrated (RE-13: executions 1.5–3.5 h after effective) | 4 h |
| `RealityConfig.RegimeGrace` | same | 2 h after ex-date 09:30 NY | placeholder | 2 h |
| `RealityConfig.RatioTolerance` | same | 0.001 | calibrated (registry ratios are exact bps) | 0.001 |
| `RealityConfig.CalendarWindow` | same | 4 days | calibrated (RE-2: created about 3 days ahead) | 4 days |
| `RealityConfig.ExecutionWindow` | same | 120 days | fixed by Reality's registry (RE-20) | Track `ExpirationDurationUpdated`; update on change |
| `ScanConfig.InitialLookback` | `reality/watcher.go` `DefaultScanConfig` | 125 days | fixed (window + margin) | Keep; or set `StartBlock` to the registry's deployment block |
| `ScanConfig.MaxBlocksPerRun` | same | 2,000,000 | placeholder | See K-36 |
| `LogScanner.Chunk` | `watcher.go` `LogScanner.Scan` | 10,000 | placeholder | See K-72 |
| `Issuer.PruneAfter` | `reality/issuer.go` `Issuer.Prepare` | 125 days | fixed | Keep > `ExecutionWindow` |
| `Reader.MaxCalls` | `reality/reader.go` `NewReader` | 400 calls per multicall | calibrated | Keep; 6 calls per token |
| `ArbitrumDeployment` (registry, beacon, reviewed implementation) | `reality/module.go` (variable) | `0xd01f…40F1`, `0x9a57…4948`, `0x752C…C764` | fixed | Re-review on every beacon upgrade notice from Reality (about a month ahead, RE-19) |
| Reality asset list | `reality/arbitrum_gen.go` (generated) | 83 names (generator, coverage only) | placeholder | The launch list from the manifest (K-74), each name with its feed IDs |
| xStocks `MultiplierConfig` | `xstocks/gate.go` `DefaultMultiplierConfig` | API tol 1e-9; activation guard 5 min; ratio tol 0.001; unquantified step 5%; lookback 7 days | parked | Revisit when xStocks is listed |
| `ChainID`, `EIP1559` | `chains/arbitrum.go` `init` | 42161, true | fixed | — |
| `MulticallAddress` | same | Multicall3 | fixed | — |
| `Issuers` | same | `["reality"]` | fixed (D10) | — |
| `GasBufferBps` / `GasLimitBufferBps` | same | 20% / 50% | calibrated (fork runs) | Keep |
| `ConfirmTimeout` | same | 30 s | placeholder | Measure receipt time on the chosen RPCs |
| `KeeperBalanceWarnWei` / `KeeperBalanceMinWei` | same | 0.02 / 0.005 ETH | placeholder | Rule and values: `Parameters.md`, section 6 |
| `SequencerUptimeFeed` | same | `0xFdB6…697D` | fixed | — |
| `MaxPushBatch` | same | 100 | calibrated (A7, KEEP-16) | 100 |
| Run lock TTL | `runlock/runlock.go` `New` | run timeout + 30 s | fixed | — |
| Oracle `maxPriceAge`, breaker, cumulative cap, anchor window | on-chain | 1 h; per band | — | `Parameters.md`; the keeper reads them, never sets them |

## 5. Corporate-action calendar

### Schema

A JSON array of events (`pkg/corpactions/corpactions.go`, type `Event`, `Event.UnmarshalJSON`):

| Field | Type | Meaning |
| --- | --- | --- |
| `ticker` | string | Underlying equity ticker (case-insensitive) |
| `type` | `split`, `reverse_split`, `dividend`, `spin_off`, `approval` | Event type |
| `ex_date` | `YYYY-MM-DD` or RFC 3339 | Ex-date (a bare date is read as UTC midnight) or an exact time. A production calendar loader must reject a bad entry without failing every name |
| `ratio` | number | Expected multiplier ratio new/old: > 1 for a split, < 1 for a reverse split; for xStocks dividends, 1 + dividend/price **net of withholding**. Required for `split`, `reverse_split`, `approval`; optional for `dividend` and `spin_off` |
| `amount` | number | Cash dividend per share in USD (optional); Reality uses it for the breaker warning |
| `note` | string | Free text: source, reviewer, ticket |

### Semantics

- **Reality:** a multiplier step needs one executed registry action **and** one unused `split`, `reverse_split` or `approval` entry with the same ratio (0.1%) within 4 days of the action's effective time. The entry is then marked used and explains no other step. Dividends never explain a step; they only feed the breaker warning (K-37).
- **xStocks (parked):** a step must match any entry in the window from 7 days before the last push to 24 h after the read block; a dividend or spin-off without a ratio explains a rise of up to 5%. Entries are not marked used.
- **`approval` (KEEP-11):** a manual approval of one specific multiplier change, with its exact ratio. Use it when an issuer's change is legitimate but no market corporate action explains it, for example HONx's reset to a value 2.44% below the last accepted multiplier, or a Reality correction agreed with Reality. It is the only manual override of the multiplier gate, so it needs the strongest review.

### Operations

- **Who enters:** the risk operations owner (`Operations.md`), from market data and the issuer's notices. **Review:** a second person checks every entry against a primary source (exchange or company announcement) and, for Reality, the registry action (ratio, effective time). Approvals need sign-off by an `MS_OPS` signer.
- **Deadline:** an entry must exist before the step it explains. For Reality, actions are usually created about 3 days ahead (RE-2) and executed 1.5–3.5 h after a 07:00 UTC effective time (RE-13), so enter the split as soon as the registry action appears, and at the latest by 06:00 UTC on the effective date. A late entry is safe (the name holds and pages, it never misprices) but leaves it stale. For xStocks dividends, Backed activates overnight (01:30 UTC for AAPLx), so entries must exist before the overnight session (KEEP-19).
- **Source of entries for Reality at launch:** a reviewed manual calendar is enough. Splits on about 80 names are a handful a month (14 Rebase actions across all 3,338 tokens from 2026-11-05 to 12-01, RE-13), and the registry gives about 3 days' notice with the ratio on-chain. A tool should draft entries from new `ActionUpdated` events for listed names; a person confirms each against market data. Never accept an entry from the registry alone: the registry is the thing being checked.
- **Store:** versioned (object versioning or a git repository with protected review), loaded once per run as a snapshot, validated on load (types, required ratios, timestamps), with every change logged. The reference re-reads the file on every lookup (`corpactions.go` `File.Events`), so an edit mid-run can give two names different views.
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
| Report signatures | K-14 | Not verified | POP-119 |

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
| Alpha Vantage (premium) | `REALTIME_BULK_QUOTES`, up to 100 symbols per call, fields `close`, `extended_hours_quote`, `timestamp` (US Eastern); covers 04:00–20:00 ET. Reference client implemented (`pkg/quotes`). Whether BSC's key returns live data is unconfirmed (KEEP-3) | Real-time entitlement on the plan; ETF and ADR coverage of the list; rate limit; licence |
| Polygon / Massive | Stock snapshot with last trade and SIP timestamp. Reference client fetches one ticker per call, 8 at a time; the multi-ticker snapshot endpoint would cut that to one call | Real-time tier and its licence; overnight coverage; last-trade vs mid: on thin names a last trade can lag the Data Streams mid, so tolerances must allow for it |
| Pyth (Hermes) | Independent publishers; 771 of the USD xStocks names (KEEP-4); Hermes now needs an API key | Coverage of the Reality list; overnight sessions; licence |
| Reality's market price endpoint | Published (`/info/ref/markets/latest_price`, RE-21) | Not independent of the issuer; at most a tertiary sanity check, never the D11 source |
| Chainlink Candlestick API | Same vendor as the primary | Not independent: do not use as the second source |

**Recommendation:** contract two of Alpha Vantage premium, Polygon/Massive and Pyth, after a two-week shadow on the full list (coverage, latency, agreement with Data Streams), and calibrate K-20 from that shadow (POP-119, POP-118).

### Corporate-action vendor

Needs: splits and reverse splits with ratios and ex-dates (and announcement dates, for lead time); cash dividends with amount per share and ex-date; for xStocks later, reinvestment ratios net of withholding; spin-offs. Coverage of every listed name including ETFs and ADRs. Candidates: Polygon/Massive (`/v3/reference/splits`, `/v3/reference/dividends`) and Alpha Vantage (`SPLITS`, `DIVIDENDS`), both untested without keys (KEEP-14). At Reality launch the split side can stay manual (section 5); the dividend amounts for K-37 are where a vendor pays off first.

### Test environment limits

- The second source on instance C is vendor-emu's echo of the primary: the D11 gate checks nothing there (`../evidence/TestInstanceC.md`).
- Data Streams dev keys with partial entitlement (POP-106).
- One public RPC; no paid log RPC, so a fresh Reality book bootstraps slowly.
- Keeper state on a Fly volume; one manual calendar file.
- These are test limits, not production designs.

## 7. Recommendations for the production build

Each item is a Recommended decision for the receiving team; the requirement it rests on is cited. Items that depend on a third party or a later decision point to their Linear ticket.

| Topic | Recommended | Ticket |
| --- | --- | --- |
| Build | Extend oracleSystem `v2` into the production service: the gates, issuer modules and fork scenarios exist. Close the gaps in section 1 first | POP-119 |
| Process model | One long-running service that owns the nonce and serves both the 30-minute schedule and the D21 request queue (K-61) | POP-119 |
| Overnight | Accept stale names overnight at launch (D11). Add an overnight session only with a vendor that covers it (K-19) | POP-119 |
| Weekends | No Chainlink 24/7 streams at launch: without a weekend second source D11 still blocks | POP-106 |
| Second sources | Two contracted vendors (K-22) | POP-119 |
| Tolerances and Data Streams limits | From a two-week shadow of the contracted vendors; extended-hours tolerances per liquidity band; recorded in `Parameters.md` (K-20) | POP-118 |
| Cadence | 30 minutes with `maxPriceAge` 1 h. If `maxPriceAge` is shortened, shorten the cadence to keep two runs per `maxPriceAge`. Gas is negligible (KEEP-16) | — |
| Sequencer grace | 20–30 minutes, logged at Warn (K-47) | POP-118 |
| After a D21 pause | Hold the asset until a person clears it (K-64) | — |
| State loss | Refuse to price until an operator restores or acknowledges (K-53) | — |
| Reorgs in the Reality scan | Re-scan back to the `safe` block each run, keyed by block hash (K-35) | POP-99 |
| Data Streams signatures | Verify if Chainlink offers a practical method; record the method (K-14) | POP-119 |
| Page repetition | One page per incident plus a daily reminder (K-69) | — |
| `registry_action_updated` | Implement before launch (K-29) | POP-99 |
| Calendar | Two-person review; approvals signed off by an `MS_OPS` signer; versioned store loaded once per run (section 5) | — |
| Standby keeper | A second key in the same key ring with the same IAM, never running until `setKeeper` lands (K-59B) | POP-119 |
| Asset list | The reviewed deployment manifest, with drift checked each run (K-74, K-75) | — |
| Issuer pause schedules | Not needed for Reality (it pauses issuance only, RE-8); required before listing an issuer whose published windows exceed one run | POP-72 |
| Reality on Ethereum | Out of scope at launch; a deployment entry before any Ethereum rToken (K-40) | POP-99 |
| Reality RFQ limits and ticker status | Read hourly in the monitor, never in the keeper; never gate pricing on them (`Monitor.md`, M-101 to M-104) | — |
