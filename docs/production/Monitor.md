# Monitor: specification, alert catalogue and the D21 automated freeze (Arbitrum v2)

This document specifies what the production monitor must watch, how it classifies and delivers what it sees, and how its freeze service tightens the market with no human step (D21). With no timelocks and no P3–P5 at launch (D12, D13, D19), these alerts and the freeze are the main defence against a compromised Oracle Safe, `MS_OPS` or keeper key. Thresholds come from `Parameters.md`; responses are the runbooks R1–R22 in `Operations.md`, section 7; keeper behaviour and its codes are in `Keeper.md`. The rationale is `../design/Design.md` ("Risk metrics", "Pauses", "If an address is compromised", D12–D15, D21) and `../design/P1-HubGuard.md`.

**Status:** guideline for the production build, with a built reference. The monitor and the freeze service are built as a reference and run on instance C: oracleSystem branch `v3` (github.com/jbarber13/poppieKeeper), `cmd/monitor`, `internal/monitor` (watcher, catalogue, state diff, router, cursor store) and `internal/freeze` (section 5.12). Results: `../arbitrumTest/Monitor.md`. It is not the production build: section 8.1 lists what the receiving team still builds (POP-119; the reference is POP-114). The keeper is unchanged (`internal/keeper`, `internal/alert`, `internal/decide`; its log codes are `Keeper.md`, section 3) and the F1 asset freeze stays in the keeper, in-process (section 5.5); the on-chain behaviour the freeze relies on is fork-verified (section 5.6). Test fixtures are in `../evidence/data/tenderly/alert-fixtures.json` (18 staged events, `script/arbitrum/tenderly-alert-fixtures.py`). The v1 BSC monitor and its alert relay were removed from oracleSystem in v3 (commit `8149ac4`; they remain in its git history) and section 7 is written against them. Drift between the manifest and the chain is checked by `script-lending/CheckConfig.s.sol` and this monitor (M-17), not by the keeper (`Keeper.md`, K-75).

## 1. Scope and posture

- **In scope:** Arbitrum One; one oracle and adapter, the EulerRouter, one USDC hub (Reality, D20) with P1 as its hook, the Reality escrows, `GovernorAccessControlEmergency`, `CapRiskSteward`, the Oracle Safe, `MS_OPS`, the Reserve Safe and the Emergency Safe, Reality's contracts and public API, the keeper's logs and the GCP projects holding the service keys.
- **Every rule below takes a hub list,** not one hard-coded hub (`../design/Design.md`, "Hubs"). Launch runs it with one entry.
- **Posture:** the monitor reads and alerts. Its freeze service writes only tighten-only calls, under D21 (section 5). Everything else on-chain is done by people, through the runbooks.
- **Requirement language:** "must" is required for launch; "should" is recommended. Each carries its reason. Values that depend on a third party name their Linear ticket.
- **Alert IDs:** `M-1` to `M-124` in section 4, grouped by source with gaps for additions. `Operations.md` refers to triggers as `M-x (description)`; map them by the description column.

## 2. Architecture

### 2.1 Components

The monitor must run as a separate service from the keeper, in its own service account (ideally its own GCP project), with no access to the keeper key. Reasons: a keeper compromise or crash must not blind the monitor; the monitor must keep watching while the keeper is halted; and the keeper key has exactly one nonce writer (D14), which the monitor must not become.

| Component | Job | Cadence | Writes on-chain |
| --- | --- | --- | --- |
| **Security watcher** | Decodes every event from the watched contracts; matches it against registered intents and the expected state; raises alerts and D21 triggers | Every block (section 2.3) | No |
| **Freeze service** | Executes D21 actions: P1 guardian pause and renewals, hub borrow-cap freeze, emergency-pause requests to the keeper service | On trigger; renewal timer | Yes: tighten only (section 5) |
| **Risk runner** | R1–R10, positions, staleness, exit route, payout float, full expected-state diff | Every 5 min, and after each keeper push | No |
| **Alert router** | Severity, dedup, delivery to the paging tool and the chat channel | Continuous | No |
| **Intent registry** | Stores intents registered by ops before a Safe transaction is signed (section 5.3) | — | No |

Reference (section 5.12): the watcher, freeze service, alert router and cursor store are built in `cmd/monitor`, one process with no keeper key (it refuses to start with one). The risk runner and the intent registry are not built (section 8.1).

The watcher and the freeze service should be small and separately reviewed: they are on the security path. The risk runner can share code with the keeper's readers (`internal/issuer`, `internal/reality` in the reference) but not its process.

