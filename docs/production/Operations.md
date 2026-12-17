# Operations: roles and keys, launch, on-call and runbooks (Arbitrum v2)

This document tells the production team how to run Poppie v2 on Arbitrum: who holds each role and key, what to check before launch, how to launch, how to staff on-call, and what to do in each incident. It turns the launch-readiness work in POP-18 into recommendations. Each one gives a reason and the evidence behind it. The design it operates is `../zeroContracts/Design.md` (D1–D21) plus P1 from `../peripheralContracts/Design.md`. Alert codes and the D21 automated freeze are specified in `Monitor.md`, keeper behaviour in `Keeper.md`, and parameter values in `Parameters.md`.

**Status:** guideline for the production build. Reference implementation: poppieOracle `script/arbitrum/` (test-instance tooling: `c-stage.sh`, `c-check.sh`, `seed-prices.py`, `reality-open-actions.py`, `reality-api-snapshot.py`, `tenderly-safe-presign.py`), oracleSystem branch `v2` at `66de8c1` (keeper, `cmd/halt`, `infra/`), and test instance C (`../arbitrumTest/Instances.md`). None of these ship as-is.

## 1. Scope and posture

- **In scope:** Arbitrum One, one USDC hub (the Reality hub, D20), the audited v1 `PoppieEulerOracle` and `PoppieEulerAdapter` (tag `v1-bsc`), P1 `HubGuard` on the hub (D19 amended), stock Euler (EVK, EulerRouter, `GovernorAccessControlEmergency`, `CapRiskSteward`, optional Earn), Safes, and the production keeper and monitor.
- **Not in scope:** BSC. liteUi's `emergency-runbook.md` and `production-launch-checklist.md` are **BSC only**. This document reuses their structure, not their contents: BSC's governance, oracle version and keeper differ.
- **Posture:** every on-chain write in this document is done by a person, except the D21 automated freeze (tighten only). Values and thresholds below are recommendations with a method. Where we could not test against a real third party (production KMS, real second-source vendors, Reality's notices), we give our best judgement and mark what to confirm.
- **Reference tooling is not production.** oracleSystem and liteUi are test tooling (POP-77, POP-78). Where a runbook step depends on the reference keeper, it cites the file so the production keeper can match it, and says when production should provide better tooling.
- **Alert IDs:** runbooks name triggers as `M-x (description)`. The real IDs come from `Monitor.md`. Keeper codes (for example `reality_delisted`) are the reference keeper's `error_kind` values.

## 2. Role and key layout (recommended)

### 2.1 Roles

Names of people and Safes are left to production. "Freeze service" is the D21 automated freeze in the monitor.

| Role | Contract and power | Holder type | Threshold or control (recommended) | Where the key lives |
| --- | --- | --- | --- | --- |
| Oracle admin | `PoppieEulerOracle.admin`: `adminSetPrice`, `configureAssets`, thresholds, staleness, `setKeeper`, `pauseAssets`, `transferAdmin`. Unbounded (R10, D13) | **Oracle Safe** | Recommended 3-of-5, no signer shared with `MS_OPS`, signers in at least two time zones (`Parameters.md`, section 8). BSC runs 2-of-3; D21's automated freeze covers the slower signing | One hardware wallet per owner |
| Adapter admin | `PoppieEulerAdapter.admin`: `registerBase`, `unregisterBase`, `transferAdmin` | `MS_OPS` | 3-of-5 (Design.md, "How to read the controls") | Hardware wallets |
| Router governor | EulerRouter: `govSetConfig`, `govSetResolvedVault`, `transferGovernance`. No timelock (D12) | `MS_OPS` | 3-of-5 | Hardware wallets |
| Vault governance | Every governance function of the hub and escrows, through `GovernorAccessControlEmergency`; also the governor's role admin | `MS_OPS` | 3-of-5, instant (D12; see open question 1) | Hardware wallets |
| `CAPS_EMERGENCY_ROLE` | Lower supply or borrow caps only | Human emergency key **and** freeze service | Human: a 1-of-N "Emergency Safe" of on-call staff. Freeze service: one KMS key | Hardware wallets; KMS HSM |
| `LTV_EMERGENCY_ROLE` | Lower a borrow LTV only | Human emergency key only | 1-of-N Emergency Safe. **Never** the freeze service (D21: LTV cuts are never automated) | Hardware wallets |
| `HOOK_EMERGENCY_ROLE` | Disable all operations on a vault (blocks repay and liquidation) | Human emergency key only | 1-of-N Emergency Safe. **Never** the freeze service (D21) | Hardware wallets |
| Cap steward | `CapRiskSteward`: raise or lower caps within `MAX_ADJUST_FACTOR` per `CHARGE_INTERVAL`; IRMs from Euler's factory | Risk engine service key | One KMS key; factor and interval: `Parameters.md` | KMS HSM |
| P1 `DEFAULT_ADMIN_ROLE` | `setHub`, `unpause`, `setDebtCap`, grant and revoke P1 roles | `MS_OPS` | 3-of-5 | Hardware wallets |
| P1 `GUARDIAN_ROLE` | `pause(hub, duration)`, renewable, each ≤ `maxPauseDuration` | Freeze service **and** Emergency Safe | As above | KMS HSM; hardware wallets |
| P1 `DENYLISTER_ROLE` | Add or remove addresses on P1's borrow denylist | **Unassigned** at launch | Screening is out of scope (POP-55). The config check asserts no holder | — |
| Keeper | `PoppieEulerOracle.keeper`: `keeperPushPrices`, `pauseAssets` | Keeper service | **One active key, one running process** (D14). Plus one pre-provisioned standby key, never running (section 2.3) | KMS HSM, secp256k1 |
| D21 pause path | Keeper key `pauseAssets` on request of the freeze service | Keeper service (single writer of the keeper nonce) | The freeze service has no access to the keeper key. It calls an authenticated emergency-pause endpoint on the keeper service that preempts scheduled pushes (Monitor.md) | — |
| Deployer | Creates vaults and escrows, makes seed deposits, then holds **nothing** | Deployment key | Renounces every role before launch; the check script asserts it | KMS HSM via `script/arbitrum/signer.sh --gcp` (POP-110). Never a raw key (`ALLOW_ENV_KEY` must not be set) |
| Reserve | Holds the loss reserve; repays bad debt (`repay(amount, account)`) | **Reserve Safe** | 3-of-5: it holds funds | Hardware wallets |
| Earn owner, curator | Earn caps, queues, allocation (only if Earn launches, POP-43) | `MS_OPS` | 3-of-5 | Hardware wallets |
| Fee receiver | Hub `feeReceiver`. Unset sends 100% of the interest fee to Euler (D2) | Reserve Safe or a treasury Safe | — | — |
| Reality notice receiver | Not on-chain: receives Reality's integration-partner upgrade notices (RE-21) | A shared channel that reaches the rota | Not one person | — |

Why a 1-of-N Emergency Safe for the human emergency roles: the roles can only tighten (B1, verified with Euler's factory-deployed governor in `../arbitrumTest/TenderlyAnalysis.md`, "POP-14"), so a low threshold costs at most a denial of service. A Safe lets on-call staff change by `swapOwner` without re-granting roles on the governor and P1.

### 2.2 Separation rules

| Rule | Why |
| --- | --- |
| **No owner of the Oracle Safe is an owner of `MS_OPS`** | Design.md, "Poppie contracts": kept separate so a compromise of one does not give the other's powers. With both, an attacker sets any price and repoints routes or unpauses P1 |
| **No Oracle Safe owner can sign with the keeper key**, alone or through GCP IAM | D21 relies on a paused asset staying paused against a compromised Oracle Safe: unpausing needs a keeper push within the breaker of the admin price (`src/PoppieEulerOracle.sol:95-114`; fork-verified on C, 2026-12-11). Whoever holds both can re-seed and push. Keep the keeper project's IAM admins off the Oracle Safe, or require two-person approval for IAM changes |
| **The freeze service holds only tighten-only roles:** P1 `GUARDIAN_ROLE`, `CAPS_EMERGENCY_ROLE`, and the right to request a keeper `pauseAssets` | D21: LTV cuts, the all-ops disable, and any unpause or raise are never automated |
| **The freeze service's keys are not the keeper key and not in the keeper's service account** | A compromise of the keeper service must not also give the guardian pause, and the reverse. Use a separate service account and key ring (ideally a separate GCP project) |
| **One process per keeper key** (D14) | Two processes on one key race the nonce. Failover is `setKeeper` to the standby key (runbook R4) |
| **The deployer holds no role after launch** | Design.md, "Back-end keys". The check script reads every role and diffs it |
| **The cap steward key is not an emergency key** | One raises within bounds, the other tightens. Splitting them keeps a stolen key to one direction |
| **P1 denylister unassigned** | Screening is out of scope (POP-55). An assigned key could block chosen borrowers |
| **Owners sign on their own hardware wallet and check the Safe transaction hash on the device** | Bybit 2025 (Design.md, "Why these metrics"): signers were deceived through their signing interface. Every batch also passes the decoded, simulated review (section 5.4) |
| **Safes use `MultiSendCallOnly`; no `delegatecall` from Poppie Safes** | `tenderly-safe-presign.py` simulates through `MultiSendCallOnly` (Safe 1.4.1 canonical). A delegatecall batch can change the Safe itself |

### 2.3 Key custody and infrastructure

- **Keeper key:** Google Cloud KMS, HSM protection, `EC_SIGN_SECP256K1_SHA256` (D14). Apply the full hardening in oracleSystem `infra/README.md`, "Security hardening (prod)": the IAM role split, deny policies on key-version create, destroy and restore, VPC Service Controls, the HSM-only and secp256k1-only org constraints, no service-account keys, and audit logs with alerts on KMS tamper attempts.
  - **The BSC production stack runs without this hardening.** `infra/Pulumi.prod.yaml` leaves `projectNumber` and `orgId` commented out ("disabled — requires org-level service account auth"). The Arbitrum production project must enable it (POP-110 phase 1, "Org hardening").
  - **Pre-provision the standby keeper key.** The deny policy blocks `cryptoKeyVersions.create` for every principal. Creating a key version during an incident means removing the deny policy through Pulumi with hardware-key 2FA (`infra/README.md`, "Rotating the keeper key"). That is too slow for failover. So create a standby key (or version) at setup, with the same IAM, fund its address, and record it as "standby, never running". Failover is then only a `setKeeper` (R4). After a failover, provision the next standby with the deny-policy procedure.
  - Per-signature timeout: `POPPIE_KMS_SIGN_TIMEOUT`, default 15 s in the reference keeper (KEEP-9).
- **Freeze service and cap steward keys:** KMS HSM, each in its own service account, IAM limited to that service.
- **Safe owners:** one hardware wallet per person, seed backed up offline. No browser-only owners. Post-quantum owners later (`../pq/SafeOwners.md`, POP-110).
- **Gas:** every service key needs ETH. Recommended floor 0.01 ETH and warning 0.05 ETH for the keeper (`Parameters.md`, section 6; the reference uses 0.005 / 0.02, oracleSystem `pkg/chains/arbitrum.go:25-26`). Apply the same floor and warning to the freeze service key and the standby keeper key. **A freeze key with no ETH cannot freeze**, so alert on its balance at page level.
- **Records:** keep `deployments/arbitrum-prod.json` (`roles`) and the monitor's expected-address list in step with every change (`../pq/RotationRunbook.md`, "After any rotation").

## 3. Recommended pre-launch checklist

These replace the POP-18 gate. Each is a recommendation with its reason. The production team decides which ones it treats as blocking. We recommend treating all of them as blocking except item 9, which depends on the counsel decision in section 6.

| # | Check | Why and evidence |
| --- | --- | --- |
| 1 | **Exit route evidence per listed name.** RFQ active in Reality's public limits API (`script/arbitrum/reality-api-snapshot.py` exits 2 if a listed name is inactive); no publicly traded partnerships (rUSO, RE-21); no open registry action past its effective time (`script/arbitrum/reality-open-actions.py`, flags `LISTED PAST DUP`); `isDelisted()` false | Listing rule in `../issuerResearch/Reality.md`. One-transaction liquidation plus RFQ sale passes in simulation (`../arbitrumTest/TenderlyAnalysis.md`, POP-70 item 4). Still unproven: a third-party quote at the per-trade maximum (POP-107). Record that gap if launching anyway |
| 2 | **Parameters set, each with its rationale recorded:** per-name LTVs and supply caps, hub borrow cap, P1 hourly limit and window, breaker and cumulative cap, `maxPriceAge`, anchor window, max liquidation discount, IRM, interest fee, steward factor and interval, `maxPauseDuration` and `maxFeeBps` (immutable in P1; fixed before its audit) | `Parameters.md` gives the method. Caps come from RFQ depth and the payout float (TenderlyAnalysis, "POP-43") |
| 3 | **The config check passes with no differences.** The expected state is the deployment manifest `deployments/arbitrum-prod.json`, kept under review, and `script-lending/CheckConfig.s.sol` diffs it against the chain (the manifest is its input, not its output; `STRICT=1` also fails on any null value). At least: oracle and adapter byte-identical to the shanghai build of `v1-bsc` (A8); every route points to the Poppie adapter; no rToken registered as a resolved vault (PATH-2); escrows from Euler's factory; P1 is the hub's hook with the expected ops and **never repay (128) or liquidation (2048)**; P1 `setHub` configured and not paused; **every escrow's hook config is `(address(0), OP_SKIM)`**, i.e. `(0x0, 32)`; the fee receiver set on the hub; every supply cap finite (raw 0 means unlimited in EVK; a closed cap is raw 1, which decodes to 0); every role holder as in section 2.1, the deployer holding nothing, the denylister unassigned | POP-14; Design.md, "Listing" and "Before the second hub". Instance C stage S1 is the live reference: hub on P1 ops 20579, 89/89 escrows on the stock skim block (`../arbitrumTest/Instances.md`) |
| 4 | **Stock-Euler behaviour checks B1–B7 rerun on the governor actually deployed** | `tenderly-gov-checks.py` passed 11 cases on Euler's factory-deployed governor. The factory refuses delays under 1 day, which conflicts with D12 (open question 1); rerun on whichever governor is deployed |
| 5 | **Keeper prices from real vendors with D11 enforced.** A real second source (not the echo); the keeper refuses to start with none (`no_second_sources`, oracleSystem `pkg/pushv2/module.go`); tolerance calibrated per session; real Chainlink Data Streams entitlement for every listed feed (POP-106); several RPC providers; sequencer gate on; `isDelisted()` read every run; one active key, standby provisioned | D11 amended 2026-12-11; `Keeper.md`. Instance C's second source is an echo, so the gate has never checked anything in testing (`../arbitrumTest/Runbook.md`, "Known limits") |
| 6 | **Monitor page-level alerts live and tested; D21 freeze live and staged.** The freeze service holds its roles and ETH. The intent registry works. Every security alert has been fired on a fork from the 18 staged events (`script/arbitrum/tenderly-alert-fixtures.py`) and reached the rota | With no timelocks and no P3–P5, these alerts are the only defence against a compromised key (POP-50, triage review 2026-12-02) |
| 7 | **Runbooks rehearsed on a fork or Tenderly VNet, results recorded:** full-wipe recovery (about 12M gas at 500 names; record the gas breakdown); keeper failover to the standby key; Reality delisting wind-down (impersonate Reality's admin Safe `0xE656…BcBB`, call `delist()`, RE-20); P1 pause and unpause; all-ops disable and P1 re-install; reserve repay; a D21 false positive and its recovery. Record each drill's time to freeze (R8) | POP-18 Tenderly suggestions; Design.md, "If an address is compromised" |
| 8 | **P1 audit findings closed** (POP-100, POP-33) | P1 is in the borrow path at launch (D19 amended) |
| 9 | **Counsel's position recorded** on the items in section 6 | POP-55 |
| 10 | **Reality notice receiver named and sent to Reality's BD contact** | Reality sends integration partners upgrade notices, typically a month ahead, without formal onboarding (RE-21) |
| 11 | **Pre-built batches generated and simulated** from each Safe against current state (section 5.5) | POP-14 "Recovery batches"; A4 |
| 12 | **On-call rota staffed and paging tested end to end** (section 5) | D6, D13: gap fixes land only when the Oracle Safe signs |
| 13 | **Key holders recorded** (POP-50) and the hardening in section 2.3 applied | POP-50 "Still to record" |
| 14 | **Loss reserve funded** to the R3 target, and depositor disclosures published (section 6.3) | Design.md, "Loss reserve" |

## 4. Launch execution sequence

Run every step first on an Arbitrum fork end to end (POP-14), then live. Every Safe step follows section 5.4.

1. **Deploy** with the deployer KMS key: oracle and adapter (byte-check against `v1-bsc`), the USDC/USD `FixedRateOracle`, EulerRouter, the Reality hub's kink IRM from Euler's factory, the Reality hub (EVK factory), `GovernorAccessControlEmergency` (see open question 1), `CapRiskSteward`, P1 `HubGuard` (constructor: EVC, eVault factory, Chainalysis oracle `0x40C57923924B5c5c5455c48D93317139ADDaC8fb`, `maxFeeBps`, `maxPauseDuration`, admin), and Earn only if POP-43 decides to launch with it.
2. **Configure the hub** while the deployer is still its governor: IRM, interest fee, max liquidation discount, `CFG_DONT_SOCIALIZE_DEBT`, `setFeeReceiver`, small finite caps. P1 `setHub(hub, limit, window, 0, address(0), FLASH_OFF)`. Then `hub.setHookConfig(P1, ops)`. **Configure first, then hook** (instance C's install order): on a hub P1 does not know, every borrow and flash loan reverts `NotHub`.
3. **Create the escrows** (deployer, from Euler's factory, one per name), make the seed deposits, set `setHookConfig(address(0), OP_SKIM)` on each (EVK vaults start with every operation disabled), and set a closed supply cap (raw 1).
4. **Hand roles to the Safes** (keeper slot first, while the deployer is still oracle admin):
   - oracle `setKeeper(active keeper KMS address)`; oracle `transferAdmin(Oracle Safe)`, then the Oracle Safe calls `acceptAdmin()`;
   - adapter `transferAdmin(MS_OPS)`, then `MS_OPS` accepts;
   - router `transferGovernance(MS_OPS)`;
   - hub and every escrow `setGovernorAdmin(governor)`;
   - governor: `MS_OPS` gets every governance role and the role admin; `CAPS_EMERGENCY_ROLE` to the Emergency Safe and the freeze service; `LTV_EMERGENCY_ROLE` and `HOOK_EMERGENCY_ROLE` to the Emergency Safe only; `setCaps` to the steward;
   - P1: `GUARDIAN_ROLE` to the freeze service and the Emergency Safe; `DEFAULT_ADMIN_ROLE` to `MS_OPS` (if the deployer was the constructor admin, it then renounces);
   - Earn owner and curator to `MS_OPS`, if deployed;
   - the deployer renounces everything left.
5. **Run the check script.** It must report no differences (checklist item 3).
6. **List the names in batches.** For each batch (Design.md, "Listing"):
   1. Run the config check and the Reality listing checks (checklist item 1).
   2. **Oracle Safe:** `configureAssets(assets, breakers, cumulativeCaps)`. About 14.9M gas for 500 assets in one transaction (TenderlyAnalysis, "Listing gas").
   3. **Register seed intents** with the monitor (section 5.6), then **Oracle Safe:** `adminSetPrice` for each name. About 11.8M gas for 500. Seed in a priced session, from live Data Streams per session, cross-checked against a second source, as `script/arbitrum/seed-prices.py` does. Price per raw token = equity × `uiMultiplier()` / 1e18, 18 decimals.
   4. Confirm the keeper's next push lands for each name (no `guard_skip`).
   5. **`MS_OPS`:** adapter `registerBase(token, 18)`; router `govSetConfig(token, USD, adapter)`; router `govSetResolvedVault(escrow, true)`; hub `setLTV(escrow, borrowLTV, liqLTV, 0)` at half the band ceiling; escrow `setCaps` to small finite launch caps.
   6. Each transaction must fit Arbitrum's 32M gas limit. At 500 names the configure step is **at least four transactions per hub**: the oracle call (14.9M), the router (about 25M), and `setLTV` at about 92k per new entry (about 46M), split into two of at most about 320 entries. At launch size (about 83 names) every step fits one transaction.
7. **Open with small caps, then raise.** Raise supply caps and LTVs in steps only while the monitor stays clean: no page-level alert in the last 7 days, R1–R10 below 80% of target, exit-route reads unchanged. Policy limits: LTV raises ≤ 3 points per change and once per asset per week; borrow-cap headroom raised daily by the steward (Design.md, "Risk limits"). Values and pace: `Parameters.md`.
8. **Record** the deployment in `deployments/arbitrum-prod.json` (addresses, block, commit) and in the monitor's expected-address list. A later planned change updates the manifest first; rerun the check script after it.

## 5. On-call practice

### 5.1 What the rota covers

| Duty | When | Who must be reachable |
| --- | --- | --- |
| Security pages (D21 fired, unmatched `AdminPriceForced`, control changes, KMS tamper, Reality control changes) | 24/7 | Incident lead, one Emergency Safe owner, Oracle Safe threshold, and a path to `MS_OPS` threshold within 1 h |
| Gap fixes (`adminSetPrice`) | Priced sessions: 04:00–20:00 ET weekdays (the sessions a second source covers today, D11) | Oracle Safe threshold, plus one spare |
| Keeper and vendor pages (skips, halt latch, second sources down, Data Streams down) | Priced sessions; low-severity outside | Keeper operator |
| Reality notices and registry anomalies | Business hours; pages 24/7 | Incident lead |
| Daily risk batch (`MS_OPS`) | Business hours | `MS_OPS` threshold |

### 5.2 Sizing the rota from gap frequency

Gaps beyond the breaker leave a name stale until the Oracle Safe signs (D6, D13). They cluster at Monday opens, after earnings, and when the first priced session of the day opens after a stale night. Method:

1. **Measure** how often a gap exceeds the breaker per name and session. Sources: the instance C soak (POP-98 section 6; not yet run, and test vendors only), and a replay of historical Data Streams or Candlestick API bars (`../arbitrumTest/Runbook.md`, "Candlestick API") against the proposed breakers in `Parameters.md`.
2. **Count** the expected `adminSetPrice` batches per week and their timing: earnings dates for listed names (from the corporate-action calendar), Monday 04:00 ET, and daily 04:00 ET opens.
3. **Staff** so that the Oracle Safe threshold plus one spare is reachable within the response target in every priced-session hour. With 16 priced hours per weekday, that needs signers in at least two time zones. One batch can fix many names, so the load is in events, not names.
4. **Review** the count monthly and after each earnings season.

### 5.3 Response targets (recommended starting values)

Calibrate them with drills (R8) and the soak. `T_freeze` itself is met by the automated freeze, in seconds.

| Event | Acknowledge | Act |
| --- | --- | --- |
| Security page | 5 min, 24/7 | Real or false positive decided within 30 min |
| Gap fix, regular hours | 10 min | `adminSetPrice` landed within 30 min (one keeper cycle). Stale holders cannot be liquidated meanwhile |
| Gap fix, extended hours | 15 min | Within 60 min |
| Keeper halt latch or every name skipped | 10 min in priced sessions | Cause found within 30 min |
| Bad debt on an account | Same business day | Reserve repays within 24 h: until then the hub's share price overstates its assets (Design.md, "Loss reserve") |
| Reality upgrade notice | 1 business day | Review and fork rehearsal done before the upgrade date |

### 5.4 Signing practice for every Safe batch

Every Oracle Safe, `MS_OPS`, Emergency Safe and reserve Safe transaction:

1. Start from a pre-built template (section 5.5) or a script's output, never hand-typed calldata.
2. **Simulate from the Safe's address against current state** with `script/arbitrum/tenderly-safe-presign.py --safe <SAFE> --batch calls.json`. It runs the real Safe path (`execTransaction` → `MultiSendCallOnly` → targets) and prints the decoded inner calls, events, storage changes per contract and gas, and names the failing inner call on a revert (`GS013 = inner call N reverted: …`). Check all four before the first signature. Use the personal Tenderly project the team assigns (testing used `getty/poppie`; `gfxlabs/poppie` ran out of quota).
3. For any `adminSetPrice`, **register the intent with the monitor first** (section 5.6).
4. Each signer checks the decoded calls and the Safe transaction hash on their own hardware wallet.
5. Execute, then run the read-back named in the runbook. Confirm the monitor's alert fired for the call. Record the incident or change.

### 5.5 Pre-built batches

Generate these from the deployment record, regenerate on every listing change, and simulate each one weekly against current state:

- `adminSetPrice` per name (template; the price is filled at use);
- full-wipe re-seed: `adminSetPrice` for every listed name (about 12M gas at 500);
- `pauseAssets(all listed names)` from the Oracle Safe. **One already-paused asset reverts the whole call** (`AssetAlreadyPaused`), so the generator must read `getAssetConfig` and leave paused names out;
- Oracle Safe `setKeeper(standby keeper)`;
- `MS_OPS` P1 `unpause(hub)`, and P1 re-install `hub.setHookConfig(P1, ops)`;
- Emergency Safe: hub borrow cap to current borrows; each escrow's supply cap to current supply; borrow LTV to 0 per name;
- reserve Safe: USDC `approve(hub, amount)` plus hub `repay(amount, account)`.

### 5.6 Registering intents with the monitor (D21)

Under D21 the freeze service pauses an asset when an `AdminPriceForced` matches no registered intent, or deviates from the keeper's market reference (primary plus second source) by more than the stock-gate tolerance. So:

- **Register every `adminSetPrice` before signing**: asset, price, Safe transaction hash, expiry. This covers gap fixes, listing seeds and full-wipe re-seeds.
- A legitimate price far from the market reference (for example during a trading halt) is paused even when registered. If such writes are needed, `Monitor.md` must define an explicit override. To confirm with Monitor.md.
- **Planned control changes also fire D21.** `setKeeper`, threshold or staleness widening, router or adapter changes and hook changes pause P1 on every hub. Either the monitor accepts pre-registered control-change intents, or each planned change is followed by an `MS_OPS` `unpause` after verification. Recommendation: support intents for control changes in the monitor, so a planned keeper failover does not stop borrowing. To confirm with Monitor.md.

### 5.7 Reality's upgrade notices

- **Receiver:** a shared mailbox or channel that pages the rota, with at least three members. Send it to Reality's BD contact (Bryan Vong, RE-21). Ask Reality to send delisting and merger notices to the same channel (open question 7).
- **On each notice:** open a ticket with an owner. Get the new implementation's address and source; check it is verified; diff it against the reviewed implementation; read any audit report; rehearse the upgrade on a VNet as Reality's beacon Safe (`0x7fD7…4fdc`), with a keeper run, a split and `script/arbitrum/rfq-liquidation-fork.py`; check escrow balances are unchanged across it (the 2026-10-17 upgrade changed balances on 18 tokens, RE-3). Prepare the keeper change that accepts the new implementation (R8), ready to ship when the upgrade lands.

### 5.8 Drills

Monthly on a fork: a D21 false positive (R3) and a gap fix (R1). Quarterly: full-wipe recovery (R2), keeper failover (R4), and a delisting wind-down (R9). Record each drill's time from alert to freeze (R8 metric).

## 6. Legal and compliance guidelines

Sanctions screening, account freezes and claims response are **out of scope at launch** (D17, POP-55). These are recommendations to take to counsel, not legal advice.

### 6.1 What is in place on-chain regardless

- **P1 screens every `borrow`:** the borrower's EVC owner and the receiver are checked against the Chainalysis oracle and P1's denylist. This cannot be switched off in P1's code (POP-55 correction, 2026-12-10). Lenders are screened only if deposit and mint are hooked: instance C hooks them (ops 20579); ops 20544 would not.
- Issuer tokens and USDC apply their own lists: every rToken transfer checks Reality's sanctions list on both sides (RE-20), and Circle's USDC blacklist blocks listed addresses.
- Nothing can freeze, seize or return one account's funds (Design.md, "What this design cannot do").

### 6.2 Questions for counsel

1. Is launching with on-chain screening only on `borrow` (P1), plus app and SDK screening and the issuer and USDC lists, acceptable? Should P1's borrow screening stay always on, or gain an off switch before its audit scope is frozen (POP-100)? Does lender screening (ops 20579 vs 20544) change the answer? (The more Poppie can block, the more it may be expected to block.)
2. Should an account-freeze power exist at all (P2, parked)?
3. How should Poppie respond to court orders and claims like the Kelp/Aave case, given that it cannot seize or return funds?
4. Is offering lending against unregistered securities sold only to non-US persons permissible, and what geo-blocking is required (RE-12)?
5. Are the disclosures in 6.3 sufficient?
6. Tax treatment of dividends forgone or withheld while deposited.

**Recommended gate:** take the narrow split proposed in POP-55. Counsel's sign-off on questions 1 and 5 gates launch; 2, 3, 4 (beyond geo-blocking) and 6 follow.

### 6.3 Recommended depositor disclosures

- **Reality dividends are forgone or withheld while deposited.** Dividends go to the depositor through Merkl's tracing of *supported* protocols. Poppie's escrows are not supported, so dividends on deposited rTokens are withheld. For the promise that withheld dividends are "held, not forfeited", **cite Reality's Dividends & Claiming page, not Merkl**: Merkl's partnership article does not repeat it (RE-20). Entitlement follows the holder at the record date, so a liquidation before it moves the entitlement (Reality.md, listing rule).
- **Prices drop on the ex-date and do not recover.** Cash and stock dividends are not reflected in the multiplier, so collateral value falls by the dividend on the ex-date, which can make a position liquidatable.
- **Delistings:** a delisted rToken is worthless in the escrow while Reality pays holders in stables elsewhere. Poppie winds a name down before the flag where it can (R9).
- **[Policy] controls are promises, not guarantees** (Design.md, "How to read the controls"): sessions priced, pause windows, the origination fee, caps and LTV ceilings by policy, response times.
- **P1 borrow screening is always on**, so a borrower or receiver on the Chainalysis list or P1's denylist cannot borrow.
- **Stale prices freeze positions:** overnight and at weekends names are not priced, so borrow, withdraw (with debt) and liquidation revert until the next priced session (Design.md, "Expectations for integrators").

## 7. Runbooks

### Conventions

```sh
export R=$ARB_RPC
export ORACLE=0x… ADAPTER=0x… ROUTER=0x… HUB=0x… P1=0x… GOV=0x… USDC=0xaf88d065e77c8cC2239327C5EDb3A432268e5831
export ORACLE_SAFE=0x… MS_OPS=0x… EMERGENCY_SAFE=0x… RESERVE_SAFE=0x…
```

- **Safe steps** follow section 5.4. Build calldata with `cast calldata`, propose it from the owning Safe, simulate, sign, execute, read back.
- **Governor calls** (vault governance through `GovernorAccessControlEmergency`, from `MS_OPS` or the Emergency Safe): send to `$GOV` the inner calldata with the target vault's address appended (20 bytes, no `0x`), as in `tenderly-gov-checks.py`: `DATA=$(cast calldata "setCaps(uint16,uint16)" $S $B)${VAULT#0x}`.
- **Prices** are 18-decimal USD per raw token: equity × `uiMultiplier()` / 1e18 for Reality.
- **Caps** are `AmountCap` encoded: `10^(raw & 63) × (raw >> 6) / 100`. Raw 0 means unlimited; raw 1 means zero.
- **Order for any compromise:** rotate from the top of the trust chain down: Safe owners, oracle and adapter admin, router and governor, keeper, then re-seed (`../pq/RotationRunbook.md`, "Order of operations").

### R1. Gap fix with `adminSetPrice`

- **Trigger:** `M-x (name rejected by the breaker in a priced session)`; keeper `guard_skip` on two runs; a name stale while its market is open.
- **Goal:** the name prices at market again.
- **Who:** Oracle Safe.
- **Steps:**
  1. Confirm the move is real: Data Streams and the second source agree on the equity price, and there is no pending split or multiplier event (otherwise R10 or R11).
  2. Compute the price: equity × `uiMultiplier()` read at a recent block.
  3. Register the intent (section 5.6).
  4. `cast calldata "adminSetPrice(address,uint128)" $ASSET $PRICE`, batched across every gapped name, to `$ORACLE`. Simulate, sign, execute.
- **Verify:** `getAssetConfig(asset)` shows the new `lastPrice` and a fresh `lastPriceTimestamp`; no D21 pause fired; the keeper's next push lands without `CircuitBreakerTriggered`.

### R2. Full-wipe recovery and re-seed after a pause

- **Trigger:** `M-x (keeper pauseAssets)`, `M-x (AssetPaused, many names)`; keeper `operator_hold_set` (Error, once) then `operator_hold` (planned skip) on each paused name: the keeper holds any oracle-paused name until released (oracleSystem `5ba9cda`).
- **Goal:** every paused name priced and unpaused.
- **How unpausing works:** there is **no `unpauseAssets`** in `PoppieEulerOracle`. `pauseAssets` zeroes the price and anchor. `adminSetPrice` on a paused asset sets a price but leaves it paused (`getPrice` still reverts `AssetIsPaused`). The next keeper push within the breaker of that price unpauses it and emits `AssetUnpaused` (`src/PoppieEulerOracle.sol:110-114`). The keeper makes that push only after a person releases its hold on the name.
- **Who:** Oracle Safe; keeper operator.
- **Steps:**
  1. Find the cause. If the keeper key paused without a D21 request, it may be compromised: do R4 **first**, or the attacker pauses again.
  2. Leave out names held for issuer reasons (split pending, delisted, Reality trips). Re-seed them once resolved.
  3. Compute prices as for a listing seed (`seed-prices.py` method). Do it in a priced session, close to a keeper run, so the push is within the breaker.
  4. Register every intent, then fill the pre-built re-seed batch: `adminSetPrice` per name. About 12M gas at 500 names; one transaction fits Arbitrum's 32M. Simulate, sign, execute.
  5. Release each name's keeper hold: `keeper-state clear-hold <symbol>` (reference tool; production: its operator tool, `Keeper.md` K-55). Then trigger a keeper run (or wait for the next); its push unpauses the asset, and the keeper drops the released hold once it sees the asset unpaused.
- **Verify:** an `AssetUnpaused` for every paused name; `getAssetConfig` shows `paused = false`; `getPrice` and a router quote succeed. Any name whose push tripped the breaker: redo step 4 for it.

### R3. D21 freeze response and recovery

- **Trigger:** `M-x (unmatched or deviating AdminPriceForced)` followed by a keeper `pauseAssets(asset)`; or `M-x (control change)` followed by P1 `HubPaused` on every hub (and a borrow-cap freeze if P1 is not the hook).
- **Goal:** decide real or false positive; restore only when control is confirmed.
- **Who:** incident lead; Oracle Safe; `MS_OPS`.
- **Steps:**
  1. Do not unpause anything yet. The asset pause holds against the Oracle Safe: an admin re-price does not unpause, and a keeper push at market then reverts `CircuitBreakerTriggered` against the attacker's price (fork-verified on C, 2026-12-11).
  2. Identify the triggering transaction: which Safe or key, who signed, whether a planned change exists (Safe queue, intent registry, change log).
  3. **False positive** (planned change, intent missing or mistyped, or a stale market reference):
     - asset pause: re-register the intent and re-seed with R2;
     - hub pause: after checking the control change matches the plan, `MS_OPS` calls `cast calldata "unpause(address)" $HUB` to `$P1` (and raises the borrow cap back if the freeze service lowered it);
     - record why it fired and fix the cause (process or monitor).
  4. **Real:** treat as R5 (Oracle Safe) or R6 (`MS_OPS`), or R4 for keeper-related changes. Keep every pause in place and renew the P1 pause before `pausedUntil` (R15).
- **Verify:** the asset is unpaused at market (R2) or P1 `cfg(hub)` shows `pausedUntil` in the past; the monitor is clean.
- **Limits:** D21 cannot stop an atomic attack inside the Oracle Safe's own transaction; that is bounded by the P1 hourly limit (R2 metric). While P1 is paused, the hub's flash loans are blocked too; they are off at launch anyway (Monitor.md, section 5).

### R4. Keeper key compromise or failover

- **Trigger:** `M-x (KMS signing by an unexpected principal)`, `M-x (keeper transaction not from the keeper service)`, `M-x (keeper pauseAssets with no D21 request)`, keeper-address mismatch in the keeper's preflight, or a keeper outage that a restart does not fix.
- **Goal:** the standby key holds the keeper slot; exactly one process runs.
- **Who:** keeper operator; Oracle Safe.
- **Steps:**
  1. Stop the keeper service (pause the scheduler, or scale to zero). With the reference keeper, also `halt trip "keeper failover"` (R7).
  2. If compromise is suspected, disable the push service account: `gcloud iam service-accounts disable <push SA>`. This stops all signing at once (oracleSystem `infra/README.md`).
  3. Check the standby key's address (`go run ./cmd/keeper-address <key version>`) and balance (≥ 0.02 ETH).
  4. Register the planned `setKeeper` with the monitor, or plan the `MS_OPS` P1 unpause it triggers (section 5.6).
  5. Oracle Safe: `cast calldata "setKeeper(address)" $STANDBY` to `$ORACLE`. Simulate, sign, execute.
  6. Point the service at the standby key, `halt clear`, start it.
  7. If anything was paused, re-seed (R2).
  8. Afterwards, provision a new standby key. That needs the deny-policy removal procedure (`infra/README.md`, "Rotating the keeper key"). Do not run it during the incident.
- **Verify:** `cast call $ORACLE "keeper()(address)"` returns the standby; a `KeeperUpdated` event; the next `PricesRefreshed` comes from the new address.
- **Note:** `../pq/RotationRunbook.md` step 4a.1 creates a new key version during the rotation. Under the production deny policy that call is refused, hence the pre-provisioned standby.

### R5. Oracle Safe compromise

- **Trigger:** an unplanned `AdminPriceForced`, `setKeeper`, `AdminTransferStarted`, `setAssetThresholds`, `setMaxPriceAge`, `setAssetMaxPriceAge`, `setAnchorWindow`, or a change of owners or threshold on the Oracle Safe (`M-x` for each).
- **Goal:** stop borrowing against forged prices; regain or replace the oracle admin.
- **Who:** incident lead; Emergency Safe; honest Oracle Safe owners; `MS_OPS`.
- **Steps:**
  1. Confirm D21 fired: forged-price assets paused by the keeper; P1 paused on the hub for control changes. If P1 is not paused, the Emergency Safe or freeze service pauses it (R15) and lowers the hub borrow cap to current borrows (R16).
  2. If forged prices may still land, the Emergency Safe lowers the borrow LTV of the affected names (R16). This is a human decision (never automated).
  3. **Honest owners still reach the threshold:** `swapOwner` each compromised owner (`../pq/RotationRunbook.md` step 1). If `pendingAdmin` is set to an attacker address, overwrite it with `transferAdmin` to the right address before it is accepted. Then undo the changes: `setKeeper` back to the trusted keeper, restore thresholds and staleness, re-seed paused names (R2).
  4. **The admin is lost** (attacker accepted the admin, or holds the threshold): deploy a fresh oracle and adapter (byte-identical to `v1-bsc`), configure and seed them, then `MS_OPS` repoints every route: `govSetConfig(token, USD, newAdapter)`. Keep P1 paused until it is done.
  5. `MS_OPS` unpauses P1 only after the oracle admin is trusted again and prices match the market.
- **Verify:** `admin()` and `pendingAdmin()` (zero) on the oracle; `keeper()`; thresholds per `Parameters.md`; check script clean.

### R6. `MS_OPS` compromise

- **Trigger:** an unplanned governance, router, adapter, hook, P1 `setHub`, role grant or revocation, or Earn change; an owner or threshold change on `MS_OPS` (`M-x` for each).
- **Goal:** limit loss; regain `MS_OPS`.
- **Who:** incident lead; Emergency Safe; honest `MS_OPS` owners; Oracle Safe.
- **Limits:** nothing on-chain bounds `MS_OPS` (D12; hardening High). It is P1's admin, so it can unpause P1 and revoke the guardian; it can raise anything the emergency key lowers. Response is a race.
- **Steps:**
  1. The Emergency Safe lowers the hub borrow cap to current borrows and cuts borrow LTVs to 0 for names exposed to a repointed route (R16).
  2. If routes are being repointed to steal (over-borrow against a fake price) and borrowing is still possible, the Emergency Safe disables all operations on the hub (R17). It blocks repay and liquidation too, and `MS_OPS` can undo it, so use it only for an active theft.
  3. Optionally, the Oracle Safe pauses the listed names (`pauseAssets`, pre-built batch). That stops borrowing against Poppie-priced collateral as long as routes still point to the Poppie adapter.
  4. **Honest owners reach the threshold** (3 of 5): `swapOwner` or `removeOwner` the compromised owners first, then revert each malicious change. The check script's diff gives the list.
  5. **Attacker holds the threshold:** no on-chain recovery. Publish a notice in the app and on social channels telling lenders and borrowers to exit; contact Euler; keep the Emergency Safe tightening as long as it is not revoked.
- **Verify:** `getOwners()` and `getThreshold()` on `MS_OPS`; check script clean; P1 not paused only after review.

### R7. Keeper halt latch

- **Trigger:** every scheduled run fast-fails with an Error, and the monitor reports the latch each cycle. The latch trips after 3 consecutive run-level failures (`POPPIE_HALT_FAILURE_STREAK`, default 3; oracleSystem `pkg/config/config.go:130-132`; the v2 runner records every failure as non-immediate, `pkg/pushv2/run.go:175`), or when a person runs `halt trip`. Run-level failures include RPC, signer, no chunk landing, keeper-address mismatch, low balance and unreadable keeper state (Design.md, "Keeper").
- **Goal:** pushes resume only once the cause is fixed.
- **Who:** keeper operator.
- **Steps** (reference tooling `oracleSystem/cmd/halt`; the latch is the object `halt/<chain>.json` in `POPPIE_OPS_BUCKET`):
  1. `halt status` shows the reason and source; it exits 3 while halted.
  2. Fix the cause: RPC majority, KMS signing or timeout, low keeper balance, unreadable keeper state, no chunk landing, or keeper-address mismatch. **An unexplained keeper-address mismatch may mean the keeper slot was changed: go to R5.**
  3. `halt clear`. Pushes resume on the next scheduled run.
  4. During an incident, `halt trip "reason"` stops pushes deliberately.
- **Verify:** the next run lands a `PricesRefreshed`; no latch finding.

### R8. Reality trips, delisted and relisted holds

The reference keeper keeps these in keeper state, under `issuers.reality` (oracleSystem `pkg/issuers/reality/watcher.go:119-148`): `trips` for control changes and `delisted` for flagged tokens. The reference has `cmd/keeper-state` (`show`, `clear-trip`, `clear-delisted`, `clear-hold`; oracleSystem `5ba9cda`), which edits the local state file. **Production should provide a reviewed, two-person command** on its durable store, with an audit log.

- **Beacon upgrade** (`reality_beacon_changed`; halts **every** Reality name, so the whole hub goes stale within `maxPriceAge`):
  1. Review the new implementation as in section 5.7, ideally already done from Reality's notice.
  2. If balances or semantics changed (static `balanceOf`, `uiMultiplier`, `isDelisted`, `rebaseIndex() == 1e18`, no holder burn or seizure), do not clear: wind the hub down (R9 for every name).
  3. Otherwise accept it: in the reference keeper, set the reviewed implementation (`ArbitrumDeployment.Implementation`, `pkg/issuers/reality/module.go:50`, compiled in) and redeploy, then `keeper-state clear-trip <index>`. Production should make the reviewed implementation configuration, not code, so it ships in minutes.
  4. Re-seed if any name went beyond the breaker while halted (R1).
- **Registry replaced** (`reality_registry_replaced`, per token):
  1. Find the new registry and whether Reality replaced it for every token or one.
  2. The reference keeper supports one registry per deployment (`module.go`, `Registry`). If the new registry becomes canonical for all tokens, update the configuration and rescan. If only one token moved, keep that name held and consider R9 for it.
  3. Delete the trip only after review.
- **Delisted** (`reality_delisted`, page; the keeper stops pricing that name): R9 should already be complete. The Oracle Safe pauses the asset (`pauseAssets([token])`), so no stale-then-revived price can be used. Keep the hold.
- **Relisted** (`reality_relisted`, page; held until a human clears it):
  1. Ask Reality why. Check the RFQ is active again (`reality-api-snapshot.py`) and the market price is sane.
  2. To reopen: `keeper-state clear-delisted <token>` (reference tool; removes it from `issuers.reality.delisted`), re-seed if paused (R2), and reopen caps and LTVs as for a new listing (half the band ceiling, small caps).

### R9. Reality delisting wind-down

- **Trigger:** any early signal: a deal or delisting announcement in market data, a Reality notice, the ticker turning `inactive` in Reality's tickers API (Reality says ops will mark delisted names this way going forward, RE-21), or the name's RFQ turning inactive. The on-chain flag (`Delisted()`, `isDelisted()`) is the last signal, not the first.
- **Goal:** every position in the name closed or liquidated **before** the flag. After it, the token is worthless in the escrow and the RFQ exit is gone, while holders are paid in stables elsewhere (RE-18, RE-20).
- **Who:** `MS_OPS`; Emergency Safe; incident lead.
- **Steps:**
  1. **Close the supply cap** on the name's escrow to current supply (Emergency Safe, `setCaps`, via the governor). No new collateral.
  2. **Borrow LTV to 0** for the name on the hub (Emergency Safe, `setLTV(escrow, 0, liqLTV, 0)`). Accounts relying on it can no longer borrow; repay and liquidation continue.
  3. **Ramp the liquidation LTV down** (`MS_OPS`, `setLTV(escrow, 0, lowerLiqLTV, ramp)`). Policy is ≤ 5 points per call and a ramp ≥ 72 h (Design.md, "Risk limits"). If the flag is sooner, use a shorter ramp and record why.
  4. Notify borrowers and depositors in the app: repay and withdraw.
  5. Watch liquidations (R5 metric): positions that stay liquidatable mean third parties are not acting.
  6. When no debt relies on the name: route removal (`MS_OPS`): router `govSetConfig(token, USD, address(0))`, `govSetResolvedVault(escrow, false)`, adapter `unregisterBase(token)` (the BSC offboarding pattern, liteUi `emergency-runbook.md`). The Oracle Safe pauses the asset.
  7. Any debt left once the name is worthless is bad debt: R18.
- **Verify:** `debtOf` of every account holding the escrow is 0; escrow supply cap closed; route removed.
- **Rehearse** on a VNet with Reality's admin Safe impersonated (`delist()`, RE-20). The flag blocks no transfers and `relist()` reverses it.

### R10. Reality registry anomalies and unexplained multiplier changes

Background: Reality's admin Safe can execute a registry action from 24 h before to 120 days after its date (RE-20). Executions have been early, late and duplicated (RE-4, RE-13, RE-14). The keeper holds rather than mis-prices (KEEP-24 to KEEP-29), so the usual result is a stale name, not a wrong price.

- **Early execution** (`registry_action_executed_early`, Error once): the keeper holds `split_regime_pending` until the equity source quotes the post-split side, then pushes a 0% move. Check the ratio matches the calendar. Nothing on-chain unless the hold runs through a priced session; if it does, close the supply cap.
- **Late or never executed** (`split_pending`; pages 2 h after the ex-date open): ask Reality through the BD channel. If still unexecuted after one trading day, the multiplier no longer matches share entitlements: close the supply cap, borrow LTV to 0, and consider R9.
- **Duplicate open action** (`registry_duplicate_open`, page once): ask Reality to cancel it. Close the name's supply cap until it is cancelled. A name with an open action past its effective time should not have been listed (checklist item 1).
- **Execution window changed** (`reality_execution_window_changed`, Error): read the new window. If it widened, rerun `reality-open-actions.py` and update the keeper's window (`ExecutionWindow`, 120 days, `pkg/issuers/reality/gate.go:115`) and scan lookback.
- **Unexplained multiplier change** (`unexplained_multiplier_change`, page; the keeper skips, the name goes stale):
  1. Check the registry: actions executed on the token since the last accepted push (Arbiscan logs, `reality-open-actions.py`).
  2. Confirm with a second source: the corporate-action calendar, other issuers of the same stock, and Reality's published market price or a token-denominated RFQ quote.
  3. **One execution that matches a real split:** add the calendar entry (`split`, `reverse_split` or `approval`, with the ratio). The reference keeper re-reads the calendar file on every run (`pkg/corpactions/corpactions.go`).
  4. **No execution, or two executions** (a duplicate): a calendar entry cannot clear it; the Reality gate requires exactly one executed action (`gate.go:256-264`). Ask Reality to reverse it. If Reality states the new multiplier is economically correct (its own mint, redeem and RFQ price the token at equity × new multiplier, as for rHON, RE-21), accept it by setting the keeper's accepted multiplier and re-seeding if needed (R1). The reference keeper has no tool for this (keeper state `names.<label>.last_multiplier`); production should provide one.
  5. Meanwhile close the supply cap and cut the borrow LTV if the hold will last into a priced session.
- **Calendar entries** are added by the on-call incident lead and reviewed by a second person before they go live, within the gap-fix target.

### R11. Issuer multiplier reset (HONx pattern)

- **Trigger:** the keeper skips and pages every run on a multiplier change after an issuer error and its correction (KEEP-11; `../issuerResearch/HONx-Multiplier-Incident.md`).
- **Goal:** price again at the corrected multiplier.
- **Steps:**
  1. Confirm the corrected value with the issuer and a second source.
  2. Add an `approval` calendar entry: ticker, `ex_date`, and `ratio` = corrected multiplier ÷ last accepted multiplier. Second-person review.
  3. If the corrected price is beyond the breaker of the stored price, also do R1.
- **Who and how fast:** on-call incident lead, within the gap-fix target (section 5.3).
- **Reality:** an `approval` explains a step only alongside exactly one executed registry action (R10 step 4).

### R12. Arbitrum sequencer outage

- **Trigger:** `M-x (sequencer down)`; keeper `sequencer_gate` (Error). The keeper reads Chainlink's L2 sequencer uptime feed and does not push while down or for 20 min after a restart (`POPPIE_SEQUENCER_GRACE`, KEEP-17).
- **Steps:** nothing on-chain can be done while the sequencer is down (Safe transactions do not land). After restart: wait out the grace; watch for names that come back beyond the breaker (R1); watch liquidations, which resume on the first push. Do not widen staleness to "help": it fires D21 and lets old prices be used.

### R13. Chainlink Data Streams outage

- **Trigger:** `M-x (every name skipped)`; keeper primary errors (invalid primary, zero mid, no session feed); HTTP 401 means an entitlement problem (`../arbitrumTest/Runbook.md`, "Chainlink dev keys").
- **Steps:**
  1. Check Chainlink's status and the credentials. Escalate to Chainlink.
  2. Names go stale after `maxPriceAge`. Stale names block borrowing, so no extra freeze is needed.
  3. Do not push the second source's price (D11) and do not widen staleness.
  4. Only if a long outage leaves unhealthy accounts that cannot be liquidated: targeted `adminSetPrice` (R1) from two agreeing independent sources, intents registered, Oracle Safe decision. The price goes stale again after `maxPriceAge`.

### R14. All second sources down

- **Trigger:** `M-x (every second source unavailable during a priced session)`.
- **Steps:** the keeper fails closed: no push without a fresh agreeing quote. Escalate to the vendors; switch the keeper's configuration to the backup vendor if one is contracted (Keeper.md). **Never** point the second source at the primary or an echo, and never remove it to "unblock" pushes: a keeper with no second source refuses to start (`no_second_sources`).

### R15. P1 guardian pause and unpause

- **Pause** (freeze service, Emergency Safe): `cast calldata "pause(address,uint256)" $HUB $SECONDS` to `$P1`, `$SECONDS ≤ maxPauseDuration`. A pause only extends an existing one. Renew before `pausedUntil` while the incident lasts.
- **Effect:** borrow reverts `Paused`; flash loans blocked; repay, liquidation, deposits and withdrawals continue.
- **Unpause** (`MS_OPS` only): `cast calldata "unpause(address)" $HUB` to `$P1`.
- **Verify:** `cast call $P1 "cfg(address)(bool,uint8,uint16,uint32,uint40,uint40,uint128,address,uint256)" $HUB --rpc-url $R`; the fifth field is `pausedUntil`. A simulated borrow reverts `Paused` while paused (as `c-check.sh` step G).

### R16. Emergency cap and LTV freeze

- **Who:** Emergency Safe (`CAPS_EMERGENCY_ROLE`, `LTV_EMERGENCY_ROLE`); the freeze service may lower hub borrow caps only.
- **Caps:** `setCaps(supply, borrow)` sent through the governor with the vault suffix. Hub borrow cap to current borrows stops new borrowing; an escrow supply cap to current supply stops new collateral. Never raw 0 (unlimited).
- **Borrow LTV:** `setLTV(escrow, newBorrowLTV, currentLiqLTV, 0)` through the governor with the hub suffix. The liquidation LTV must be unchanged or the call reverts (B1). At 0, every indebted account relying on that name freezes (no borrow, no withdraw) until it repays or adds collateral.
- **Undo:** `MS_OPS` raises; the cap steward can restore caps within its factor.
- **Verify:** `caps()` on the vault; `LTVFull(escrow)` on the hub.

### R17. Euler all-ops disable, and re-installing P1

- **When:** catastrophe only, such as an EVK or P1 bug being exploited where caps and the P1 pause do not bound it. Prefer the P1 pause: the disable blocks repay and liquidation too (TenderlyAnalysis, "POP-14").
- **Disable** (Emergency Safe, `HOOK_EMERGENCY_ROLE`): `setHookConfig` through the governor with the vault suffix. The governor sets `(address(0), OP_MAX_VALUE − 1)`. On the hub this **replaces P1** in the hook slot.
- **Undo on the hub** (`MS_OPS`): `setHookConfig(P1, ops)` with the launch ops recorded in the config check (instance C uses 20579). P1's per-hub configuration survives in P1's storage.
- **Undo on an escrow** (`MS_OPS`): `setHookConfig(address(0), 32)`. **Never `(0, 0)`, which re-enables `skim`.**
- **Verify:** `hookConfig()` on each vault; the check script (P1 is the hook with the expected ops; `setHub` configured and not paused; escrows on the stock skim block).

### R18. Bad debt repayment from the reserve Safe

- **Trigger:** `M-x (account with debt and no collateral)`.
- **Steps:**
  1. Confirm no liquidation is pending and the collateral is gone or worthless.
  2. Read `cast call $HUB "debtOf(address)(uint256)" $ACCOUNT`.
  3. Reserve Safe batch: USDC `approve($HUB, amount)`, then hub `repay(amount, $ACCOUNT)`. Simulate, sign, execute.
  4. If the reserve cannot cover it: `MS_OPS` turns loss-sharing back on (`setConfigFlags` without `CFG_DONT_SOCIALIZE_DEBT`). Whether debt already orphaned before the switch is then socialized needs a liquidation to run on the account (to confirm on a fork). Disclose.
- **Verify:** `debtOf` is 0; the hub's share price no longer overstates assets.

### R19. Dividend larger than the breaker

- **Trigger:** keeper warning `dividend_exceeds_breaker` before the ex-date (KEEP-27; rehearsal variant V4 in `../arbitrumTest/RealitySplitRehearsal.md`).
- **Steps:**
  1. Before the ex-date: check the name's LTV buffer exceeds the dividend. If not, close its supply cap and cut its borrow LTV ahead (Design.md, "Corporate actions", item 1).
  2. Prepare the `adminSetPrice` for the ex-date open: ex-dividend market price × multiplier.
  3. At the open the keeper skips the name (`guard_skip`) and it goes stale. Register the intent and land the `adminSetPrice` (R1). The keeper resumes.
- **Do not widen the breaker** with `setAssetThresholds` instead: widening fires D21 (P1 pause on every hub) and opens the name to larger mis-pushes.

### R20. Reality pause or freeze of a token or escrow

- **Trigger:** `M-x (rToken Paused)`; `M-x (freezeAccount on a Poppie escrow)`. A pause stops all transfers; a freeze blocks an account's transfers. Escrow shares still move, so liquidation can seize, but the liquidator cannot redeem or sell (RE-6).
- **Steps:** close the name's supply cap; ask Reality. If a Poppie escrow is frozen, cut the borrow LTV to 0 and run R9; expect bad debt (R18).

### R20a. USDC depeg

- **Trigger:** `M-x (USDC peg)`: USDC/USD off peg by more than 2% (`Parameters.md`, monitor thresholds). The hub prices USDC through a fixed-rate oracle, so a depeg is invisible on-chain: debt and deposits are still valued at $1.
- **Goal:** stop new exposure while the fixed rate is wrong; do not trigger liquidations on a price the protocol cannot see.
- **Steps:**
  1. P1 guardian pause on every hub (stops new borrowing against collateral whose USD value is now overstated relative to USDC, or the reverse).
  2. Close supply caps on the hubs (emergency key) so no new USDC is deposited at a wrong rate.
  3. `MS_OPS` decides, with the price evidence, whether to keep the fixed rate (a short depeg) or route USDC to a market feed (a router `govSetConfig`; register the control intent with the monitor first, `Monitor.md`, D21).
- **Verify:** `paused` on P1 for each hub; caps read back; the router route for USDC matches the decision.
- **Who:** on-call; `MS_OPS` for the routing decision.

### R21. Other key compromise

- **Emergency Safe owner, freeze service or cap steward key:** a denial of service or bounded cap raises, not theft. `MS_OPS` revokes the role (governor `revokeRole`, P1 `revokeRole`), restores settings, and grants a new holder. Swap the owner on the Emergency Safe.

## 8. Open questions with recommendations

| # | Question | Recommendation |
| --- | --- | --- |
| 1 | **Governor deployment.** Euler's `GovernorAccessControlEmergencyFactoryV2` refuses a delay under 1 day, which conflicts with D12's instant `MS_OPS` (TenderlyAnalysis, "POP-14") | Deploy `GovernorAccessControlEmergencyV2` directly (Euler's audited code, outside the factory) to keep D12. Rerun B1–B3 on it |
| 2 | Oracle Safe size | Threshold 2 with 4–5 owners in two or more time zones (section 2.1). Revisit after the first month's gap-fix data |
| 3 | Can the monitor accept intents for planned control changes (`setKeeper`, thresholds)? | Yes, so a planned failover does not pause borrowing. Specify in Monitor.md |
| 4 | Standby keeper: a second key or a second version of the one key? D14 says "one KMS key" | A second key in the same key ring with the same IAM, never running. D14's intent (one signer process at a time) holds. Confirm with POP-77 |
| 5 | Tooling for keeper state (clear Reality trips and delisted holds, accept a multiplier) | Production builds a reviewed, two-person command with an audit log. Hand edits of keeper JSON are test-only |
| 6 | Reviewed Reality implementation is compiled into the reference keeper | Make it configuration, pre-loaded from Reality's notice, so a reviewed upgrade does not need a rebuild |
| 7 | Reality's delisting notice period is unknown (POP-107); the actions API needs onboarding (RE-19) | Ask Reality's BD to send delisting and merger notices to the same receiver as upgrade notices. Until then rely on market data, tickers `inactive` and RFQ status |
| 8 | Socializing debt left before loss-sharing is switched on | Test on a fork before launch (R18 step 4) |
| 9 | Counsel sign-off as a launch gate | Narrow gate: questions 1 and 5 in section 6.2 (POP-55 proposal) |
| 10 | P1 hub ops: lender screening (20579) or not (20544) | Follow counsel. 20579 is tested live on C; 20544 drops deposit, mint and skim screening on the hub |
| 11 | Flash loans are off at launch, so liquidators need their own capital | Keep off at launch (D19). Turning them on is `MS_OPS` `setHub`; a P1 pause blocks them anyway |
| 12 | Reality's weekend RFQ session (about 2026-12-19) | Names stay unpriced at weekends until a second source covers them (D11). Rerun the payout-float and limit reads once it opens |
| 13 | `MS_OPS` is also the governor's role admin and P1's admin, so a compromised `MS_OPS` can revoke every tightening key | Accepted at launch (D12, hardening High). Revisit a separate role-admin Safe with a higher threshold once TVL justifies it |
| 14 | No gap-frequency data yet (POP-98 section 6 not run) | Run the soak and the historical replay before sizing the rota (section 5.2) |