**Redundancy.** Run two freeze-service instances on different infrastructure and RPC providers, each with **its own** guardian key and its own `CAPS_EMERGENCY_ROLE` key (both roles allow several holders). Reasons: two instances on one key would race the nonce; with separate keys both can act, and a second pause is harmless (P1 `pause` only extends and does not revert when it doesn't extend, `HubGuardianPause.sol:22-31`). `Operations.md`, section 2.1, uses this layout.

### 2.2 Data sources

| Source | What | Notes |
| --- | --- | --- |
| Event logs | Every contract in Appendix A, plus the Safes and Reality's token, beacon and registry | Read from every endpoint as a union (alerting fails open), accepted only from endpoints that hold the range end at the quorum hash. Quorum reads return at a strict majority with a per-endpoint deadline (5 s); a disagreement on state reads is itself an alert (M-86) |
| State reads (multicall) | Oracle `getAssetConfig`, `admin`, `pendingAdmin`, `keeper`, `maxPriceAge`, `anchorWindow`; adapter `getBaseInfo`, `admin`; router `getConfiguredOracle`, `resolvedVaults`, `governor`; hub and escrow `hookConfig`, `caps`, `LTVList`, `LTVFull`, `interestFee`, `interestRateModel`, `configFlags`, `feeReceiver`, `maxLiquidationDiscount`, `governorAdmin`, `totalBorrows`, `cash`, `totalAssets`; P1 `cfg(hub)`, `debtCap`, `hasRole`; governor `hasRole`; Safe `getOwners`, `getThreshold`, modules, guard; Reality `isDelisted`, `uiMultiplier`, `rebaseIndex`, `actionOracle`, beacon `implementation`, registry window | Use Multicall3 and direct reads. **Never `VaultLens.getVaultInfoFull`**: at 500 collaterals it costs about 51M gas, above many nodes' `eth_call` cap (B9; `../design/Design.md`, "Hubs") |
| Per-account reads | `evc.getCollaterals`, `evc.getAccountOwner`, escrow `balanceOf` and `convertToAssets`, hub `debtOf`, `accountLiquidity(account, true)` | Accounts are indexed from hub `Borrow`, `Repay` and `Liquidate` events. Compute health off-chain from balances and the oracle's stored `lastPrice` too, because `accountLiquidity` reverts when a collateral price is stale or paused, which would blind the monitor exactly when it matters |
| Keeper logs | Structured logs (`code`, `skip_streak`, `asset`) | Codes catalogued in `Keeper.md`; section 4.2 lists the page-level ones |
| Keeper market reference | Per name: primary (Data Streams) × on-chain multiplier, accepted only where a fresh second source agrees within the stock-gate tolerance | Needed by D21 (section 5.4). The freeze service should compute it with the keeper's gate library from the same vendors, and compare with the keeper's last published value. Reason: no runtime dependency on the keeper process |
| Reality public API | `GET api.realityfinance.xyz/api/v1/rwa/assets/limits?type=RFQ`, `/assets/tickers` | No key today (RE-19). Hourly. A failure is "unknown", never "inactive" |
| Safe transaction service | Pending Oracle Safe and `MS_OPS` transactions and their confirmations | Early warning only (M-79): it can show a transaction before it executes |
| GCP audit logs | KMS, IAM, Cloud Run, service-account events for the keeper, freeze and steward keys | New policies for the production GCP project; the v1 log-based policies were removed from oracleSystem in v3 (git history) |
| External feeds | Chainlink L2 sequencer uptime feed `0xFdB6…697D` (reference: profile `sequencer_feed`, `internal/profile/profiles/arbitrum-c.json`); Chainlink USDC/USD on Arbitrum (address: POP-119); USDC `balanceOf(0x0c4d7e3b3e85a27fb8d0397ff3be3041f706431e)` (Reality RFQ payout EOA, RE-20) | |

**Free-tier RPC on instance C.** The log scan uses Alchemy free (10-block range limit) and arb1 as log endpoints. publicnode refuses the 182-address filter (maximum 10 addresses), so it is a read-quorum endpoint only. A paid log RPC that accepts the full filter stays in POP-119.

### 2.3 Cadence

| Class | Cadence | Why |
| --- | --- | --- |
| Security events (sections 4.1, 4.3–4.9) | Every block: `eth_getLogs` polling every 1 s from the cursor on every endpoint (a log subscription may be added), deduplicated by (tx hash, log index) | D21 must act in seconds; Arbitrum makes about four blocks a second |
| Cursor | Persist the last fully scanned block (compare-and-swap state). **On restart, resume from the cursor. With no cursor the monitor refuses to start** until an operator runs `monitor state init --from-deploy` or `--from-head --ack-bootstrap`, each with `--operator` and `--reason`. No fixed lookback | The v1 monitor fell back to a fixed lookback when its cursor was unreadable, which can silently skip events (removed from oracleSystem in v3). The v3 keeper's follower keeps a block-hash cursor in its state and does not price without state (`Keeper.md`, K-53) |
| Reorgs | Own pin depth `pin_depth` (default 2; the keeper's is 20). Act on first sight (freeze actions are tighten-only and idempotent); a reorg deeper than the pin is rewound and rescanned | Waiting for finality costs minutes; a reorged trigger only causes a false positive. A 20-block pin failed the detect budget in the first measured run (`../arbitrumTest/Monitor.md`) |
| Full expected-state diff | Every 10 min, and after every event that touches the state | Catches anything a missed log hides |
| Risk metrics and positions | Every 5 min and after each `PricesRefreshed` | Matches the keeper's 30-minute push cadence with margin |
| Reality API | Hourly (Reality's recommendation) | |
| Safe transaction service | Every minute | |
| Heartbeat | Each component every minute to an independent dead-man service | A silent monitor is no monitor (M-88) |

### 2.4 Expected state

The monitor diffs the chain against two reviewed files kept in the same repository:

- **The deployment manifest** `deployments/arbitrum-prod.json` (`Operations.md`, section 3.2). It holds the contract addresses; the `roles` block (oracle admin and keeper, adapter admin, router governor, vault governor, the interest and origination fee receivers, and the P1 `DEFAULT_ADMIN_ROLE`, `GUARDIAN_ROLE` and `DENYLISTER_ROLE` holders); the oracle's `maxPriceAge` and `anchorWindow`; the IRM and P1 immutables; the bands (LTVs, breaker, cumulative cap); per hub the hook ops, escrow hook, caps, interest fee, liquidation discount, cool-off, fee receiver, P1 `setHub` values and default band; and per collateral the token, feeds, escrow, band, seeded flag and cap. `script-lending/CheckConfig.s.sol` diffs it against the chain; the manifest is its input, not its output.
- **A monitor configuration file** for what the manifest does not hold: governor emergency-role holders and the cap steward; Safe owners, thresholds, modules and guards; the freeze keys (`guardian_keys` and cap keys) and the standby keeper key (the reference reads standby keepers from the keeper profile's `standby_keepers` instead, section 5.12); `CFG_DONT_SOCIALIZE_DEBT` and P1 `debtCap` (0); per-name policy ceilings (band LTV ceiling, exit-depth cap); and Reality's beacon implementation, the registry per listed token and the execution window (1 day before, 120 days after).

Rules:

1. **A planned change is made by updating the expected state first,** through a reviewed change, then registering the Safe transaction hash (section 5.3). The monitor then sees the event, finds the new expected value, and alerts instead of paging or freezing.
2. **Invariants hold whatever the files say:** every route to the Poppie adapter (or the fixed-rate oracle for USDC); no token as a resolved vault; P1 the hub's hook with repay (128) and liquidation (2048) never hooked; the hub's supply and borrow caps finite and each escrow's supply cap finite (raw 0 is unlimited; escrows have no IRM and cannot be borrowed, and C's live escrows have borrow cap raw 0, which is not a violation); escrow hooks `(0, 32)`; `pendingAdmin` zero outside a registered rotation. A violation pages, and for D21 control changes it freezes even if a file was edited.
3. **Who can edit the files** must be a different set of people from any one Safe's signers, with a second reviewer. Reason: a planned-change exemption must not be grantable by the same people who sign the change.

## 3. Severity and delivery

### 3.1 Severity levels

| Level | Meaning | Delivery | Response |
| --- | --- | --- | --- |
| **log** | Recorded with full context; no notification | Log store and dashboard | None |
| **alert** | Needs a person in business hours, or is context for a page | Chat channel and ticket; auto-resolves when the condition clears | `Operations.md` section 5.3 targets |
| **page** | Needs a person now, 24/7 | Paging tool with escalation, plus the chat channel | Acknowledge within 5 min (`Operations.md` section 5.3) |
| **auto-freeze** | A D21 trigger. The freeze service acts first, then pages with the action's result | As page, with the freeze transaction hashes | Runbook R3 |

Rules:

- **A page names the alert ID, the decoded call, the sender (Safe and signers where known), the expected value, the intent match result and the runbook.** The keeper's pages already carry the code, asset, address, reason, block and transaction hash (`internal/alert/alert.go` `Router.message`); keep that.
- **Dedup key** = (alert ID, contract, subject). Repeats of a condition fold into one incident. **Distinct security events are never rate-limited away.** The v1 GCP policies rate-limited to one notification per 5 minutes per policy; a second `AdminPriceForced` in that window must still page on its own. The v3 keeper dedupes by (code, subject) with a 24 h reminder, and D21 events are keyed by trigger transaction and log index, so two forced prices page separately (`internal/alert/alert.go` `Router.Route`; `internal/keeper/d21.go` `subject`).
- **Severity is a field, not the log level.** In the reference, any `ERROR` log becomes a notification (oracleSystem `docs/src/content/docs/alerting.md`), so the keeper's Error codes (for example `sequencer_gate`, logged every run during an outage) all page alike. Production should map each code to a level in one table (`Keeper.md`).
- **Thresholds** are in `Parameters.md` section 9, and R1–R10 targets in its section 2.

### 3.2 Delivery

- **Reference today (v3 keeper):** structured slog JSON on stdout for every alert; page-class alerts also go to a Discord webhook from the keeper itself, one grouped message per cycle, honouring Discord's `Retry-After` (`internal/alert/alert.go` `Router`, `Discord`). The v1 Cloud Logging policies and alert relay were removed in v3. That has no paging, no escalation and no acknowledgement; production paging is POP-119.
- **Production must have:** a paging tool with on-call schedules, escalation (primary, then secondary after 5 min, then incident lead after 10 min) and acknowledgement; the alert-versus-page split above; and a second delivery path for pages that does not depend on the GCP logging pipeline (the watcher calls the paging API directly as well as logging), so a logging outage cannot hide a security event.
- **Test the path end to end** at launch and monthly: a staged event on a fork reaches a phone (`Operations.md`, section 3.3, items 6 and 12).

### 3.3 Time to page and to freeze

- **`T_freeze`** (R8): `Parameters.md` section 2 recommends ≤ 5 min for automatic freezes and ≤ 30 min where a person must act. Recommended internal budget for the automatic path, from the triggering block: detect ≤ 5 s, decide ≤ 5 s, freeze transaction submitted ≤ 10 s, mined ≤ 30 s. So **p95 ≤ 60 s**, well inside 5 min. For the F1 fallback the decide budget is 35 s: it includes the designed 30 s wait for the keeper. Measure it per trigger (section 5.11); the reference logs the timing of every freeze action (section 5.12).
- **Time to page:** ≤ 30 s from the triggering block for every page-level event.

## 4. Alert catalogue

**How to read the tables.**

- **Signature / topic:** the event signature and the first 4 bytes of topic0 (full hashes in Appendix A, computed with `cast sig-event`; those seen in `alert-fixtures.json` match). For calls seen only as transactions, the 4-byte selector.
- **Severity:** log, alert, page or auto-freeze (section 3.1). "Planned" means the change matches the expected-state file and a registered Safe transaction hash (sections 2.4 and 5.3); planned changes alert instead of paging or freezing unless the row says otherwise.
- **Automated response:** **F1** is the D21 asset freeze (keeper `pauseAssets(asset)`); **F2** is the D21 control freeze (P1 guardian pause on every hub, plus a hub borrow-cap freeze where P1 is not the hook). Section 5 specifies both.
- **Runbook:** `Operations.md`, section 7.
- **Fixture:** the case in `alert-fixtures.json` that stages it, where one exists. Every row should get a fixture before launch (section 5.11).

### 4.1 Oracle (`PoppieEulerOracle`)

| ID | Event or condition | Signature / topic | Severity | Threshold | Automated response | Runbook |
| --- | --- | --- | --- | --- | --- | --- |
| M-1 | `AdminPriceForced` on an **unpaused** asset that matches no registered intent, **or** whose price deviates from the market reference by more than the stock-gate tolerance | `AdminPriceForced(address indexed asset, uint128 price)` `0x30757dc1`; call `adminSetPrice` `0x870cb18a` | auto-freeze | Any unmatched; deviation > tolerance for the session (`Parameters.md` section 6: 2% regular, 3% extended) | **F1** on that asset; F1 fallback (P1 pause on its hub) if F1 has not landed in 30 s (section 5.5) | R3, then R5 if real. Fixture `oracle.adminSetPrice` |
| M-2 | `AdminPriceForced` matching an intent and within tolerance (gap fix, seed, re-seed) | as M-1 | alert | — | None | R1, R2 |
| M-3 | `AdminPriceForced` on a **paused** asset (a re-seed; the price is not live) | as M-1 | alert if matched, page if not | — | None: the asset stays paused and the freeze hold stays (section 5.6) | R2, R3 |
| M-4 | `AssetThresholdsUpdated` that loosens: breaker or cumulative cap raised, or breaker set to 0 (disables it) | `AssetThresholdsUpdated(address indexed,uint16,uint16)` `0x5b89f63d`; `setAssetThresholds` `0x6cc4958c` | auto-freeze; alert if planned | Any increase | **F2** unless planned | R5; R19 explains why widening is not a dividend fix. Fixture `oracle.setAssetThresholds` |
| M-5 | `AssetThresholdsUpdated` that tightens (for example ahead of a split) | as M-4 | alert | — | None | `../design/Design.md`, "Corporate actions", item 2 |
| M-6 | `MaxPriceAgeUpdated` raised, or set to 0 (no staleness check where no override) | `MaxPriceAgeUpdated(uint256,uint256)` `0x23d7699a`; `0x56447ce8` | auto-freeze; alert if planned or lowered | Any increase or 0 | **F2** unless planned | R5. Fixture `oracle.setMaxPriceAge` |
| M-7 | `AssetMaxPriceAgeUpdated` that makes an asset's effective staleness longer (including clearing an override below a longer global) | `AssetMaxPriceAgeUpdated(address indexed,uint40,uint40)` `0x7df97808`; `0xec9ed2c9` | auto-freeze; alert if planned or tighter | Effective age increases | **F2** unless planned | R5 |
| M-8 | `AnchorWindowUpdated` | `AnchorWindowUpdated(uint256,uint256)` `0x3f75b789`; `0x269df179` | page; auto-freeze if shorter and non-zero | A shorter window lets the cumulative cap reset more often (looser); 0 freezes the anchor (tighter, but breaks normal pricing) | **F2** if shortened and not planned (D21 extension, section 5.2) | R5 |
| M-9 | `KeeperUpdated` | `KeeperUpdated(address indexed,address indexed)` `0x53d3703f`; `0x748747e6` | auto-freeze; page if planned | Any | **F2** unless planned (new keeper = the recorded standby) | R4, R5. Fixture `oracle.setKeeper` |
| M-10 | `AdminTransferStarted` on the oracle (`pendingAdmin` set) | `AdminTransferStarted(address indexed,address indexed)` `0xe5cd1c80`; `0x75829def` | auto-freeze; page if planned | Any | **F2** unless planned | R5. Fixture `oracle.transferAdmin` |
| M-11 | `AdminTransferred` on the oracle | `AdminTransferred(address indexed,address indexed)` `0xf8ccb027`; `acceptAdmin` `0x0e18b681` | auto-freeze; page if planned | Any | **F2** unless planned | R5 |
| M-12 | `AssetConfigured` | `AssetConfigured(address indexed,uint16,uint16)` `0xe53dc1b4`; `0x47d01058` | alert if expected (listing), page if not | Breaker or cap above the band value in `Parameters.md` section 5: page | None | Listing (`Operations.md`, section 4.2) |
| M-13 | `AssetPaused` not requested by the freeze service | `AssetPaused(address indexed)` `0x26e4b25d`; `pauseAssets` `0x9182dc57` | page | Sender = keeper with no D21 request: possible keeper-key compromise. Sender = Oracle Safe with no intent: R5 | None (no automated response to a pause: it is already tightening) | R4 or R5, then R2. Fixture `oracle.pauseAssets by keeper` |
| M-14 | `AssetUnpaused` | `AssetUnpaused(address indexed)` `0x7d9c5027` | alert; page if the asset was under a D21 freeze hold or had no re-seed intent | — | None | R2, R3 |
| M-15 | `PriceUpdated` whose new price differs from the monitor's market reference by more than the tolerance | `PriceUpdated(address indexed,uint128,uint128,uint40)` `0xf6c13020` | page | Same tolerance as M-1, evaluated only where the reference exists | None at launch (section 8) | R4 (a keeper bug or compromise within the breaker) |
| M-16 | A failed `acceptAdmin` reverting `NotPendingAdmin` (`0x058d9a1b`) on the oracle or adapter: an attempted takeover | Failed transaction; needs a trace or receipt watch on transactions to the oracle | page | Any | None | R5 |
| M-17 | Full diff of oracle state against the expected file: `admin`, `pendingAdmin ≠ 0`, `keeper`, global settings, per-asset thresholds and overrides, configured set | State reads | page | Any difference | **F2** if `admin`, `pendingAdmin` or `keeper` differs (catches a missed event) | R5 |
| M-18 | Breaker proximity: the next push would move a name by more than 70% of its breaker, or past it | Reference vs `lastPrice` (v1 `checkBreakerProximity`) | alert; page past the breaker in a priced session | `Parameters.md` section 9 (70%) | None | R1 |

`AnchorRotated` (`0xd281ae4d`) and `PricesRefreshed` (`0x8d617010`) are logged only; `PricesRefreshed` also feeds keeper liveness (M-23).

### 4.2 Keeper

The production keeper's codes are catalogued in `Keeper.md`; this table lists only what the monitor pages on and the on-chain checks it makes independently of the keeper's logs.

| ID | Event or condition | Source | Severity | Threshold | Automated response | Runbook |
| --- | --- | --- | --- | --- | --- | --- |
| M-20 | **Page-level keeper codes** (every page-class code in `Keeper.md`, section 3, the `code` field of the keeper's alert log line), among them: `second_source_disagrees`, `invalid_primary_price`, `zero_mid`, `batch_revert` (a name rejected on-chain), `paused_unseeded` outside a D21 hold, `consecutive_skips/<code>` (any unplanned skip twice in a priced session, KEEP-21), `no_issuer`, `issuer_read_failed`, `unexplained_multiplier_change`, `split_pending` past 2 h after the ex-date open, `multiplier_change_accepted` without keeper state, `second_sources_unavailable` in a priced session, `no_second_sources` (the production tier refuses to start; the test tier fails every cycle, D11 amended), `reality_delisted`, `reality_relisted`, `reality_beacon_changed`, `reality_registry_replaced`, `reality_rebase_index_set`, `registry_duplicate_open`, `registry_action_unexecuted`, `reality_execution_window_changed`, `reality_log_undecodable`, `split_regime_overdue`, `state_conflict`, `state_save_failed`, `state_unavailable`, `keeper_mismatch`, `stale_head`, `reorg_detected`, `report_unverified`, `rpc_no_quorum`, `rpc_dissent`, `rpc_log_mismatch`, `reality_action_changed`, `operator_hold_set`, `operator_log_truncated`, `emergency_pause_sent`, `emergency_pause_failed`, `emergency_pause_rate_limited` | Keeper logs | page | As coded in `Keeper.md` | None | R1, R7, R8, R10, R11, R13, R14 by code |
| M-21 | Halt latch tripped or the keeper refuses to run (`halt_tripped`, `halted`) | Keeper logs; the `halt` field of the keeper state | page | Any | None | R7 |
| M-22 | A listed name stale during a session it should be priced in (read on-chain: `block.timestamp − lastPriceTimestamp > maxPriceAge`), with no planned skip reported by the keeper | `getAssetConfig` | page | Effective `maxPriceAge` (read per-asset override; the v1 monitor ignored it, KEEP-2) | None | R1, R13, R14 |
| M-23 | No `PricesRefreshed` from the keeper address for two push cycles in a priced session | Oracle events | page | 2 cycles (about 60 min) | None | R7, R4 |
| M-24 | Keeper ETH balance | `eth_getBalance` | alert below warning; page below floor (the keeper stops pushing) | `Parameters.md` section 6: warning 0.05 ETH, floor 0.01 ETH (reference: floor and warning both 0.0025, profile `keeper.balance_floor_wei`, `balance_warn_wei`) | None | Top up |
| M-25 | A transaction from the keeper address that the keeper service did not send (nonce gap, unknown hash), or `keeperPushPrices` with assets the keeper did not price | Chain vs keeper's own send log | page | Any | None | R4 |
| M-26 | `sequencer_gate`, `market_status_unknown`, `mid_stale`, `wide_spread` repeating for one name or hitting many names | Keeper logs | alert; page per `Keeper.md` | Skip page streak (`Keeper.md`, K-6) | None | R12, R13 |
| M-27 | Planned skips: market closed, uncovered session, regular-open grace, split pending, activation imminent | Keeper logs | log | — | None | — |

### 4.3 Adapter and router

| ID | Event or condition | Signature / topic | Severity | Threshold | Automated response | Runbook |
| --- | --- | --- | --- | --- | --- | --- |
| M-30 | `BaseRegistered` on the adapter | `BaseRegistered(address indexed,uint8)` `0x6396466a`; `registerBase` `0x18e0ee37` | alert if planned (listing) | Not in the expected file, or decimals ≠ token decimals | **F2** unless planned | Listing; R6 |
| M-31 | `BaseUnregistered` | `BaseUnregistered(address indexed)` `0x08111406`; `0x055d4962` | alert if planned (delisting, R9 step 6) | — | **F2** unless planned | R9, R6 |
| M-32 | Adapter `AdminTransferStarted` or `AdminTransferred` | same topics as M-10, M-11, emitted by the adapter | auto-freeze; page if planned | Any | **F2** unless planned | R6 |
| M-33 | Router `ConfigSet` (route added, changed or removed) | `ConfigSet(address indexed,address indexed,address indexed)` `0x4ac83f39`; `govSetConfig` `0x06c570c1` | alert if planned | A route to anything but the Poppie adapter (or the fixed-rate oracle for USDC/USD) is an invariant violation | **F2** unless planned; **F2 always** on an invariant violation | R6. Fixture `router.govSetConfig` |
| M-34 | Router `ResolvedVaultSet` | `ResolvedVaultSet(address indexed,address indexed)` `0x15beaec7`; `govSetResolvedVault` `0xd6c02926` | alert if planned | Any vault that is not a listed escrow (a token or wrapper as resolved vault breaks pricing, PATH-2) | **F2** unless planned; always on invariant violation | R6 |
| M-35 | Router `FallbackOracleSet` | `FallbackOracleSet(address indexed)` `0xef21cd88` | auto-freeze | Any non-zero | **F2** | R6 |
| M-36 | Router `GovernorSet` | `GovernorSet(address indexed,address indexed)` `0xf31bb200` | auto-freeze; page if planned | Any | **F2** unless planned | R6 |

### 4.4 Hub and escrow governance (EVK, through `GovernorAccessControlEmergency`)

Vault events do not show who called the governor. Attribute each one from the transaction: the sender (Emergency Safe, freeze key, steward key, `MS_OPS`) and, for Safes, the `ExecutionSuccess` in the same receipt. The fixtures confirm the EVK topics for `GovSetHookConfig` and `GovSetCaps`; the others are computed from EVK's governance events and must be checked at the EVK pin (`422bf24`).

| ID | Event or condition | Signature / topic | Severity | Threshold | Automated response | Runbook |
| --- | --- | --- | --- | --- | --- | --- |
| M-40 | Hub `GovSetHookConfig` whose target is not P1, or whose ops differ from the expected mask | `GovSetHookConfig(address indexed,uint32)` `0xabadffb6`; `setHookConfig` `0xd1a3a308` | auto-freeze; page if it is the Emergency Safe's all-ops disable (R17) | Any | **F2**: P1 cannot pause a hub it no longer hooks, so the borrow-cap freeze is the action that bites. P1 counts as the hub's protection only if the hook target is P1 **and** the ops equal the manifest's (borrow op included): target P1 with ops 0 is an M-40 F2 and triggers the cap freeze | R17, R6. Fixture `hub.setHookConfig (hook removed)` |
| M-41 | Escrow `GovSetHookConfig` not `(address(0), 32)` | as M-40 | page; auto-freeze from the state diff | `(0, 0)` re-enables `skim` (Reality dividends paid to the escrow could be taken) | None on the event; **F2** when the state diff finds the invariant violated (section 2.4 rule 2) | R17 |
| M-42 | `GovSetLTV` raising a borrow or liquidation LTV, or adding a collateral | `GovSetLTV(address indexed,uint16,uint16,uint16,uint48,uint32)` `0xc6939204` | alert if planned; page if not, or above the band ceiling, or > 3 points in one change | `Parameters.md` section 4 | None (a raise is never undone automatically) | R6 |
| M-43 | `GovSetLTV` cutting a liquidation LTV with a ramp under 72 h or more than 5 points | as M-42 | page | `../design/Design.md`, "Risk limits and what enforces them" | None | R6, R9 |
| M-44 | `GovSetLTV` borrow-LTV cut by the Emergency Safe | as M-42 | page (emergency-role use) | — | None | R16 |
| M-45 | `GovSetCaps` | `GovSetCaps(uint16,uint16)` `0xadbdcd17` | log if by the steward within the expected schedule; alert if planned `MS_OPS`; page if unplanned, if raw 0 (unlimited) on a hub cap or an escrow supply cap (an escrow borrow cap of raw 0 is expected), or above the policy ceiling; auto-freeze from the state diff on raw 0 | `Parameters.md` sections 4 and 9 | None on the event; **F2** when the state diff finds raw 0 on a hub cap or an escrow supply cap (section 2.4 rule 2) | R16, R6. Fixture `hub.setCaps` |
| M-46 | `GovSetInterestRateModel` | `0xe5f2a795` | alert if planned and from Euler's IRM factory; page otherwise | — | None | R6 |
| M-47 | `GovSetInterestFee` | `0x634a5867` | alert if planned; page otherwise | — | None | R6 |
| M-48 | `GovSetFeeReceiver` | `0x836a1afe` | page | Any; zero address sends 100% of the fee to Euler (B10) | None | R6 |
| M-49 | `GovSetConfigFlags` | `0xe7f84c52` | page | `CFG_DONT_SOCIALIZE_DEBT` cleared: also page as a loss-sharing switch (R18 step 4) | None | R6, R18 |
| M-50 | `GovSetMaxLiquidationDiscount` | `0x558a63d2` | alert if planned; page otherwise | — | None | R6 |
| M-51 | `GovSetLiquidationCoolOffTime` | `0xdf4edc1d` | alert | — | None | R6 |
| M-52 | `GovSetGovernorAdmin` on any vault | `GovSetGovernorAdmin(address indexed)` `0x1c145a4c` | auto-freeze; page if planned | Any | **F2** unless planned. A new governor removes the emergency roles, so this removes the protection (D21 extension, section 5.2) | R6 |
| M-53 | `CallScheduled` on a governor timelock. None exists at launch (D12: the governor is deployed directly); the row applies only if a timelock is added | `CallScheduled(bytes32 indexed,uint256 indexed,address,uint256,bytes,bytes32,uint256)` `0x4cf4410c` | page | Any not planned | None (it is visible for the delay) | R6 |

### 4.5 Emergency governor roles and keys

| ID | Event or condition | Signature / topic | Severity | Threshold | Automated response | Runbook |
| --- | --- | --- | --- | --- | --- | --- |
| M-55 | `RoleGranted` or `RoleRevoked` on the governor (role ids: per-function selectors, `CAPS_EMERGENCY_ROLE` `0x63c206f8…`, `LTV_EMERGENCY_ROLE` `0x0ee15ff7…`, `HOOK_EMERGENCY_ROLE` `0x6d27321c…`; verify at evk-periphery `96b83f8` before deploy) | `RoleGranted(bytes32 indexed,address indexed,address indexed)` `0x2f878811`; `RoleRevoked(...)` `0xf6391f5c` | page | Any not planned. A revocation from a freeze key removes D21's cap action | If a freeze key's role is revoked unplanned: **F2** with whatever keys still hold roles (an attacker disabling the defence) | R6, R21 |
| M-56 | An emergency role used (`GovSetCaps` lowering, `GovSetLTV` borrow cut, `GovSetHookConfig` all-ops disable) by a sender other than the freeze service | vault events, attributed by sender | page | Any | None | R16, R17, R21 |
| M-57 | Cap steward use | vault `GovSetCaps` / `GovSetInterestRateModel` from the steward key | log; alert outside the risk engine's schedule; page above a policy ceiling | `Parameters.md` section 8 | None | R21 |

### 4.6 P1 hub guard

| ID | Event or condition | Signature / topic | Severity | Threshold | Automated response | Runbook |
| --- | --- | --- | --- | --- | --- | --- |
| M-60 | `HubPaused` | `HubPaused(address indexed,uint40)` `0x6daa022e`; `pause` `0x82203684` | log if by a freeze key and this service has an open incident for that hub, or one closed within the scan lag; page otherwise (a freeze key pausing with no incident is a stolen key) | — | None | R15 |
| M-61 | `HubUnpaused` | `HubUnpaused(address indexed)` `0xffb3985e`; `unpause` `0x57b001f9` | page; the page names the triggers the incident absorbed | Any. Closes the freeze service's renewals for that hub's incident (section 5.5) | None | R15, R3 |
| M-62 | `HubSet` differing from the expected file | `HubSet(address indexed,uint128,uint32,uint16,address,uint8)` `0xf0526718`; `setHub` `0x1954a5cc` | alert if planned; page if unplanned, if the limit rises, or if `flashMode` turns on | — | None | R6, R15 |
| M-63 | `DebtCapSet` | `DebtCapSet(address indexed,uint256)` `0x749d7f95` | alert if planned; page otherwise | — | None | R6 |
| M-64 | `Denied` | `Denied(address indexed)` `0xe7d05e27` | page | Any: the denylister is unassigned at launch (`Operations.md` section 2.1) | None | R21 |
| M-65 | `Undenied` | `Undenied(address indexed)` `0xafe6da64` | page | Any | None | R6 |
| M-66 | `RoleGranted` / `RoleRevoked` on P1 (`GUARDIAN_ROLE` `0x55435dd2…`, `DENYLISTER_ROLE` `0x322768a5…`, `DEFAULT_ADMIN_ROLE` `0x00…`) | topics as M-55, emitted by P1 | page | Any not planned | Unplanned revocation of a freeze guardian key: **F2** with the remaining guardian keys and cap keys | R6, R21 |
| M-67 | Hourly limit use: `BorrowsCounted` `used` (the window's running total, USDC 6 decimals) against the hub's P1 limit in the manifest | `BorrowsCounted(address indexed,uint256,uint256)` `0x9e281fd9` | alert at 80%; alert at the limit; page if at the limit in 3 consecutive windows, or if one EVC owner took > 50% of a window | `Parameters.md` section 9 (80%) | None | R15 |
| M-68 | P1 state diff: hub not configured, paused with no incident, `debtCap` non-zero, hook mask without `OP_VAULT_STATUS_CHECK` or `OP_FLASHLOAN`; `GUARDIAN_ROLE` held by each key in `guardian_keys` (cap keys do not need it) | `cfg(hub)`, `debtCap(hub)`, hub `hookConfig()`, `hasRole` | page | Any. A pause with an open freeze incident for the hub, or one closed within the scan lag, is expected and does not page | None | R15, R17 |

`LimitExceeded` (`0x3261c792`), `Paused` (`0x9e87fac8`), `Blocked` (`0x75e91ce7`) and `FlashDisabled` (`0x85d7994f`) are reverts and emit no logs. Counting them needs a failed-transaction watch on the hub (receipts with status 0, decoded). Recommended after launch: M-67 covers the limit from successful batches. M-16 (a failed `acceptAdmin`, a takeover attempt) uses the same watch and is needed from day one (POP-119).

### 4.7 Earn

No Euler Earn vault at launch; IDs M-70 to M-74 are reserved. If Earn is added, every configuration change (caps, queues, fee, allocator) alerts and every owner, curator, guardian or timelock change pages unless planned.

### 4.8 Safes (Oracle Safe, `MS_OPS`, Reserve Safe, Emergency Safe)

| ID | Event or condition | Signature / topic | Severity | Threshold | Automated response | Runbook |
| --- | --- | --- | --- | --- | --- | --- |
| M-75 | `AddedOwner`, `RemovedOwner`, `ChangedThreshold` | `0x9465fa0c`, `0xf8d49fc5`, `0x610f7ff2` | page | Any not planned | None | R5, R6 |
| M-76 | `EnabledModule` or `ChangedGuard` on the Oracle Safe or `MS_OPS` | `0xecdf3a3e`, `0x11511169` | auto-freeze | Any. A module executes with no signatures | **F2** (D21 extension, section 5.2) | R5, R6 |
| M-77 | `ChangedFallbackHandler`, `DisabledModule` | `0x5ac6c46c`, `0xaab4fa2b` | page | Any not planned | None | R5, R6 |
| M-78 | `ExecutionSuccess` on the Oracle Safe or `MS_OPS` whose Safe transaction hash was not registered | `ExecutionSuccess(bytes32,uint256)` `0x442e715f` | page | Any. The decoded inner calls also hit their own rows | As their rows | R5, R6 |
| M-79 | A pending transaction on the Oracle Safe or `MS_OPS` in the Safe transaction service with no registered intent | Safe transaction service | page | Any with at least one confirmation | None (early warning: it has not executed) | R5, R6 |
| M-80 | `ExecutionFromModuleSuccess` on the Oracle Safe or `MS_OPS` | `0x6895c136` | auto-freeze | Any | **F2** | R5, R6 |

### 4.9 Infrastructure and environment

| ID | Event or condition | Source | Severity | Threshold | Automated response | Runbook |
| --- | --- | --- | --- | --- | --- | --- |
| M-81 | KMS and IAM anomalies for the keeper, standby, freeze and steward keys: `CreateCryptoKeyVersion`, `DestroyCryptoKeyVersion`, `RestoreCryptoKeyVersion`, `SetIamPolicy` on keys or project, `CreateServiceAccountKey`, a Cloud Run deploy outside a change window; `AsymmetricSign` by any principal other than the key's own service account; signing volume above twice the expected rate | GCP audit logs (v1 policies from oracleSystem history as the starting point; the last two need Data Access logs) | page | Any; volume per `Keeper.md` run rate | None | R4, R21 |
| M-82 | ETH balance of each freeze key and of the standby keeper key | `eth_getBalance` | page below floor | Standby keeper key: the keeper's floor (`Parameters.md` section 6). Each freeze key: its own floor, `freeze_balance_floor_wei`. A freeze key with no ETH cannot freeze (`Operations.md` section 2.3). Reference: the standby keys are the keeper profile's `standby_keepers` (C lists none) | None | Top up |
| M-83 | Arbitrum sequencer down (uptime feed answer 1), or the chain head older than 60 s on every provider | Feed `0xFdB6…697D`; block timestamps | page | — | None (Safe and freeze transactions cannot land either) | R12 |
| M-84 | USDC depeg | Chainlink USDC/USD (address: POP-119) plus one market source | alert at 1%; page at 2% | `Parameters.md` section 9; the route is a fixed rate | None | R20a |
| M-85 | USDC `Blacklisted` naming a hub, escrow, P1, Reserve Safe, fee receiver or the RFQ payout EOA | `Blacklisted(address indexed)` `0xffa4e618` on USDC `0xaf88…5831` | page | Any | None | R6 (hub frozen) |
| M-86 | RPC providers disagree on a state read used by an alert or a freeze decision | Watcher | alert; page if below quorum | Strict majority, as the keeper's RPC quorum (`Keeper.md`, K-71; built in the v3 reference), per-endpoint deadline 5 s. An endpoint with 3 failed reads is dead (alert); one dead or dissenting endpoint does not stop a freeze | Two of three endpoints down: page, hold the cursor and do not freeze; the freeze follows once an endpoint returns | — |
| M-87 | A freeze action failed: transaction reverted, not mined in 30 s, keeper emergency request refused or timed out | Freeze service | page | Any. Paged once per reminder interval and again on recovery; a panic in the service is recovered and paged. Reference: also a guardian key without P1 `GUARDIAN_ROLE`, or a cap key without the governor's `CAPS_EMERGENCY_ROLE`, checked at start and every 1 min (`internal/freeze/freeze.go` `checkRoles`, `Config.Renew`); it never blocks start-up or delays a pause | Fallback per section 5.5 | R3 |
| M-88 | Heartbeat missing from the watcher, either freeze instance, the risk runner or the alert router | Independent dead-man service | page | 3 min | None | Restart; until restored, on-call watches Arbiscan for the Safes |
| M-89 | Monitor event cursor behind the head | Watcher | alert at 1 min; page at 5 min | — | None | — |

### 4.10 Reality

Addresses: `../issuerResearch/Reality.md`, "Reference addresses". The keeper also reacts to most of these (`Keeper.md`); the monitor pages independently from the chain.

| ID | Event or condition | Signature / topic | Severity | Threshold | Automated response | Runbook |
| --- | --- | --- | --- | --- | --- | --- |
| M-90 | `Delisted()` on a listed token, or `isDelisted()` (`0x4ad09aa5`) true | `Delisted()` `0x6023d0e3`; `delist` `0xc23a601c` | page | Any listed name | None (keeper stops pricing: `reality_delisted`) | R8, R9. Fixture `reality.delist (listed name)` |
| M-91 | `Relisted()` on a listed token | `Relisted()` `0xe2dbbdd6`; `relist` `0x6cb3dc90` | page | Any | None (keeper holds until a person clears it) | R8. Fixture `reality.delist then relist` |
| M-92 | Beacon `Upgraded` on `0x9a57…4948` | `Upgraded(address indexed)` `0xbc7cd75a`; `upgradeTo` `0x3659cfe6` | auto-freeze; page if the new implementation is the one pre-registered from Reality's notice and rehearsed (`Operations.md` section 5.7) | Any | **F2** unless pre-registered. The keeper halts every Reality name either way (KEEP-26) | R8. Fixture `reality.beacon upgradeTo` |
| M-93 | Registry replaced on a listed token (`setActionOracle`) | `CorporateActionOracleSet(address,address)` `0xb363a1a6`; `0x79c36a7f` | page | Any listed name | None (keeper halts that name) | R8. Fixture `reality.setActionOracle` |
| M-94 | Registry execution window changed (one EOA can do it, `0xdf8f…C62B`) | `ExpirationDurationUpdated(uint256,uint256)` `0x0a441287`; `0x93898659` | page | Any | None | R10. Fixture `reality.registry setExpirationDuration` |
| M-95 | `ActionUpdated` re-emitted for an existing action id on a listed token (date, ratio or status changed in place) | `ActionUpdated(bytes32,address,bytes32,uint256,bytes32,string,uint8,uint8,bytes)` `0x47f9e26c` | page | Any change of date or payload; status `Invalid` is a cancellation (alert) | None (the reference keeper also pages `reality_action_changed`, `Keeper.md`, K-29) | R10 |
| M-96 | Open Rebase action on a listed token that repeats an executed ratio; or open past its effective time | Registry logs plus `getActionStatus` (`0xbea0897c`); keeper `registry_duplicate_open`, `registry_action_unexecuted` | page once per action | Any | None | R10 |
| M-97 | `UIMultiplierUpdated` with no matching executed action, or `ActionExecuted` explained by no calendar entry | `UIMultiplierUpdated(uint256,uint256,uint256)` `0x2205df45`; `ActionExecuted` `0x591982a4` | page | Any | None (keeper skips: `unexplained_multiplier_change`) | R10. Fixture `reality.duplicate rebase executed` |
| M-98 | `ActionExecuted` before the action's effective time | as M-97 | alert (the keeper holds `split_regime_pending`); page if the hold runs into a priced session | — | None | R10. Fixture `reality.rebase before effective time` |
| M-99 | Token `Paused` | `Paused(address)` `0x62e78cea` | page | Any listed name | None (keeper skips `issuer_paused`) | R20. Fixture `reality.pause (operator)` |
| M-100 | `AccountFrozen` naming a Poppie escrow, hub or P1 | `AccountFrozen(address)` `0x4f2a367e`; `freezeAccount` `0x536d2277` | page | Any Poppie address | None | R20. Fixture `reality.freezeAccount` |
| M-101 | RFQ inactive (limits API) for a listed name in a session it is priced in | Reality API | page | Any; three failed reads in a row is "unknown" (alert), not inactive | None | R9 (an exit gone) |
| M-102 | RFQ per-trade limit lowered for a listed name | Reality API | alert | Any decrease; recompute the name's cap (`Parameters.md` section 4) | None | Cap review |
| M-103 | RFQ payout float: USDC `balanceOf(0x0c4d7e3b3e85a27fb8d0397ff3be3041f706431e)` | USDC | alert below the float used to size caps; page below the largest per-trade limit of any listed name with debt | `Parameters.md` section 9 ($249k; $96k) | None | Cap review, R9 |
| M-104 | Tickers `status` inactive for a listed name | Reality API | alert (weak signal: the API showed delisted names `active`, RE-20; Reality says it will mark them going forward, RE-21) | — | None | R9 |
| M-105 | `rebaseIndex() ≠ 1e18` on a listed token | Token read | page | Any (keeper `reality_rebase_index_set` halts) | None | R8 |

### 4.11 Risk metrics, positions and exposure

Computation details: section 6.

| ID | Event or condition | Source | Severity | Threshold | Automated response | Runbook |
| --- | --- | --- | --- | --- | --- | --- |
| M-110 | R1 unbacked-collateral loss per issuer | Reads (section 6) | alert ≥ 80% of `L_issuer`; page ≥ 100% | `Parameters.md` sections 2, 9 | None | Cap review |
| M-111 | R2 loss before Poppie can respond | Reads | alert ≥ 80% of `L_event`; page ≥ 100% | same | None | P1 limit review |
| M-112 | R3 reserve coverage | Reads | alert < 1.25; page < 1 | same | None | Fund reserve |
| M-113 | R4 bridged-token exposure | Listing data | page | > 0 | None | Delist |
| M-114 | R5 liquidatable debt ÷ exit depth, per name | Reads, Reality API | alert > 0.5; page > 1 | `Parameters.md` section 9 | None | R9, flash-mode review |
| M-115 | R6 utilization above the IRM kink | Reads | alert above kink for 6 h; page at ≥ 98% | `Parameters.md` section 3 | None | — |
| M-116 | R7 largest owner's share of hub debt | Reads | alert above `C_account` (alert only, Design) | 20% (`Parameters.md` section 2) | None | — |
| M-117 | R8 time to freeze | Drill and incident records | alert if the last drill is older than 35 days, or any measured p95 > `T_freeze` | `Parameters.md` section 2 | None | Drill (`Operations.md` section 5.8) |
| M-118 | R9 sanctions matches | Chainalysis oracle `0x40C5…C8fb` on indexed accounts and receivers | page on any match | 0 | None | Counsel (POP-120) |
| M-119 | R10 oracle admin exposure | Static | log: unbounded by decision (D13). The compensating controls are M-1 to M-17 | — | None | — |
| M-120 | An account liquidatable during a priced session and not liquidated | Positions | alert at 30 min; page at 2 h | `Parameters.md` section 9 | None | R5 metric; consider flash mode (`Parameters.md` section 7) |
| M-121 | Bad debt: an account with debt and no collateral value | Positions | page | Any | None | R18 |
| M-122 | Exposure rule breach: a correlated group above 30% of hub collateral at cap; per-stock cap across issuers exceeded | Reads, group table | alert | `Parameters.md` section 4, "Concentration" | None | Cap review |
| M-123 | Any cap or LTV above its policy ceiling (sweep) | Reads vs expected file | page | `Parameters.md` section 9 | None | R6 |
| M-124 | `Liquidate` on the hub | `Liquidate(address indexed,address indexed,address,uint256,uint256)` `0x8246cc71` | log; alert if the liquidator realised a loss vs the exit route (data for discount calibration) | — | None | — |

## 5. D21 automated freeze

### 5.1 Principles

- **No human step, tighten only** (D21, 2026-12-11). The freeze service may pause and lower; it never unpauses, raises, cuts LTVs or disables all operations.
- **It bounds continued damage; it does not prevent the first loss.** What bounds the first loss is what was set in advance: caps, the P1 hourly limit and LTV buffers (`../design/Design.md`, "Principles", item 1; R2).
- **False positives are cheap and recoverable; misses are not.** When in doubt (reference unavailable, intent ambiguous, one endpoint disagrees or is dead), freeze. If the chain cannot be read at all (below quorum), the watcher holds and pages M-86 (section 4.9).
- **Every action is idempotent** and safe to repeat from two instances.

### 5.2 Triggers

| Trigger | Condition | Catalogue rows |
| --- | --- | --- |
| **F1: asset freeze** | An `AdminPriceForced` on an **unpaused** asset that is **unexpected**: it matches no registered intent, **or** its price deviates from the market reference by more than the stock-gate tolerance (section 5.4) | M-1 |
| **F2: control freeze** | A control change that removes F1's protection or points to a compromise, not matched by a planned change (section 5.3): `setKeeper`; oracle admin transfer started or accepted; threshold widening (breaker or cumulative cap raised, breaker to 0); staleness widening (global or per asset, or 0); router `govSetConfig`, resolved vault, fallback oracle or governor change; adapter base change or admin transfer; hub hook changed away from P1; Reality beacon upgrade. **Always**, planned or not: an invariant violation (section 2.4 rule 2) | M-4, M-6, M-7, M-9, M-10, M-11, M-17, M-30 to M-36, M-40, M-92; M-41 and M-45 as invariant violations (state diff) |
| **F2 extensions** (Recommended: each removes a protection or points to a compromise, which is D21's test; record them as a D21 amendment, POP-119) | Anchor window shortened; vault governor changed; a freeze key's role revoked; a Safe module or guard enabled, or a module execution, on the Oracle Safe or `MS_OPS` | M-8, M-52, M-55, M-66, M-76, M-80 |

### 5.3 Registered intents and planned changes

`Operations.md` section 5.6 tells ops to register intents. The monitor must accept two kinds:

| Kind | Contents | Matches when |
| --- | --- | --- |
| **Price intent** | Safe transaction hash (preferred), or (asset, price range, expiry); registered by an on-call operator before the first signature | The `AdminPriceForced` is in a transaction whose Oracle Safe `ExecutionSuccess` carries that hash; or the asset and price fall in a range whose expiry has not passed. A hash commits to the exact calldata, so it is the stronger match |
| **Control intent** (planned change) | The expected-state file already shows the new value (section 2.4), **and** the Safe transaction hash is registered | Both hold |

Rules:

- **Expiry:** at most 2 h for price intents, 24 h for control intents. **Single use:** an intent matches one execution.
- **The registry is a separate trust domain:** authenticated per person (SSO with hardware-key 2FA), append-only, audited, and not writable by the Safes' signing keys. Registering a price intent needs one person (gap fixes are urgent); a control intent needs the reviewed expected-state change, so two.
- **A price intent never overrides the deviation test.** Under D21 the two conditions are joined by "or": a registered price that deviates from the market reference still freezes. **No override at launch** for off-market writes. When the market reference does not exist (market closed, no fresh agreeing second source, a trading halt), the deviation test cannot run and the intent alone decides (section 5.4). A legitimate write while the market is quoting should be at the market.
- **Why intents for control changes:** without them every listing batch (`govSetConfig`, `registerBase`), every planned keeper failover and every split-ahead threshold restore would pause P1 on every hub. Control intents are a D21 amendment (POP-119). The exemption is narrow: it needs a reviewed change, it never covers an invariant violation, and an unplanned Reality beacon upgrade always freezes.

### 5.4 What makes an `AdminPriceForced` unexpected

For an event `AdminPriceForced(asset, price)` at block B:

1. **Paused asset:** if `getAssetConfig(asset).paused` is true after the transaction, nothing is live: no F1. Page if unmatched (M-3).
2. **Intent:** look for a matching price intent (section 5.3). None: **freeze**.
3. **Market reference** at B: the per-token price the keeper would push, primary (Data Streams mid, fresh per `Parameters.md` section 6) × `uiMultiplier()` read at B, accepted only if at least one fresh second source agrees with the primary within the session's stock-gate tolerance (D11). Computed by the freeze service with the keeper's gate code (section 2.2).
4. **Deviation:** |price − reference| ÷ reference > tolerance for the current session (2% regular, 3% or the per-name value extended; `Parameters.md` section 6): **freeze**, even with an intent.
5. **No reference** (overnight, weekend, holiday, halted name, second sources down, sources disagree): the deviation test is skipped; the intent decides alone. Page anyway, so a person checks the price.
6. **Multiplier changes:** if a registry action executed between the intent and B, the reference uses the post-action multiplier. If the reference and the price differ by exactly a pending split ratio, freeze: it is the HONx and rHON pattern (RE-4).

Known false-positive sources: an intent mistyped or expired; a very fast market (extended hours) moving more than the tolerance between building the batch and executing it. Both are recoverable by R3. Do not widen the tolerance to avoid them.

### 5.5 Actions and keys

| Action | Key | Path | Details |
| --- | --- | --- | --- |
| **F1: `pauseAssets([asset])`** | Keeper key | Freeze service → authenticated emergency-pause request → keeper service, the only writer of the keeper key's nonce (D14) | See "Keeper emergency-pause path" below. **Reference (v3): built in the keeper, in-process.** The keeper's own log follower sees the `AdminPriceForced` and sends the pause (`internal/keeper/d21.go` `Keeper.trigger`, `processPauses`); there is no request channel from a monitor and no intent or deviation test, so every `AdminPriceForced` on an unpaused asset is unexpected. The request path in this row is the production design if the trigger moves to the monitor (POP-119, `Keeper.md`, K-60) |
| **F1 fallback** | Guardian key | Freeze service | If F1 has not landed 30 s after the trigger (keeper service down, request refused, transaction reverted, or the keeper slot was changed), pause P1 on the hub that lists the asset. Reference: 30 s after an `AdminPriceForced` on an unpaused asset, if the keeper has not paused it, P1-pause every hub listing the asset. D21 amendment recommended (POP-119) |
| **F2: P1 guardian pause** | Guardian keys (one per freeze instance; `GUARDIAN_ROLE`) | Freeze service, direct | `pause(hub, duration)` on **every** hub in the hub list, with duration = min(P1 `maxPauseDuration`, 72 h). Renew when under a third of the pause remains, while the incident is open. Stop renewing when the incident closes: `MS_OPS` unpauses (`HubUnpaused`, M-61), or a renewal check reads the pause lifted. The reference has no other way to close an incident (`internal/freeze/freeze.go` `Release`, `renew`). `maxPauseDuration` 7 days at launch (`Parameters.md` section 7; C runs 1 day) |
| **F2: borrow-cap freeze** | Cap keys (one per instance; `CAPS_EMERGENCY_ROLE` **only**) | Freeze service → governor (vault address appended, `Operations.md` section 7 conventions) | Only on hubs whose hook is not P1 with the manifest's ops, borrow among them (M-40), where the P1 pause has no effect. Set the hub's borrow cap to the largest finite encoding at or below current borrows, as R16 ("to current borrows"). `AmountCap` allows a mantissa up to 1023, about three significant digits; **never raw 0** (unlimited). Supply cap unchanged |

**Keeper emergency-pause path (requirements for the keeper service; `Keeper.md`, K-60 to K-66, carries them).** Decided for the reference: the trigger runs in the keeper, so items 1 and 2 (the authenticated request and the keeper's own verification of it) are not needed there; the keeper builds the pause from the decoded log. Items 3 to 6 are built (rate limit 5 an hour, preemption before every chunk of a push, idempotence, freeze hold, also on an asset someone else paused first; limits in `Keeper.md`, K-61 and K-64). If production moves the trigger to the monitor, all six apply (POP-119):

1. **Authenticated:** the request comes only from the freeze service's identity (OIDC or mTLS), and carries `(asset, trigger tx hash, log index, request id)`.
2. **Verified by the keeper itself:** the keeper fetches the receipt and checks that it holds an `AdminPriceForced(asset)` from the oracle within the last 10 minutes. It refuses anything else. So a compromised freeze service can pause only assets that just had an admin price write.
3. **Rate-limited:** at most 5 assets per hour without a person; more pages and waits.
4. **Preempts scheduled pushes:** the request takes the nonce lock ahead of the next push. If a push is in flight, the pause goes at the next nonce, with a fee bump if not mined in 20 s.
5. **Idempotent:** read `getAssetConfig` first; an asset already paused is success (`pauseAssets` reverts `AssetAlreadyPaused` on it, `src/PoppieEulerOracle.sol:133`).
6. **Freeze hold:** after the pause, the keeper marks the asset held and does not price it until a person clears the hold after a trusted re-seed. The held asset is a planned skip (`operator_hold`, Info), not `paused_unseeded` at page class every cycle; the person clears it with `poppie state release` (reference behaviour: `internal/keeper/d21.go` `processPauses`, hold code `d21_freeze`). Why the hold is needed: section 5.6.

**Key layout.** The freeze service's keys live in KMS (HSM), in their own service account and key ring, separate from the keeper's (`Operations.md` section 2.2). The freeze service holds no `LTV_EMERGENCY_ROLE` and no `HOOK_EMERGENCY_ROLE`, so the never-automated rule is enforced on-chain, not only in code. Each key needs ETH (M-82). Reference: the keys are local environment keys on C only; KMS is not built (section 8.1).

### 5.6 Why the asset pause holds

From the oracle's code, and fork-verified on instance C on 2026-12-11 (keeper `pauseAssets(rAAPL)`):

- `pauseAssets` sets `paused` and zeroes the price and anchor (`src/PoppieEulerOracle.sol:127-141`). `getPrice` then reverts `AssetIsPaused` (`:55`), so the Euler router quote reverts `0x96b87820`: borrowing against the name and liquidating it both stop.
- `adminSetPrice` writes a price and anchor but **never clears `paused`** (`:193-203`). Re-setting the price from the Oracle Safe does not unpause.
- Only `keeperPushPrices` clears `paused`, after both guards pass against the stored price (`:100-114`). On C, a keeper push at market against the attacker's price reverted `CircuitBreakerTriggered` (`0x249ffe6a`).

So the pause holds until a trusted re-seed, **with two conditions the production system must keep:**

1. **The keeper slot is unchanged.** An attacker holding the Oracle Safe can `setKeeper` to its own key, re-seed and push to unpause. That is why `setKeeper` is an F2 trigger: the P1 pause then stops borrowing on every hub.
2. **The honest keeper does not unpause by itself.** If the attacker's price is within the breaker of the market (say 20% off under a 30% breaker), a keeper that prices paused names with a stored price would unpause the asset on its next push. That price is correct, but the attacker can force a new one straight after, and each cycle opens a window. The reference keeper holds every oracle-paused name until a person releases it (`operator_hold`, fork test `TestOraclePauseHoldsUntilCleared`); production must keep that behaviour (`Keeper.md`, K-64). D21 (`../design/Design.md`) states the pause holds with both conditions.

### 5.7 Never automated

- LTV cuts, borrow or liquidation (only on-call, `LTV_EMERGENCY_ROLE`, R16).
- The all-ops hook disable (blocks repay and liquidation; on a hub it also replaces P1; R17).
- Any unpause: P1 `unpause`, oracle re-seed, clearing a keeper freeze hold.
- Any raise: caps, LTVs, P1 limit, flash mode, staleness or thresholds.
- `setKeeper`, Safe owner changes, role grants or revocations, Earn allocation, denylist changes.
- A `pauseAssets` of any asset other than the one named in an F1 trigger. Mass pauses stay a human decision (the Oracle Safe's pre-built batch, `Operations.md` section 5.5).

### 5.8 False positives and recovery

| Freeze | Effect while it lasts | Who undoes it | How |
| --- | --- | --- | --- |
| F1 asset pause | Accounts holding the name cannot borrow, withdraw with debt, or be liquidated; its price is wiped | Oracle Safe, then a person clears the keeper's freeze hold | R3 then R2: register the intent, `adminSetPrice` at market; confirm `lastPrice` is within tolerance of the reference; clear the hold; the keeper's next push within the breaker unpauses (`AssetUnpaused`) |
| F1 fallback / F2 P1 pause | Borrow and hub flash loans revert; repay, liquidation, deposits and withdrawals continue | `MS_OPS` | R15: confirm the control change; if it is to be undone, revert it **first** (while the hub is paused), then `unpause(hub)` on P1 |
| F2 borrow-cap freeze | No new borrowing on that hub | `MS_OPS`, or the cap steward within its factor | R16 "Undo" |

**Recovery order (R15):** a control change that is to be undone is reverted before `unpause`. Reverting after the unpause fires a new F2 (reverting `setKeeper` emits `KeeperUpdated`, M-9). A re-seed with `adminSetPrice` is not an F2: on a paused asset it is M-3 (page, the asset stays paused); on an unpaused asset it is M-1, the asset freeze (F1). The reference has no intent registry (section 8.1): planned changes freeze too and are recovered with R15.

Each false positive is recorded with its cause and fixed at the cause (the process or the monitor), not by loosening the trigger.

### 5.9 Limits

- **Atomic attack inside the Safe's own transaction.** A compromised Oracle Safe can force a price and borrow against it (or liquidate at it) in one transaction through an EVC batch; `MS_OPS` can do the same with an LTV raise or a route change. Nothing off-chain sees it before it lands. Bound: caps, the P1 hourly limit (R2), LTV buffers.
- **Same-block and next-block races.** Arbitrum orders transactions first come, first served, with no public mempool. An attacker with a prepared borrow lands it in the next block, before any freeze. Outside liquidators on C acted within seconds of an LTV cut (`../evidence/TestInstanceC.md`, "Live S1 check"), so attackers can too. The freeze stops what follows.
- **`setKeeper` race.** After `setKeeper(attacker)`, the honest keeper's `pauseAssets` reverts `OnlyKeeperOrAdmin` (`0xcb7c8c97`), so F1 cannot work. F2 (P1 pause) and the F1 fallback still stop borrowing. Liquidations at the attacker's prices still run: only the all-ops disable stops them, and that is a human decision (R5, R17).
- **P1 pause does not stop liquidation** (by design) and blocks the hub's flash loans. Flash mode is off at launch anyway (`Parameters.md` section 7), so liquidators need capital or another flash source either way.
- **A compromised `MS_OPS`** can unpause P1, revoke the freeze keys' roles and raise anything (`Operations.md`, section 8). The freeze buys time; R6 is a race.
- **The freeze depends on the monitor seeing the event.** Hence two instances, two RPC providers each, the cursor rule, the heartbeat (M-88) and the cursor-lag alert (M-89).
- **Two of three endpoints down:** the watcher cannot read the chain. It pages M-86 and holds the cursor; it does not freeze until an endpoint returns, then it scans from the cursor.

### 5.10 Compromise of a freeze key

| Key | Worst case | Severity | Recovery |
| --- | --- | --- | --- |
| Guardian key | Borrowing paused on every hub, renewed indefinitely (P1 has no cooldown) | Medium: denial of service, no theft | `MS_OPS` revokes `GUARDIAN_ROLE` and unpauses (R21) |
| Cap key (`CAPS_EMERGENCY_ROLE` only) | Hub borrow caps (and escrow supply caps) set to the minimum | Medium: denial of service | `MS_OPS` revokes, restores caps (R21) |
| Freeze service identity (request path) | Keeper pauses of assets that just had an `AdminPriceForced`, at most 5 an hour | Low | Revoke the identity; re-seed (R2) |

None of these can move funds, raise a limit or set a price. That is why the freeze may run with no human step.

### 5.11 Testing requirement

Before launch (`Operations.md`, section 3.3, item 6) and after any change to the freeze service. Reference results (fork timing, failure drills, one live run on C): `../arbitrumTest/Monitor.md`.

1. **Unit:** replay every case in `alert-fixtures.json` (18 cases at block 532,208,625) through the decoder; each must produce its catalogue row and severity. Add a fixture for every row that has none.
2. **Fork or Tenderly VNet:** stage each F1 and F2 trigger by impersonating the real role holder (Oracle Safe, `MS_OPS`, Reality's admin and beacon Safes), with the monitor and freeze service pointed at the fork RPC. An anvil fork works where VNet quota is short (`../evidence/TenderlyAnalysis.md`: the Nodes allowance was full); anvil lacks Arbitrum precompiles, so Reality RFQ steps need the `ArbSys` stub. Check the action landed and the asset or hub is frozen (a router quote reverts `AssetIsPaused`; a borrow reverts `Paused`).
3. **Instance C, live:** stage the oracle, router, hub and P1 triggers on C (the dev wallet holds those roles there, `../evidence/TestInstanceC.md`). Reality's admin events cannot be staged on C: VNet only.
4. **Timing:** for each trigger, at least 10 runs; record t0 (trigger block time), detection, decision, submission and inclusion (the reference writes them in ms in one `freeze_timing` log line per freeze action). Pass when p95 from t0 to inclusion is within the budget in section 3.3 and within `T_freeze`. Record the results as R8.
5. **Failure drills:** one RPC down; one freeze instance down; the keeper service down (the F1 fallback must fire); a freeze key with its role revoked; a freeze key with no ETH (M-82 must page first).
6. **False-positive drill:** an F1 and an F2 false positive, recovered with R3 (`Operations.md` section 5.8, monthly).

### 5.12 Reference implementation

oracleSystem `v3`: `cmd/monitor`, `internal/monitor`, `internal/freeze`. The monitor on C is the 2026-12-22 17:33 UTC build; the `v3` commits `20aeee6..f8aebbf` (M-67 decoding, `standby_keepers`, the key-role check, page delivery at exit) are not yet deployed there.

| Part | Built |
| --- | --- |
| Process | Own process, no keeper key; it refuses to start with one. The keeper is unchanged and F1 stays in the keeper |
| Watcher | Log follower from a persisted cursor (section 2.3); own `pin_depth` (default 2), acts on first sight; 1 s poll; logs from every endpoint as a union, accepted only from endpoints that hold the range end at the quorum hash; heartbeat, `/healthz`, `/status`, cursor-lag alert (M-89) |
| Catalogue | One table; topic0 computed from the signatures and checked against Appendix A. **Tier A**, F2 triggers: M-4, 6, 7, 8, 9, 10, 11, 30 to 36, 40, 52, 76, 80, 92; M-55 and M-66 for a role revoked on a freeze key; the invariants (section 2.4), from the state diff. **Tier B**: page and alert events. **Tier C**, polling diffs: M-17, M-68, M-22 to 24, M-82, M-83, M-86. `NotBuilt` lists 19 entries with reasons; `monitor status` prints it (section 8.1) |
| Market calendar | M-22 and M-23 take the priced (regular) session from the Alpaca market calendar, refreshed every 6 h (`internal/monitor/calendar.go`; needs `ALPACA_KEY` and `ALPACA_SECRET`, `deploy/monitor/fly.toml`); without a calendar fetched within 48 h the weekday rule applies and M-86 alerts |
| Freeze `send` | One choke point. It can encode only P1 `pause(hub, duration)` from the guardian key and governor `setCaps` (supply cap unchanged, borrow cap strictly lower and never raw 0) from the cap key. It cannot encode `unpause`, `setLTV`, `setHookConfig`, a cap raise, oracle writes, role changes or `pauseAssets` |
| F2 | P1 pause of every listed hub (section 5.5); cap freeze only where the hub's hook is not P1 with the manifest's ops |
| F1 fallback | 30 s after an `AdminPriceForced` on an unpaused asset, if the keeper has not paused it: P1 pause of every hub listing the asset |
| Incidents | Each has an ID. An old in-flight pause cannot absorb or close a newer incident |
| Startup checks | Refuses a freeze key equal to the keeper, a standby keeper (keeper profile `standby_keepers`), the live oracle keeper or admin, equal guardian and cap keys, or any key holding a loosening role. A key missing the role its action needs does not refuse; it pages M-87 (section 4.9) |
| Failures | M-87 once per reminder interval and on recovery; panics are recovered |
| Timing | Per freeze action, one `freeze_timing` log line: t0 (trigger block time), detected, decided, submitted, included, in ms |

## 6. Risk metrics R1–R10

Definitions and targets: `../design/Design.md`, "Risk metrics". Thresholds: `Parameters.md` sections 2 and 9 (80% of target alerts, 100% pages; "≥" metrics invert). All reads at one block per run, through multicall; never `getVaultInfoFull`. Cadence: every 5 minutes and after each keeper push, unless stated.

| # | Computation from on-chain reads | Cadence | Threshold |
| --- | --- | --- | --- |
| R1 | Per issuer: Σ over its escrows of supply cap (decode `AmountCap`: `10^(raw & 63) × (raw >> 6) / 100`; raw 0 is unlimited and must page) × price (oracle `lastPrice`, read even when stale) × the highest borrow LTV for that escrow on its hub (`LTVFull`), capped at the hub's borrowable cash (`cash()`, and at most borrow cap − `totalBorrows`) | Per run | Alert ≥ 80% of `L_issuer`, page ≥ 100% |
| R2 | Per hub: min(borrow cap − `totalBorrows`, remaining allowance in the current P1 window (`limit − used`, or the full limit if `windowStart + window` has passed) + `limit` × ⌈`T_freeze` ÷ `window`⌉); summed over hubs. P1 fields from `cfg(hub)`. The window boundary lets up to two limits land within seconds (`Parameters.md` section 7) | Per run | ≥ 80% / 100% of `L_event` |
| R3 | Reserve Safe USDC balance + value of its hub shares (`convertToAssets`) ÷ max(R1 of the largest issuer, R2) | Per run | Alert < 1.25, page < 1 |
| R4 | Value at cap of escrows whose token is flagged bridged in the asset list | On listing change | Page if > 0 |
| R5 | Per name and session: Σ over liquidatable accounts (off-chain health < 1 at liquidation LTV, from balances and stored prices) of the debt attributed to that name (account debt × the name's share of the account's risk-adjusted collateral value) ÷ the name's exit depth now (RFQ per-trade limit for the current session, bounded by payout float ÷ N, plus pool depth; `Parameters.md` section 4) | Per run | Alert > 0.5, page > 1 |
| R6 | Hub utilization = `totalBorrows` ÷ `totalAssets` | Per run | Alert above the kink for 6 h; page ≥ 98% |
| R7 | Group indebted accounts by `evc.getAccountOwner` (sub-accounts share the owner); largest owner's debt ÷ hub `totalBorrows` | Per run | Alert above `C_account` (alert only) |
| R8 | Measured trigger-to-freeze times from drills and real freezes (section 5.11) | Per drill | Alert if a p95 exceeds `T_freeze` or the last drill is older than 35 days |
| R9 | Chainalysis `isSanctioned` (`0x40C5…C8fb`) on every indexed borrower owner, borrow receiver (USDC `Transfer` out of the hub in a `Borrow` transaction), depositor and escrow depositor | On new accounts; full pass daily | Page on any match (screening policy: POP-120) |
| R10 | Static: the oracle admin is a plain Safe, unbounded by decision (D13). Report it; the compensating controls are M-1 to M-17 and F1 | On change of admin type | Log |

**Positions.** Index accounts from hub `Borrow` (`0xcbc04eca`), `Repay` (`0x5c16de4f`) and `Liquidate` (`0x8246cc71`) events; for each indebted account read `evc.getCollaterals`, escrow balances and `debtOf`. Compute health off-chain at both LTVs from stored prices, and cross-check with `accountLiquidity` where it does not revert. Use this for R5, R7, M-120 and M-121. Track how long each account has been liquidatable in a priced session (M-120).

## 7. The v1 BSC monitor: what carries over and what must change

The v1 monitor and its alert relay were removed from oracleSystem in v3 (commit `8149ac4`) and live in its git history; the table is the review of what to reuse.

| v1 piece (oracleSystem, history) | Carry over | Must change |
| --- | --- | --- |
| Separate read-only service, no signer | Yes: the risk runner and watcher stay read-only | The freeze service is a new component with keys (section 5) |
| Typed findings with structured fields (`Finding`, `FieldSet`) | Yes | Add alert ID, severity field, dedup key, runbook |
| Chunked `eth_getLogs` with per-chunk timeout, deadline headroom and cursor that keeps partial progress | Yes, the technique | BSC constants (4,000-block lookback ≈ 30 min at 0.45 s blocks; 500-block chunks) don't fit Arbitrum's ~0.25 s blocks. A missing cursor must not fall back to a fixed lookback (section 2.3). Runs every 30 min as a job; security events need a long-running per-block watcher |
| Oracle topics watched | The ten v1 topics | Add `AssetMaxPriceAgeUpdated`, `AssetConfigured`, `PriceUpdated` (for M-15). Fix severities: v1 rates `AdminPriceForced` and `AssetThresholdsUpdated` as warning, `MaxPriceAgeUpdated` and `AnchorWindowUpdated` as warning, `AssetPaused` as warning; v2 pages or freezes on each |
| Staleness and breaker-proximity checks (`checkAssets`, `checkBreakerProximity`, `StaleWarnFraction`, `BreakerWarnFraction`) | Yes (M-18, M-22) | Read the per-asset `maxPriceAge` (KEEP-2); compute the reference with the keeper's gates (primary × on-chain multiplier, second source; `internal/decide`) instead of Chainlink alone; session-aware (planned skips) |
| Keeper balance and halt-latch checks | Yes (M-21, M-24) | v2 thresholds (`Parameters.md` section 6); add freeze and standby keys (M-82) |
| Ondo multiplier fetcher and Ondo status | No | Replaced by the issuer readers (`internal/issuer`, `internal/reality`) |
| GCP log-based alerts, absence policies, KMS/IAM/deploy audit alerts, alert relay with redaction | Yes, as the log path and the infra alerts (M-81) | Add a paging tool with escalation and acknowledgement; severity field instead of "any ERROR"; no rate limit that can fold distinct security events; a direct paging path that does not depend on Cloud Logging (section 3.2) |
| Coverage | Oracle only | Add adapter, router, EVK vaults, governor, steward, P1, Safes, Reality, USDC, sequencer, risk metrics, positions, expected-state diff, intent registry |

## 8. Recommendations for the production build

| Topic | Recommended | Ticket |
| --- | --- | --- |
| Control intents | Accept them (section 5.3): an expected-state change plus a registered Safe hash, never for invariant violations or an unplanned beacon upgrade. Without them every listing batch pauses P1. Record as a D21 amendment | POP-119 |
| D21 trigger location | The reference keeper triggers F1 in-process (`Keeper.md`, K-60). Decide whether production keeps that, or moves the trigger to the monitor with intents and the deviation test (sections 5.3, 5.4; K-60, K-66) | POP-119 |
| F1 fallback | P1-pause the asset's hub if the keeper pause has not landed in 30 s. It covers the keeper service being down and the `setKeeper` race, and is tighten-only. Record as a D21 amendment | POP-119 |
| F2 extensions | Anchor window shortened, vault governor changed, a freeze key's role revoked, a Safe module or guard enabled, a module execution (section 5.2). Record as a D21 amendment | POP-119 |
| Keeper push off the reference (M-15) | Page only at launch: a keeper bug is likelier than a stolen key, and the cumulative cap bounds drift. Reconsider a freeze once the false-positive rate is measured | POP-119 |
| Off-market `adminSetPrice` | No override while the market quotes (section 5.3). With no reference (halt, closed market) the intent decides alone | — |
| Market reference | The freeze service computes it with the keeper's gate code and vendors and compares with the keeper's published value; disagreement pages. Needs a second vendor licence seat | POP-119 |
| Paging | A paging tool with schedules, escalation, acknowledgement and an API (for example PagerDuty, Opsgenie, Grafana OnCall), chosen before the launch test of the path | POP-119 |
| Freeze keys | One guardian key and one cap key per freeze instance (section 2.1) | — |
| Registry replaced on a listed token (M-93) | Page only; the keeper already halts the name | — |
| Failed-transaction watch | After launch, except M-16 (takeover attempt) from day one | POP-119 |
| Build | Start from the reference monitor (section 5.12) and add what is not built (section 8.1); the freeze service reviewed like on-chain code, since it holds keys | POP-119, POP-114 |

### 8.1 Not built in the reference: the receiving team's work

`monitor status` prints the `NotBuilt` list (19 entries, each with its reason; `internal/monitor/catalogue.go`). Section 4 specifies 105 rows (M-1 to M-124 with gaps): 69 are built, in full or in part (59 in the catalogue table, 10 only as polled checks or by the freeze service), and 36 are not built. By group:

| Not built | Catalogue rows and sections |
| --- | --- |
| Intent registry. Decided not to build for the MVP: planned changes freeze and are recovered with R15 | Section 5.3; M-2 |
| Risk metrics R1 to R10 and positions | Section 6; M-110 to M-124 |
| GCP audit alerts | M-81 |
| Failed-transaction watch | M-16 |
| Paging vendor and a second delivery path | Section 3.2 |
| Second vendor seat | Section 8, "Market reference" |
| USDC/USD feed address | M-84 |
| Market reference | M-15, M-18; section 5.4 |
| Keeper log codes and halt latch: the keeper's job | M-20, M-21, M-26, M-27 |
| Keeper send log | M-25 |
| Safe transaction service | M-79 |
| External dead-man service (the watcher only sends its heartbeat) | M-88 |
| Registry action book (the keeper pages these) | M-96 |
| Reality public API and payout float (risk runner) | M-101 to M-104 |
| Governor timelock: none at launch (D12) | M-53 |
| Cap steward: none configured; its cap changes page as M-45 | M-57 |
| A row of its own for an Emergency Safe borrow-LTV cut: it pages as M-56 (not in `NotBuilt`) | M-44 |
| State reads of Safe `getOwners`, `getThreshold`, modules and guard, governor `hasRole`, escrow `governorAdmin`, and the Reality beacon implementation, `actionOracle` and registry window: of the roles, the diff polls only P1's (`internal/monitor/diff.go`); the freeze service reads governor roles of its own keys at start | Section 2.2 |
| KMS keys for the freeze service | Section 5.5, "Key layout": local environment keys on C only |

Built in part:

| Row | Missing |
| --- | --- |
| Every row with a "planned" or intent-matched branch | That branch: a planned change pages or freezes like an unplanned one |
| M-22 | Does not read the keeper's planned skips |
| M-42 | Compares the event with the band, not the previous value: no "> 3 points in one change". A borrow-LTV raise within the band pages as M-56; the state diff pages M-42 when an LTV differs from the manifest |
| M-45 | No steward schedule and no policy ceiling; the diff compares with the manifest |
| M-56 | Covers only a `GovSetLTV` that is neither M-42 nor M-43, from any sender (no sender check). Cap cuts page as M-45; an all-ops disable as M-40 or M-41 |
| M-67 | Alerts at 80% of the manifest limit and above; at a hub whose manifest limit is 0 (it blocks all net borrowing) any counted borrow alerts; an unknown hub is logged only (`internal/monitor/catalogue.go` `m67`). No three-window rule and no per-owner rule |
| M-68 | The guardian-key role check is reported as M-66 |
| M-97 | No calendar: an `ActionExecuted` on a listed token at or after its effective time pages |
| M-98 | No page when the hold runs into a priced session |
| Process start | A freeze service that refuses to start stops the whole process, the watcher included (`cmd/monitor/main.go` `run`, `freeze_refused`) |

## Appendix A. Topics and selectors

topic0 computed with `cast sig-event` (Foundry); the reference monitor computes topic0 from the signatures and checks it against this table; the oracle, router, EVK `GovSetHookConfig` and `GovSetCaps` and Reality topics match `alert-fixtures.json` and oracleSystem `internal/reality/events.go`. EVK, Safe and timelock signatures not seen in fixtures must be checked against the deployed ABIs before launch.

| Contract | Event | topic0 |
| --- | --- | --- |
| Oracle | `AdminPriceForced(address,uint128)` | `0x30757dc1fca2eb30c9d5496406ce46c0fdb1c24ff65aab732df54e177dbb485a` |
| Oracle | `AssetThresholdsUpdated(address,uint16,uint16)` | `0x5b89f63daa6fe9a2698e0d301b85a5b129e67611ad591b0bf5f9ba06691d2682` |
| Oracle | `MaxPriceAgeUpdated(uint256,uint256)` | `0x23d7699acdcc135096fefb30738c302da5792f78f39d038c1e7d74fd9c646cb2` |
| Oracle | `AssetMaxPriceAgeUpdated(address,uint40,uint40)` | `0x7df9780894884f29fee1eb650b325a5d647af74b8bf838be5cfcc6702a0cebef` |
| Oracle | `AnchorWindowUpdated(uint256,uint256)` | `0x3f75b78999328f356623255e63c180db46a0f84d5df9197ed0e72bc74f5e9272` |
| Oracle | `KeeperUpdated(address,address)` | `0x53d3703fe259def57584466f32d1b94c30278008c683c21b04501c4966f13a69` |
| Oracle, adapter | `AdminTransferStarted(address,address)` | `0xe5cd1c804f1c9cc6d7009e4c0fb532f0e2d8863524c3323a6b3790c3f80bf25c` |
| Oracle, adapter | `AdminTransferred(address,address)` | `0xf8ccb027dfcd135e000e9d45e6cc2d662578a8825d4c45b5e32e0adf67e79ec6` |
| Oracle | `AssetConfigured(address,uint16,uint16)` | `0xe53dc1b462221a1bc818c5fc11735ac9e7c54becdff88c670f3b8146a365cf90` |
| Oracle | `AssetPaused(address)` | `0x26e4b25da0c1b41ac54f864e3251b2c51f295a05f9430007e1b76290f7727b5f` |
| Oracle | `AssetUnpaused(address)` | `0x7d9c502792f129a6d057ffd31e3238836fd7cc29d2a180086d11002b5499129e` |
| Oracle | `PriceUpdated(address,uint128,uint128,uint40)` | `0xf6c13020076d9ef7d2f465f7e541ac06152cf31b191aa6cb18487c943ef9c325` |
| Oracle | `AnchorRotated(address,uint128,uint128,uint40)` | `0xd281ae4df8e3e0a805a2bd295785570a47b30c5d041c13b88a48ed1513755fb8` |
| Oracle | `PricesRefreshed(address[])` | `0x8d6170102cadbd926f1d56c4c2b37ca73a0ba35a0d93f17cfd8ddf3df16b3d2d` |
| Adapter | `BaseRegistered(address,uint8)` | `0x6396466affe2e0a505e0b37e91e53004763282dd32527feaa31f08b1e063c1c5` |
| Adapter | `BaseUnregistered(address)` | `0x081114066753a4a10716c733da392e5408f0f97a7cbe3c79cbe83f2703856416` |
| Router | `ConfigSet(address,address,address)` | `0x4ac83f39568b63f952374c82351889b07aff4f7e261232a20ba5a2a6d82b9ce0` |
| Router | `ResolvedVaultSet(address,address)` | `0x15beaec71c94ee69b5a824e905ca6d1260da10196b715c38b565b80180f630ce` |
| Router | `FallbackOracleSet(address)` | `0xef21cd88756d665855f56a2652b7eda229d6f3102988a95975e46964d24d478a` |
| Router | `GovernorSet(address,address)` | `0xf31bb200dbf42bb9cecaa49dceb87eae178b024ad3cf2930b4aaac5cb0f96ec0` |
| EVK vault | `GovSetHookConfig(address,uint32)` | `0xabadffb695acdb6863cd1324a91e5c359712b9110a55f9103774e2fb67dedb6a` |
| EVK vault | `GovSetCaps(uint16,uint16)` | `0xadbdcd178dfddc478805a3703b6cf3b72ca5e78ecebacffe1aad03188cc1cbf4` |
| EVK vault | `GovSetLTV(address,uint16,uint16,uint16,uint48,uint32)` | `0xc69392046c26324e9eee913208811542aabcbde6a41ce9ee3b45473b18eb3c76` |
| EVK vault | `GovSetGovernorAdmin(address)` | `0x1c145a4cd16d4148579b0f2296884ac4aa47536e4ef10a32e1cdc0dc3dd20ea4` |
| EVK vault | `GovSetFeeReceiver(address)` | `0x836a1afef2bc89de2cb4713cc8d312fccf2ff835230721c5f41f13374707413a` |
| EVK vault | `GovSetInterestRateModel(address)` | `0xe5f2a795fc5f8baf1b05659293834c88859298226d87422c88624b4c9f4d3a43` |
| EVK vault | `GovSetInterestFee(uint16)` | `0x634a58674e370383703eff32d9d4e4b3d1add94d50e8bcb631b04995d8e47341` |
| EVK vault | `GovSetConfigFlags(uint32)` | `0xe7f84c52c0ef295afe77de8cb30516d6f28d50306f979b45776dd1b619ae5ffc` |
| EVK vault | `GovSetMaxLiquidationDiscount(uint16)` | `0x558a63d245d08220a137de3573129d3921e70e806adccf3a068c4723b9b3322d` |
| EVK vault | `GovSetLiquidationCoolOffTime(uint16)` | `0xdf4edc1d288e7b3306b287d03fd77b2070b8b308c702bf7297f72d928175dfa5` |
| EVK vault | `Borrow(address,uint256)` | `0xcbc04eca7e9da35cb1393a6135a199ca52e450d5e9251cbd99f7847d33a36750` |
| EVK vault | `Repay(address,uint256)` | `0x5c16de4f8b59bd9caf0f49a545f25819a895ed223294290b408242e72a594231` |
| EVK vault | `Liquidate(address,address,address,uint256,uint256)` | `0x8246cc71ab01533b5bebc672a636df812f10637ad720797319d5741d5ebb3962` |
| Governor, P1 | `RoleGranted(bytes32,address,address)` | `0x2f8788117e7eff1d82e926ec794901d17c78024a50270940304540a733656f0d` |
| Governor, P1 | `RoleRevoked(bytes32,address,address)` | `0xf6391f5c32d9c69d2a47ea670b442974b53935d1edc7fd64eb21e047a839171b` |
| Timelock | `CallScheduled(bytes32,uint256,address,uint256,bytes,bytes32,uint256)` | `0x4cf4410cc57040e44862ef0f45f3dd5a5e02db8eb8add648d4b0e236f1d07dca` |
| P1 | `HubSet(address,uint128,uint32,uint16,address,uint8)` | `0xf05267184c961a43e8cc8b59527f042b198b85989a3c92306663d8d563d9e667` |
| P1 | `HubPaused(address,uint40)` | `0x6daa022e515483bc17b401766fce6ac2761200643fc97c7e8831c5338b776658` |
| P1 | `HubUnpaused(address)` | `0xffb3985ed3c4eb13d4f163b46e40be1e11c1c793d3772a0f6f19a31e11555e09` |
| P1 | `DebtCapSet(address,uint256)` | `0x749d7f95e569966089bcabec8590b6dd5e77fe26756f508e8450497c4c86e4b8` |
| P1 | `Denied(address)` | `0xe7d05e27c4cddc4a17e346cc1468f78eb961172691d9eda368c4b9b1c0d8e02f` |
| P1 | `Undenied(address)` | `0xafe6da64505b696cee147976d4b6ac530ac6829d3e65c27169d08cc2cbeae2c2` |
| P1 | `BorrowsCounted(address,uint256,uint256)` | `0x9e281fd962e13a8ba7a7d03087483af6dd15971bd7d14868f1dcc75de1a6fe92` |
| Safe | `ExecutionSuccess(bytes32,uint256)` | `0x442e715f626346e8c54381002da614f62bee8d27386535b2521ec8540898556e` |
| Safe | `AddedOwner(address)` | `0x9465fa0c962cc76958e6373a993326400c1c94f8be2fe3a952adfa7f60b2ea26` |
| Safe | `RemovedOwner(address)` | `0xf8d49fc529812e9a7c5c50e69c20f0dccc0db8fa95c98bc58cc9a4f1c1299eaf` |
| Safe | `ChangedThreshold(uint256)` | `0x610f7ff2b304ae8903c3de74c60c6ab1f7d6226b3f52c5161905bb5ad4039c93` |
| Safe | `EnabledModule(address)` | `0xecdf3a3effea5783a3c4c2140e677577666428d44ed9d474a0b3a4c9943f8440` |
| Safe | `DisabledModule(address)` | `0xaab4fa2b463f581b2b32cb3b7e3b704b9ce37cc209b5fb4d77e593ace4054276` |
| Safe | `ChangedGuard(address)` | `0x1151116914515bc0891ff9047a6cb32cf902546f83066499bcf8ba33d2353fa2` |
| Safe | `ChangedFallbackHandler(address)` | `0x5ac6c46c93c8d0e53714ba3b53db3e7c046da994313d7ed0d192028bc7c228b0` |
| Safe | `ExecutionFromModuleSuccess(address)` | `0x6895c13664aa4f67288b25d7a21d7aaa34916e355fb9b6fae0a139a9085becb8` |
| USDC | `Blacklisted(address)` | `0xffa4e6181777692565cf28528fc88fd1516ea86b56da075235fa575af6a4b855` |
| rToken | `Delisted()` | `0x6023d0e329f777e73a0993e4465e95af019b772f6b22c14a016c0ef822bbf6a8` |
| rToken | `Relisted()` | `0xe2dbbdd619b6b0136b32a045ceb8d5315e24c323f6f4a0edc3b5e262d97ffc15` |
| rToken | `CorporateActionOracleSet(address,address)` | `0xb363a1a680b3bcf3be45111bae8b7d00ea20dc42bf3fa9e7221b83e0e89e16a6` |
| rToken | `UIMultiplierUpdated(uint256,uint256,uint256)` | `0x2205df4534432b2f60654a3fdb48737ffdaf3e9edb1a498bd985bc026b15b055` |
| rToken | `Paused(address)` | `0x62e78cea01bee320cd4e420270b5ea74000d11b0c9f74754ebdbfc544b05a258` |
| rToken | `AccountFrozen(address)` | `0x4f2a367e694e71282f29ab5eaa04c4c0be45ac5bf2ca74fb67068b98bdc2887d` |
| Reality beacon | `Upgraded(address)` | `0xbc7cd75a20ee27fd9adebab32041f755214dbc6bffa90cc0225b39da2e5c2d3b` |
| Reality registry | `ActionUpdated(bytes32,address,bytes32,uint256,bytes32,string,uint8,uint8,bytes)` | `0x47f9e26c91a2cc80890dfdc5f40e1c4107c018f4bb7714957e6667af2ac01b32` |
| Reality registry | `ActionExecuted` | `0x591982a42277a644d20517748e4d15b93fc9dae32684391ac214efe113ebf56b` |
| Reality registry | `ActionCancelled` | `0xe14001e6dc073dcec454ff94a41c0948803bb0696b542ee2890934fc9180417c` |
| Reality registry | `ExpirationDurationUpdated(uint256,uint256)` | `0x0a4412876b8dc706bffee949706fae9dc41d9dedd16615b77894b94ede68fa93` |

| Errors and roles | Value |
| --- | --- |
| `AssetIsPaused(address)` | `0x96b87820` |
| `CircuitBreakerTriggered(address,uint256,uint256)` | `0x249ffe6a` |
| `CumulativeDeviationExceeded(address,uint256,uint256)` | `0x1fe722a1` |
| `AssetAlreadyPaused(address)` | `0xfd4d1cd4` |
| `OnlyKeeperOrAdmin()` | `0xcb7c8c97` |
| `NotPendingAdmin()` | `0x058d9a1b` |
| P1 `LimitExceeded()`, `Paused()`, `Blocked(address)`, `FlashDisabled()` | `0x3261c792`, `0x9e87fac8`, `0x75e91ce7`, `0x85d7994f` |
| EVK `E_OperationDisabled()` | `0x750f8817` |
| `GUARDIAN_ROLE`, `DENYLISTER_ROLE` (P1) | `0x55435dd261a4b9b3364963f7738a7a662ad9c84396d64be3365284bb7f0a5041`, `0x322768a59ff125c97b97e61032dad139a6ca630f408625c2c32dc2f262dc7790` |
| `CAPS_EMERGENCY_ROLE`, `LTV_EMERGENCY_ROLE`, `HOOK_EMERGENCY_ROLE` (keccak of the name; verify at evk-periphery `96b83f8`) | `0x63c206f88dfe835408c4d0a05b023c1a3d796c1f9d8136eb42612d21a98cdada`, `0x0ee15ff728af848bb6b800e6994570cc612892773bb0b8ddbcad181a431bda20`, `0x6d27321c8241b2f568cfa0ad73007fb312b79f68b63d2548d229ce726ffa77e7` |
