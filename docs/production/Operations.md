# Operations: roles and keys, launch, on-call and runbooks (Arbitrum v2)

This document tells the production team how to run Poppie v2 on Arbitrum: who holds each role and key, what to check before launch, how to launch, how to staff on-call, and what to do in each incident. Each recommendation gives a reason and the evidence behind it. The rationale is `../design/Design.md` (D1–D21) and `../design/P1-HubGuard.md`. Alert codes and the D21 automated freeze are specified in `Monitor.md`, keeper behaviour in `Keeper.md`, and parameter values in `Parameters.md`.

**Status:** guideline for the production build. Reference implementation: poppieOracle `script-lending/` (deploy, listing, `CheckConfig`) and `script/arbitrum/` (test-instance tooling: `c-stage.sh`, `c-check.sh`, `seed-prices.py`, `reality-open-actions.py`, `reality-api-snapshot.py`, `tenderly-safe-presign.py`), oracleSystem `v3` (github.com/jbarber13/poppieKeeper; the keeper, `poppie state ...` operator commands, `deploy/`), and test instance C (`../evidence/TestInstanceC.md`). The test tooling does not ship as is.

## 1. Scope and posture

- **In scope:** Arbitrum One, one USDC hub (the Reality hub, D20), the audited v1 `PoppieEulerOracle` and `PoppieEulerAdapter` (tag `v1-bsc`), P1 `HubGuard` on the hub (D19), stock Euler (EVK, EulerRouter, `GovernorAccessControlEmergency`, `CapRiskSteward`), Safes, and the production keeper and monitor. No Euler Earn vault at launch.
- **Not in scope:** BSC. liteUi's `emergency-runbook.md` and `production-launch-checklist.md` are **BSC only**. This document reuses their structure, not their contents: BSC's governance, oracle version and keeper differ.
- **Posture:** every on-chain write in this document is done by a person, except the D21 automated freeze (tighten only). Values and thresholds are recommendations with a method. Where a step depends on a third party we could not test against (production KMS, real second-source vendors, Reality's notices), it names the Linear ticket.
- **Reference tooling is not production.** oracleSystem and liteUi are test tooling. Where a runbook step depends on the reference keeper, it cites the file so the production keeper can match it, and says what production should provide instead.
- **Alert IDs:** runbooks name triggers as `M-x (description)`. The IDs are in `Monitor.md`, section 4. Keeper codes (for example `reality_delisted`) are the reference keeper's `code` values (`Keeper.md`, section 3).

## 2. Role and key layout (recommended)

### 2.1 Roles

Names of people and Safes are left to production. "Freeze service" is the D21 automated freeze in the monitor, run as two instances (`Monitor.md`, section 2.1).

| Role | Contract and power | Holder type | Threshold or control (recommended) | Where the key lives |
| --- | --- | --- | --- | --- |
| Oracle admin | `PoppieEulerOracle.admin`: `adminSetPrice`, `configureAssets`, thresholds, staleness, `setKeeper`, `pauseAssets`, `transferAdmin`. Unbounded (R10, D13) | **Oracle Safe** | 3-of-5, no signer shared with `MS_OPS`, signers in at least two time zones (`Parameters.md`, section 8). D21's automated freeze covers the slower signing | One hardware wallet per owner |
| Adapter admin | `PoppieEulerAdapter.admin`: `registerBase`, `unregisterBase`, `transferAdmin` | `MS_OPS` | 3-of-5 | Hardware wallets |
| Router governor | EulerRouter: `govSetConfig`, `govSetResolvedVault`, `transferGovernance`. No timelock (D12) | `MS_OPS` | 3-of-5 | Hardware wallets |
| Vault governance | Every governance function of the hub and escrows, through `GovernorAccessControlEmergency` (deployed directly, D12); also the governor's role admin | `MS_OPS` | 3-of-5, instant | Hardware wallets |
| `CAPS_EMERGENCY_ROLE` | Lower supply or borrow caps only | Emergency Safe **and** one cap key per freeze instance | Emergency Safe: a 1-of-N Safe of on-call staff | Hardware wallets; KMS HSM (one key per freeze instance) |
| `LTV_EMERGENCY_ROLE` | Lower a borrow LTV only | Emergency Safe only | **Never** the freeze service (D21: LTV cuts are never automated) | Hardware wallets |
| `HOOK_EMERGENCY_ROLE` | Disable all operations on a vault (blocks repay and liquidation) | Emergency Safe only | **Never** the freeze service (D21) | Hardware wallets |
| Cap steward | `CapRiskSteward`: raise or lower caps within `MAX_ADJUST_FACTOR` per `CHARGE_INTERVAL`; IRMs from Euler's factory | Risk engine service key | One KMS key; factor and interval: `Parameters.md`, section 8 | KMS HSM |
| P1 `DEFAULT_ADMIN_ROLE` | `setHub`, `unpause`, `setDebtCap`, grant and revoke P1 roles | `MS_OPS` | 3-of-5 | Hardware wallets |
| P1 `GUARDIAN_ROLE` | `pause(hub, duration)`, renewable, each ≤ `maxPauseDuration` | Emergency Safe **and** one guardian key per freeze instance | As above | Hardware wallets; KMS HSM (one key per freeze instance) |
| P1 `DENYLISTER_ROLE` | Add or remove addresses on P1's borrow denylist | **Unassigned** at launch | Screening beyond P1's built-in borrow check is out of scope (D17) | — |
| Keeper | `PoppieEulerOracle.keeper`: `keeperPushPrices`, `pauseAssets` | Keeper service | **One active key, one running process** (D14), plus one pre-provisioned standby key, never running (section 2.3) | KMS HSM, secp256k1 |
| D21 pause path | Keeper key `pauseAssets`, triggered in the keeper by an `AdminPriceForced` on an unpaused asset (built in the reference keeper, in-process) | Keeper service (single writer of the keeper nonce) | The freeze service has no access to the keeper key. If production moves the trigger to the monitor, the freeze service calls an authenticated emergency-pause endpoint on the keeper service that preempts scheduled pushes (`Keeper.md`, K-60 to K-66; POP-119) | — |
| Deployer | Deploys and lists with the current scripts, then holds **nothing** | A fresh EOA used only for the launch deploy (section 4) | Hands every role to the holders above and renounces what is left; the read-back in section 4 shows it holds nothing | Hardware wallet or a fresh keystore, destroyed after hand-off. Deploying from a KMS key is later work (POP-14) |
| Reserve | Holds the loss reserve; repays bad debt (`repay(amount, account)`) | **Reserve Safe** | 3-of-5: it holds funds | Hardware wallets |
| Fee receiver | Hub `feeReceiver`. Unset sends 100% of the interest fee to Euler (D2) | Reserve Safe until the reserve is at target, then a treasury Safe | — | — |
| Reality notice receiver | Not on-chain: receives Reality's integration-partner upgrade notices (RE-21) | A shared channel that reaches the rota | Not one person | — |

Why a 1-of-N Emergency Safe for the human emergency roles: the roles can only tighten (B1, verified with Euler's factory-deployed governor in `../evidence/TenderlyAnalysis.md`, "Governance and listing batches"), so a low threshold costs at most a denial of service. A Safe lets on-call staff change by `swapOwner` without re-granting roles on the governor and P1.

Why one key per freeze instance: two instances on one key would race the nonce; with separate keys both can act, and a second P1 pause is harmless (`pause` only extends).

### 2.2 Separation rules

| Rule | Why |
| --- | --- |
| **No owner of the Oracle Safe is an owner of `MS_OPS`** | `../design/Design.md`, "Poppie contracts: three address slots [v1]": with both, an attacker sets any price and repoints routes or unpauses P1 |
| **No Oracle Safe owner can sign with the keeper key**, alone or through GCP IAM | D21 relies on a paused asset staying paused against a compromised Oracle Safe: unpausing needs a keeper push within the breaker of the admin price (`src/PoppieEulerOracle.sol:95-114`; fork-verified on C, 2026-12-11). Whoever holds both can re-seed and push. Keep the keeper project's IAM admins off the Oracle Safe, or require two-person approval for IAM changes |
| **The freeze service holds only tighten-only roles:** P1 `GUARDIAN_ROLE`, `CAPS_EMERGENCY_ROLE`, and the right to request a keeper `pauseAssets` | D21: LTV cuts, the all-ops disable, and any unpause or raise are never automated |
| **The freeze service's keys are not the keeper key and not in the keeper's service account** | A compromise of the keeper service must not also give the guardian pause, and the reverse. Use a separate service account and key ring (ideally a separate GCP project) |
| **One process per keeper key** (D14) | Two processes on one key race the nonce. Failover is `setKeeper` to the standby key (R4) |
| **The deployer holds no role after launch** | It is an unmanaged key. Section 4 step 4 reads every role back |
| **The cap steward key is not an emergency key** | One raises within bounds, the other tightens. Splitting them keeps a stolen key to one direction |
| **P1 denylister unassigned** | An assigned key could block chosen borrowers |
| **Owners sign on their own hardware wallet and check the Safe transaction hash on the device** | Bybit 2025 (`../design/Design.md`, "Why these metrics: the Kelp/Aave case"): signers were deceived through their signing interface. Every batch also passes the decoded, simulated review (section 5.4) |
| **Safes use `MultiSendCallOnly`; no `delegatecall` from Poppie Safes** | `tenderly-safe-presign.py` simulates through `MultiSendCallOnly` (Safe 1.4.1 canonical). A delegatecall batch can change the Safe itself |

### 2.3 Key custody and infrastructure

- **Keeper key:** Google Cloud KMS, HSM protection, `EC_SIGN_SECP256K1_SHA256` (D14). Apply the full hardening in oracleSystem branch `v2` `infra/README.md` (removed in v3; git history), "Security hardening (prod)": the IAM role split, deny policies on key-version create, destroy and restore, VPC Service Controls, the HSM-only and secp256k1-only org constraints, no service-account keys, and audit logs with alerts on KMS tamper attempts.
  - **The BSC production stack runs without this hardening.** `infra/Pulumi.prod.yaml` (branch `v2`) leaves `projectNumber` and `orgId` commented out. The Arbitrum production project must enable it.
  - **Pre-provision the standby keeper key.** The deny policy blocks `cryptoKeyVersions.create` for every principal. Creating a key version during an incident means removing the deny policy through Pulumi with hardware-key 2FA (oracleSystem branch `v2` `infra/README.md`, "Rotating the keeper key"). That is too slow for failover. So create a standby key at setup, with the same IAM, fund its address, list the address in the keeper profile's `standby_keepers` (`Keeper.md`, K-59B), and record it as "standby, never running". Failover is then only a `setKeeper` and starting the standby (R4). After a failover, provision the next standby with the deny-policy procedure.
  - Per-signature timeout: profile `sender.sign_timeout`, 15 s (KEEP-9).
- **Freeze service and cap steward keys:** KMS HSM, each in its own service account, IAM limited to that service.
- **Safe owners:** one hardware wallet per person, seed backed up offline. No browser-only owners. Post-quantum owners are later work (POP-110).
- **Gas:** every service key needs ETH. The keeper, the standby keeper key and each freeze key use the one balance rule in `Parameters.md`, section 6 (floor 0.01 ETH, warning 0.05 ETH at launch scale). **A freeze key with no ETH cannot freeze**, so its balance alerts at page level (M-82).
- **Records:** keep `deployments/arbitrum-prod.json` (`roles`) and the monitor configuration file (`Monitor.md`, section 2.4) in step with every change (R22, "After any rotation").

## 3. Pre-launch checks

### 3.1 Reality listing checks

A Reality name is listed only if all of these hold. They are listing checks run before every batch; the keeper enforces the delisted and control checks again every run (`Keeper.md`, K-30, K-31).

- **Code:** the token's implementation is the reviewed one (verified source, RE-20) and its `actionOracle()` is the configured registry.
- **Not delisted:** `isDelisted()` is false (RE-20).
- **Exit:** the name's RFQ is active in Reality's public limits API in every priced session (`script/arbitrum/reality-api-snapshot.py` exits 2 if a listed name is inactive). Never a publicly traded partnership: Reality offers no trading in PTPs, so they have no exit (rUSO, RE-21).
- **Registry:** no open registry action past its effective time, and none that repeats a ratio already executed on the token (`script/arbitrum/reality-open-actions.py`, flags `LISTED`, `PAST`, `DUP`; RE-14, RE-19).
- **Prices:** a production Data Streams feed readable for the name in the sessions it is priced in, and second-source coverage of its ticker (D11).
- **Route:** the token routes directly (`govSetConfig(token, USD, adapter)`), and is never registered as a resolved vault (PATH-2).
- **Escrow:** hook config `(address(0), OP_SKIM)`, so a dividend paid to the escrow address cannot be skimmed.
- **Sizing:** band, LTVs and supply cap per `Parameters.md`, section 4, with the liquidation buffer above the largest expected dividend; Reality capped as one issuer.
- **Keeper rules:** the keeper follows only executed registry actions that a calendar entry also explains, and checks the multiplier in steps, never its level (`Keeper.md`, K-24, K-25).
- **Disclosure:** the depositor disclosures in section 6.3 are published.

### 3.2 The configuration check

`script-lending/CheckConfig.s.sol` diffs a deployment manifest against the chain, with view calls only:

```sh
FOUNDRY_PROFILE=arb-lending MANIFEST=deployments/arbitrum-prod.json STRICT=1 \
  forge script script-lending/CheckConfig.s.sol --rpc-url $R
```

It prints `DIFF name expected=… actual=…` and `UNSET name` (null in the manifest), then `CHECKED n DIFF d UNSET u`, and reverts on any DIFF, or on any UNSET with `STRICT=1`. A manifest whose deployed addresses are still null (status `planned`) reports them UNSET and stops after the chain ID. A full run takes minutes (about 1,700 RPC calls on instance C). `script/arbitrum/lib.sh` `check_config` runs it with `CHECK_BLOCK=<n>` to pin the fork block, so a rerun at the same block is served from forge's cache.

**What it checks:**

- the chain ID; code at every manifest address;
- oracle: `admin`, `keeper`, `pendingAdmin` = 0, `maxPriceAge`, `anchorWindow`; adapter: `admin`, `pendingAdmin` = 0, `master`, unit of account; router: `governor`, no fallback oracle, the USDC route;
- IRM parameters; P1 `MAX_FEE_BPS`, `maxPauseDuration`, sanctions oracle; that each P1 role holder listed in the manifest holds its role;
- per hub: a factory proxy; asset, oracle, unit of account, `governorAdmin`, fee receiver; hook target P1 with the manifest's ops and **never repay (128) or liquidation (2048)**; both caps finite and equal to the manifest; interest fee, max liquidation discount, cool-off, IRM; P1 `setHub` configured, fee, window, limit, flash mode and fee receiver, and P1 not paused;
- per collateral: escrow a factory proxy with the right asset and no oracle; escrow hook target and ops as the manifest's `escrowHook`, i.e. `(address(0), 32)`; the escrow resolves to its asset and the asset is never a resolved vault; the oracle asset configured, unpaused, with the band's breaker and cumulative cap and no per-asset `maxPriceAge` override; route to the adapter; the band's LTVs; the adapter base registered; seeded as the manifest says; escrow supply cap (closed, raw 1, when unseeded). Retired names: oracle paused and both caps closed;
- P2, only when the manifest has a `p2` block (none in the production manifest).

**What it does not check** (read these back separately before launch, and from the monitor's expected-state diff afterwards; adding them to `CheckConfig` is POP-14):

- that a role is **not** held: a null holder is skipped, so it cannot show that the deployer holds nothing or that the denylister is unassigned;
- the governor's emergency roles and role admin, the cap steward and its bounds;
- Safe owners, thresholds, modules and guards;
- `CFG_DONT_SOCIALIZE_DEBT` and the other config flags; P1 `debtCap`;
- each escrow's `governorAdmin`;
- that the oracle and adapter bytecode equals the shanghai build of `v1-bsc` (A8): check it with Arbiscan verification or `cast code` against a local build.

### 3.3 Launch checklist

Each item is a recommendation with its reason. We recommend treating all of them as blocking.

| # | Check | Why and evidence |
| --- | --- | --- |
| 1 | **Listing checks pass for every listed name** (section 3.1) | Exit route evidence: a one-transaction liquidation plus RFQ sale passes in simulation; a third party liquidated capital-free on C; CoW quotes reach the RFQ up to the per-trade limit (`../evidence/TenderlyAnalysis.md`, sections 4 to 6). An executed fill at size is not yet shown (POP-70); caps are sized for that (`Parameters.md`, section 4) |
| 2 | **Parameters set, each with its rationale recorded:** per-name LTVs and supply caps, hub borrow cap, P1 hourly limit and window, breaker and cumulative cap, `maxPriceAge`, anchor window, max liquidation discount, IRM, interest fee, steward factor and interval, `maxPauseDuration` and `MAX_FEE_BPS` (immutable in P1; fixed before its audit) | `Parameters.md` gives the method; calibration: POP-118 |
| 3 | **The configuration check passes with no DIFF and no UNSET** (`STRICT=1`) against `deployments/arbitrum-prod.json`, and the items it does not check are read back (section 3.2) | The manifest is the reviewed expected state. Instance C stage S1 is the live reference: hub on P1, 89/89 escrows on the stock skim block, `CHECKED 1699 DIFF 0` (`../evidence/TestInstanceC.md`) |
| 4 | **Emergency-role checks B1–B3 rerun on the governor actually deployed** (`GovernorAccessControlEmergencyV2`, deployed directly) | `tenderly-gov-checks.py` passed 11 cases on a factory-deployed governor (`../evidence/TenderlyAnalysis.md`, "Governance and listing batches"). Deploy path: POP-14 |
| 5 | **Keeper prices from real vendors with D11 enforced.** A real second source and `stock_gate` on; tolerance calibrated per session; Data Streams entitlement for every listed feed (POP-106) and report signatures verified (POP-123); two or more RPC providers with a quorum (three recommended); sequencer gate on; `isDelisted()` read every cycle; profile reviewed against the manifest (K-74); KMS signer; shared state store (POP-124); one active key, standby provisioned. `poppie config validate --tier production` passes | `Keeper.md`, section 1. Instance C runs the test tier: the stock gate is on for the regular session only (Alpaca IEX, placeholder tolerance 1% and quote age 5 min), with a three-endpoint read quorum and verified report signatures; it has no KMS signer and no extended-hours or overnight second source (`../evidence/TestInstanceC.md`, "Known limits") |
| 6 | **Monitor page-level alerts live and tested; D21 freeze live and staged.** The freeze service holds its roles and ETH. The intent registry works (production; the reference has none, section 5.6). Every security alert has been fired on a fork from the 18 staged events (`script/arbitrum/tenderly-alert-fixtures.py`) and reached the rota | With no timelocks, these alerts and the freeze are the main defence against a compromised key (`Monitor.md`) |
| 7 | **Runbooks rehearsed on a fork or Tenderly VNet, results recorded:** full-wipe recovery (about 12M gas at 500 names); keeper failover to the standby key; Reality delisting wind-down (impersonate Reality's admin Safe `0xE656…BcBB`, call `delist()`, RE-20); P1 pause and unpause; all-ops disable and P1 re-install; reserve repay; a D21 false positive and its recovery. Record each drill's time to freeze (R8) | `../design/Design.md`, "If an address is compromised" |
| 8 | **P1 audit findings closed** | P1 is in the borrow path at launch (D19); audit: POP-100, POP-33 |
| 9 | **Counsel's positions recorded** on the items in section 6.2 | POP-120 |
| 10 | **Reality notice receiver named and sent to Reality's BD contact** | Reality sends integration partners upgrade notices, typically a month ahead, without formal onboarding (RE-21) |
| 11 | **Pre-built batches generated and simulated** from each Safe against current state (section 5.5) | A4 |
| 12 | **On-call rota staffed and paging tested end to end** (section 5) | D6, D13: gap fixes land only when the Oracle Safe signs |
| 13 | **Key holders recorded** in the manifest's `roles` and the monitor configuration, and the hardening in section 2.3 applied | Section 2 |
| 14 | **Loss reserve funded** to the R3 target, and depositor disclosures published (section 6.3) | `../design/Design.md`, "Loss reserve" |

## 4. Launch execution sequence

### 4.1 Deploy and hand-off

Launch deploys with the current scripts from a fresh EOA, then hands every role to the KMS keys and Safes of section 2. Run the whole sequence first on an Arbitrum fork (`MODE=fork`, as `script/arbitrum/deploy-c.sh` does for instance C), then live. Every Safe step follows section 5.4. Start the monitor in alert-only mode before step 1, so the deploy itself is watched; the freeze service acts once it holds its roles (step 4).

1. **Deploy and list from the fresh EOA**, with `MANIFEST=deployments/arbitrum-prod.json` and the keeper slot set to the active keeper KMS address (`KEEPER`, from oracleSystem `poppie key address --key <KMS key version>`), in the order `deploy-c.sh` uses:
   - `script/arbitrum/DeployOracleArb.s.sol`: oracle and adapter from the audited build (default profile; `test-peripheral/guard.sh` passes);
   - `script-lending/DeployV2Arb.s.sol`: the USDC/USD `FixedRateOracle`, EulerRouter, the hub's kink IRM from Euler's factory, the Reality hub, and P1 (constructor: EVC, eVault factory, Chainalysis oracle `0x40C57923924B5c5c5455c48D93317139ADDaC8fb`, `MAX_FEE_BPS`, `maxPauseDuration`, admin). It configures the hub (IRM, interest fee, max liquidation discount, cool-off, fee receiver, small finite caps), then P1 `setHub`, then installs the hook: **configure first, then hook**, since on a hub P1 does not know every borrow reverts `NotHub`;
   - `script-lending/ListRealityArb.s.sol`: one escrow per name from Euler's factory with hook config `(address(0), OP_SKIM)` and its supply cap, `configureAssets` with the band thresholds, seed prices from `script/arbitrum/seed-prices.py` (live Data Streams per session, cross-checked against a second source; price per raw token = equity × `uiMultiplier()` / 1e18), `registerBase`, the route and resolved-vault entries, and the band LTVs. Names without a readable feed are listed unseeded with a closed escrow cap.
   - Deploy `GovernorAccessControlEmergencyV2` directly and `CapRiskSteward` (deploy script: POP-14). Set `CFG_DONT_SOCIALIZE_DEBT` on the hub.
   - Each transaction must fit Arbitrum's 32M gas limit. At launch size (83 names) every step fits. At 500 names configuring is at least four transactions per hub: the oracle call (14.9M), the router (about 25M), and `setLTV` at about 92k per new entry (about 46M), split into two of at most about 320 entries (`../evidence/TenderlyAnalysis.md`, "Governance and listing batches").
2. **Fill the manifest** with the new addresses, block and commit, and run the configuration check (section 3.2). It must report no DIFF.
3. **Hand roles to the KMS keys and Safes** (section 2.1):
   - oracle `transferAdmin(Oracle Safe)`, then the Oracle Safe calls `acceptAdmin()` (the keeper slot already holds the active KMS key);
   - adapter `transferAdmin(MS_OPS)`, then `MS_OPS` accepts;
   - router `transferGovernance(MS_OPS)`;
   - hub and every escrow `setGovernorAdmin(governor)`;
   - governor: `MS_OPS` gets every governance role and the role admin; `CAPS_EMERGENCY_ROLE` to the Emergency Safe and each freeze instance's cap key; `LTV_EMERGENCY_ROLE` and `HOOK_EMERGENCY_ROLE` to the Emergency Safe only; `setCaps` to the steward;
   - P1: `GUARDIAN_ROLE` to the Emergency Safe and each freeze instance's guardian key; `DEFAULT_ADMIN_ROLE` to `MS_OPS`;
   - the EOA renounces every role it still holds.
4. **Read everything back.** Fill the manifest's `roles` and rerun the configuration check with `STRICT=1`: no DIFF, no UNSET. Then read back what it does not check (section 3.2), including that the EOA holds no role on the oracle, adapter, router, governor, P1 or any vault. Retire the EOA.
5. **Confirm the keeper's first pushes land** for every seeded name (no `guard_skip`); rerun `CheckConfig` (drift is checked there and by the monitor, not the keeper, `Keeper.md` K-75).
6. **Open with small caps, then raise.** Raise supply caps and LTVs in steps only while the monitor stays clean: no page-level alert in the last 7 days, R1–R10 below 80% of target, exit-route reads unchanged. Policy limits: LTV raises ≤ 3 points per change and once per asset per week (`../design/Design.md`, "Risk limits and what enforces them"). Caps follow exit depth through the cap steward; with P1 there are no daily borrow-cap raises. Values and pace: `Parameters.md`.
7. **Record** every later planned change in the manifest first, then rerun the configuration check after it lands.

### 4.2 Later listings

After hand-off, for each batch:

1. Run the listing checks (section 3.1).
2. **Oracle Safe:** `configureAssets(assets, breakers, cumulativeCaps)`. About 14.9M gas for 500 assets in one transaction.
3. **Register seed intents** with the monitor (section 5.6, including what the reference does), then **Oracle Safe:** `adminSetPrice` for each name in a priced session, priced as in step 1.
4. Confirm the keeper's next push lands for each name.
5. **`MS_OPS`:** adapter `registerBase(token, 18)`; router `govSetConfig(token, USD, adapter)`; router `govSetResolvedVault(escrow, true)`; hub `setLTV(escrow, borrowLTV, liqLTV, 0)` at the band's launch LTV; escrow `setCaps` to small finite caps. The escrows are created beforehand from Euler's factory with hook config `(address(0), OP_SKIM)` and governor admin set to the governor.
6. Update the manifest and rerun the configuration check.

**Seeding while the keeper runs.** The keeper's D21 F1 freeze acts on every `AdminPriceForced` on an unpaused asset, and `configureAssets` creates an unpaused asset, so a newly seeded name is frozen: the keeper pauses it (`emergency_pause_sent`) and holds it, at most 5 pauses per hour (beyond that `emergency_pause_rate_limited` pages and nothing is sent). Either pause the asset first, so `adminSetPrice` is a re-seed that triggers nothing, or, after the keeper pauses it, re-seed while it is paused. Then release the hold with `poppie state release` and the keeper's next push unpauses the asset. Steps: R2 (`Keeper.md`, K-64, K-65). This happened on instance C when the previously unseeded names were seeded on 2026-12-21 (`../evidence/TestInstanceC.md`).

## 5. On-call practice

### 5.1 What the rota covers

| Duty | When | Who must be reachable |
| --- | --- | --- |
| Security pages (D21 fired, unmatched `AdminPriceForced`, control changes, KMS tamper, Reality control changes) | 24/7 | Incident lead, one Emergency Safe owner, Oracle Safe threshold, and a path to `MS_OPS` threshold within 1 h |
| Gap fixes (`adminSetPrice`) | Priced sessions: 04:00–20:00 ET weekdays (the sessions a production second source must cover, D11; instance C prices the regular session only) | Oracle Safe threshold, plus one spare |
| Keeper and vendor pages (skips, halt latch, second sources down, Data Streams down) | Priced sessions; low-severity outside | Keeper operator |
| Reality notices and registry anomalies | Business hours; pages 24/7 | Incident lead |
| Daily risk batch (`MS_OPS`) | Business hours | `MS_OPS` threshold |

### 5.2 Sizing the rota from gap frequency

Gaps beyond the breaker leave a name stale until the Oracle Safe signs (D6, D13). They cluster at Monday opens, after earnings, and when the first priced session of the day opens after a stale night. Method:

1. **Measure** how often a gap exceeds the breaker per name and session. Sources: the instance C soak (POP-98), and a replay of historical Data Streams or Candlestick API bars (`../evidence/TestInstanceC.md`, "Candlestick API") against the proposed breakers in `Parameters.md`.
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
| Bad debt on an account | Same business day | Reserve repays within 24 h: until then the hub's share price overstates its assets (`../design/Design.md`, "Loss reserve") |
| Reality upgrade notice | 1 business day | Review and fork rehearsal done before the upgrade date |

### 5.4 Signing practice for every Safe batch

Every Oracle Safe, `MS_OPS`, Emergency Safe and reserve Safe transaction:

1. Start from a pre-built template (section 5.5) or a script's output, never hand-typed calldata.
2. **Simulate from the Safe's address against current state** with `script/arbitrum/tenderly-safe-presign.py --safe <SAFE> --batch calls.json`. It runs the real Safe path (`execTransaction` → `MultiSendCallOnly` → targets) and prints the decoded inner calls, events, storage changes per contract and gas, and names the failing inner call on a revert (`GS013 = inner call N reverted: …`). Check all four before the first signature. Use the team's own Tenderly project.
3. For any `adminSetPrice`, **register the intent with the monitor first** (section 5.6, including what the reference does).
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
- A price far from the market reference is paused even when registered: there is no override while the market quotes (`Monitor.md`, section 5.3). With no market reference (a trading halt, a closed market) the intent decides alone.
- **Planned control changes also fire D21.** `setKeeper`, threshold or staleness widening, router or adapter changes and hook changes pause P1 on every hub. Register them as control intents (`Monitor.md`, section 5.3), so a planned keeper failover does not stop borrowing. Where the monitor does not yet accept a control intent (POP-119), follow the change with an `MS_OPS` `unpause` after verification.

**The reference has no intent registry** (`Monitor.md`, section 8.1); the registration steps in this document are the production procedure. With the reference, every `adminSetPrice` on an unpaused asset pauses that asset (F1), and every planned control change (`setKeeper`, listings that call `registerBase` or `govSetConfig`, threshold or staleness widening, hook changes) pauses P1 on every hub (F2). Recover a P1 pause with the `MS_OPS` unpause (R15). The production choice is POP-119.

### 5.7 Reality's upgrade notices

- **Receiver:** a shared mailbox or channel that pages the rota, with at least three members. Send it to Reality's BD contact (Bryan Vong, RE-21). Ask Reality to send delisting and merger notices to the same channel (POP-107).
- **On each notice:** open a ticket with an owner. Get the new implementation's address and source; check it is verified; diff it against the reviewed implementation; read any audit report; rehearse the upgrade on a VNet as Reality's beacon Safe (`0x7fD7…4fdc`), with a keeper run, a split and `script/arbitrum/rfq-liquidation-fork.py`; check escrow balances are unchanged across it (the 2026-10-17 upgrade changed balances on 18 tokens, RE-3). Prepare the keeper change that accepts the new implementation (R8), ready to ship when the upgrade lands.

### 5.8 Drills

Monthly on a fork: a D21 false positive (R3) and a gap fix (R1). Quarterly: full-wipe recovery (R2), keeper failover (R4), and a delisting wind-down (R9). Record each drill's time from alert to freeze (R8 metric).

## 6. Legal and compliance guidelines

Sanctions screening beyond P1's borrow check, account freezes and claims response are **out of scope at launch** (D17). These are recommendations to take to counsel, not legal advice.

### 6.1 What is in place on-chain regardless

- **P1 screens every `borrow`:** the borrower's EVC owner and the receiver are checked against the Chainalysis oracle and P1's denylist. This cannot be switched off in P1's code. Lenders are screened only if deposit and mint are hooked: instance C hooks them (ops 20579); ops 20544 would not.
- Issuer tokens and USDC apply their own lists: every rToken transfer checks Reality's sanctions list on both sides (RE-20), and Circle's USDC blacklist blocks listed addresses.
- Nothing can freeze, seize or return one account's funds (`../design/Design.md`, "Sanctions").

### 6.2 Positions to take to counsel

Each is our recommended position; counsel's answers are tracked in POP-120. Counsel's sign-off on the screening position (items 1 and 2) and the disclosures (item 6) gates launch; the others follow.

1. **Screening:** launch with on-chain screening on `borrow` only (P1, always on, no off switch), plus app and SDK screening and the rToken's and USDC's own lists. If counsel wants an off switch, it must be added to P1 before its audit scope is frozen (POP-100).
2. **Lender screening:** hook ops 20544 (no lender screening on-chain) unless counsel requires 20579 (deposit, mint and skim screened, as on C). The more Poppie can block, the more it may be expected to block.
3. **Account freeze:** none at launch (P2 parked).
4. **Court orders and claims** (as in the Kelp/Aave case): Poppie cannot seize or return funds; publish how it responds.
5. **Non-US securities:** rTokens are sold only to non-US persons (RE-12); geo-block the app accordingly. Reality leaves blocking to the user-facing app, using a restricted-region list it gives partners (RE-22); get the list (POP-107).
6. **Disclosures:** section 6.3.
7. **Tax:** treatment of dividends forgone or withheld while deposited.
8. **Reality:** its issuer entity, licence and custody terms (RE-12).

### 6.3 Recommended depositor disclosures

- **Reality dividends are forgone or withheld while deposited.** Dividends go to the depositor through Merkl's tracing of *supported* protocols. Poppie's escrows are not supported, so dividends on deposited rTokens are withheld. For the promise that withheld dividends are "held, not forfeited", **cite Reality's Dividends & Claiming page, not Merkl**: Merkl's partnership article does not repeat it (RE-20). Entitlement follows the holder at the record date, so a liquidation before it moves the entitlement (RE-9).
- **Prices drop on the ex-date and do not recover.** Cash and stock dividends are not reflected in the multiplier, so collateral value falls by the dividend on the ex-date, which can make a position liquidatable.
- **Delistings:** a delisted rToken is worthless in the escrow while Reality pays holders in stables elsewhere. Poppie winds a name down before the flag where it can (R9).
- **[Policy] controls are promises, not guarantees** (`../design/Design.md`, "How to read the controls"): sessions priced, pause windows, the origination fee, caps and LTV ceilings by policy, response times.
- **P1 borrow screening is always on**, so a borrower or receiver on the Chainalysis list or P1's denylist cannot borrow.
- **Stale prices freeze positions:** overnight and at weekends names are not priced, so borrow, withdraw (with debt) and liquidation revert until the next priced session (`../design/Design.md`, "Expectations for integrators").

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
- **Order for any compromise:** rotate from the top of the trust chain down: Safe owners, oracle and adapter admin, router and governor, keeper, then re-seed (R22).

### R1. Gap fix with `adminSetPrice`

- **Trigger:** `M-x (name rejected by the breaker in a priced session)`; keeper `guard_skip` on two runs; a name stale while its market is open.
- **Goal:** the name prices at market again.
- **Who:** Oracle Safe.
- **Steps:**
  1. Confirm the move is real: Data Streams and the second source agree on the equity price, and there is no pending split or multiplier event (otherwise R10 or R11).
  2. Compute the price: equity × `uiMultiplier()` read at a recent block.
  3. Register the intent (section 5.6, including what the reference does).
  4. `cast calldata "adminSetPrice(address,uint128)" $ASSET $PRICE`, batched across every gapped name, to `$ORACLE`. Simulate, sign, execute.
  - **With the reference keeper**, an `adminSetPrice` on an unpaused asset is answered by its F1 `pauseAssets` (`Keeper.md`, section 2.12; oracleSystem `README.md`, "D21 asset freeze and the gap-fix flow"). So pause the asset first (`pauseAssets`), run step 4 while it is paused, then `poppie state release --label <label> --operator NAME --reason WHY`; the next push unpauses it. The release is rejected until the keeper holds the name (`operator_hold_set`, at its next cycle after the pause; oracleSystem `internal/state/oplog.go` `applyOp`).
- **Verify:** `getAssetConfig(asset)` shows the new `lastPrice` and a fresh `lastPriceTimestamp`; no D21 pause fired; the keeper's next push lands without `CircuitBreakerTriggered`.

### R2. Full-wipe recovery and re-seed after a pause

- **Trigger:** `M-x (keeper pauseAssets)`, `M-x (AssetPaused, many names)`; keeper `emergency_pause_sent` or `operator_hold_set` (page, once) then `operator_hold` (planned skip) on each paused name: the keeper holds any oracle-paused name until released (`Keeper.md`, K-64).
- **Goal:** every paused name priced and unpaused.
- **How unpausing works:** there is **no `unpauseAssets`** in `PoppieEulerOracle`. `pauseAssets` zeroes the price and anchor. `adminSetPrice` on a paused asset sets a price but leaves it paused (`getPrice` still reverts `AssetIsPaused`). The next keeper push within the breaker of that price unpauses it and emits `AssetUnpaused` (`src/PoppieEulerOracle.sol:110-114`). The keeper makes that push only after a person releases its hold on the name.
- **Who:** Oracle Safe; keeper operator.
- **Steps:**
  1. Find the cause. If the keeper key paused without a D21 request, it may be compromised: do R4 **first**, or the attacker pauses again.
  2. Leave out names held for issuer reasons (split pending, delisted, Reality trips). Re-seed them once resolved.
  3. Compute prices as for a listing seed (`seed-prices.py` method). Do it in a priced session, close to a keeper run, so the push is within the breaker.
  4. Register every intent (section 5.6), then fill the pre-built re-seed batch: `adminSetPrice` per name. About 12M gas at 500 names; one transaction fits Arbitrum's 32M. Simulate, sign, execute.
  5. Release each name's keeper hold: `poppie state release --label <label> --operator NAME --reason WHY` (on Fly: `fly ssh console -C "/poppie state release ..."`; `Keeper.md` K-55). The service applies it within seconds; the next keeper cycle (within 30 minutes) pushes and unpauses the asset, and the keeper drops the released hold once it sees the asset unpaused. A new listing is seeded the same way: configure, pause, `adminSetPrice`, release.
- **Verify:** an `AssetUnpaused` for every paused name; `getAssetConfig` shows `paused = false`; `getPrice` and a router quote succeed. Any name whose push tripped the breaker: redo step 4 for it.

### R3. D21 freeze response and recovery

- **Trigger:** `M-x (unmatched or deviating AdminPriceForced)` followed by a keeper `pauseAssets(asset)`; or `M-x (control change)` followed by P1 `HubPaused` on every hub (and a borrow-cap freeze if P1 is not the hook).
- **Goal:** decide real or false positive; restore only when control is confirmed.
- **Who:** incident lead; Oracle Safe; `MS_OPS`.
- **Steps:**
  1. Do not unpause anything yet. The asset pause holds against the Oracle Safe: an admin re-price does not unpause, and a keeper push at market then reverts `CircuitBreakerTriggered` against the attacker's price (fork-verified on C, 2026-12-11).
  2. Identify the triggering transaction: which Safe or key, who signed, whether a planned change exists (Safe queue, intent registry (section 5.6), change log).
  3. **False positive** (planned change, intent missing or mistyped, or a stale market reference):
     - asset pause: re-register the intent (section 5.6) and re-seed with R2;
      - hub pause: if the control change is to be undone, revert it first, while the hub is still paused (reverting after the unpause fires a new F2); then `MS_OPS` calls `cast calldata "unpause(address)" $HUB` to `$P1` (and raises the borrow cap back if the freeze service lowered it);
     - record why it fired and fix the cause (process or monitor).
  4. **Real:** treat as R5 (Oracle Safe) or R6 (`MS_OPS`), or R4 for keeper-related changes. Keep every pause in place and renew the P1 pause before `pausedUntil` (R15).
- **Verify:** the asset is unpaused at market (R2) or P1 `cfg(hub)` shows `pausedUntil` in the past; the monitor is clean.
- **Limits:** D21 cannot stop an atomic attack inside the Oracle Safe's own transaction; that is bounded by the P1 hourly limit (R2 metric). While P1 is paused, the hub's flash loans are blocked too; they are off at launch anyway (Monitor.md, section 5).

### R4. Keeper key compromise or failover

- **Trigger:** `M-x (KMS signing by an unexpected principal)`, `M-x (keeper transaction not from the keeper service)`, `M-x (keeper pauseAssets with no D21 request)`, keeper-address mismatch in the keeper's preflight, or a keeper outage that a restart does not fix.
- **Goal:** the standby key holds the keeper slot; exactly one process runs.
- **Who:** keeper operator; Oracle Safe.
- **Steps:**
  1. Halt, then stop the keeper service. With the reference keeper: `poppie state halt --operator NAME --reason "keeper failover"` (R7; the running service applies it within seconds), then stop the machine.
  2. If compromise is suspected, disable the push service account: `gcloud iam service-accounts disable <push SA>`. This stops all signing at once (oracleSystem branch `v2` `infra/README.md`; removed in v3, git history).
  3. Check the standby key's address (`poppie key address --key <key version>`) and balance (at least the warning level, `Parameters.md`, section 6). The address must already be in the keeper profile's `standby_keepers`.
  4. Register the planned `setKeeper` with the monitor, or plan the `MS_OPS` P1 unpause it triggers (section 5.6; the reference has no registry, so plan the unpause).
  5. Oracle Safe: `cast calldata "setKeeper(address)" $STANDBY` to `$ORACLE`. Simulate, sign, execute.
  6. Point the service at the standby key (`POPPIE_KMS_KEY_NAME`), start it, then `poppie state unhalt --operator NAME --reason WHY`. The standby refuses to start unless its address is in `standby_keepers` and is `oracle.keeper()`, so start it after step 5 lands.
  7. If anything was paused, re-seed (R2).
  8. Afterwards, provision a new standby key. That needs the deny-policy removal procedure (oracleSystem branch `v2` `infra/README.md`, "Rotating the keeper key"; removed in v3, git history). Its address also needs a `standby_keepers` profile change and a build. Do not run it during the incident.
- **Verify:** `cast call $ORACLE "keeper()(address)"` returns the standby; a `KeeperUpdated` event; the next `PricesRefreshed` comes from the new address.
- **Note:** under the production deny policy a new key version cannot be created during an incident, hence the pre-provisioned standby (section 2.3).

### R5. Oracle Safe compromise

- **Trigger:** an unplanned `AdminPriceForced`, `setKeeper`, `AdminTransferStarted`, `setAssetThresholds`, `setMaxPriceAge`, `setAssetMaxPriceAge`, `setAnchorWindow`, or a change of owners or threshold on the Oracle Safe (`M-x` for each).
- **Goal:** stop borrowing against forged prices; regain or replace the oracle admin.
- **Who:** incident lead; Emergency Safe; honest Oracle Safe owners; `MS_OPS`.
- **Steps:**
  1. Confirm D21 fired: forged-price assets paused by the keeper; P1 paused on the hub for control changes. If P1 is not paused, the Emergency Safe or freeze service pauses it (R15) and lowers the hub borrow cap to current borrows (R16).
  2. If forged prices may still land, the Emergency Safe lowers the borrow LTV of the affected names (R16). This is a human decision (never automated).
  3. **Honest owners still reach the threshold:** `swapOwner` each compromised owner (R22, step 1). If `pendingAdmin` is set to an attacker address, overwrite it with `transferAdmin` to the right address before it is accepted. Then undo the changes: `setKeeper` back to the trusted keeper, restore thresholds and staleness, re-seed paused names (R2).
  4. **The admin is lost** (attacker accepted the admin, or holds the threshold): deploy a fresh oracle and adapter (byte-identical to `v1-bsc`), configure and seed them, then `MS_OPS` repoints every route: `govSetConfig(token, USD, newAdapter)`. Keep P1 paused until it is done.
  5. `MS_OPS` unpauses P1 only after the oracle admin is trusted again and prices match the market.
- **Verify:** `admin()` and `pendingAdmin()` (zero) on the oracle; `keeper()`; thresholds per `Parameters.md`; configuration check clean.

### R6. `MS_OPS` compromise

- **Trigger:** an unplanned governance, router, adapter, hook, P1 `setHub`, role grant or revocation; an owner or threshold change on `MS_OPS` (`M-x` for each).
- **Goal:** limit loss; regain `MS_OPS`.
- **Who:** incident lead; Emergency Safe; honest `MS_OPS` owners; Oracle Safe.
- **Limits:** nothing on-chain bounds `MS_OPS` (D12). It is P1's admin, so it can unpause P1 and revoke the guardian; it can raise anything the emergency key lowers. Response is a race.
- **Steps:**
  1. The Emergency Safe lowers the hub borrow cap to current borrows and cuts borrow LTVs to 0 for names exposed to a repointed route (R16).
  2. If routes are being repointed to steal (over-borrow against a fake price) and borrowing is still possible, the Emergency Safe disables all operations on the hub (R17). It blocks repay and liquidation too, and `MS_OPS` can undo it, so use it only for an active theft.
  3. Optionally, the Oracle Safe pauses the listed names (`pauseAssets`, pre-built batch). That stops borrowing against Poppie-priced collateral as long as routes still point to the Poppie adapter.
  4. **Honest owners reach the threshold** (3 of 5): `swapOwner` or `removeOwner` the compromised owners first, then revert each malicious change. The configuration check's diff and the monitor's expected-state diff give the list.
  5. **Attacker holds the threshold:** no on-chain recovery. Publish a notice in the app and on social channels telling lenders and borrowers to exit; contact Euler; keep the Emergency Safe tightening as long as it is not revoked.
- **Verify:** `getOwners()` and `getThreshold()` on `MS_OPS`; configuration check clean; P1 not paused only after review.

### R7. Keeper halt latch

- **Trigger:** every cycle exits at once with `halted` (page), and the monitor reports the latch. The latch trips after 3 consecutive run-level failures (profile `keeper.halt_failure_streak`, 3; oracleSystem `internal/state/state.go` `State.RecordFailure`), or when a person runs `poppie state halt`. Run-level failures include RPC, signer, no chunk landing, keeper-address mismatch and low balance (`Keeper.md`, K-44). Unreadable keeper state is not a failed cycle: the keeper does not price; it pages `state_unavailable` and answers 503 (K-52).
- **Goal:** pushes resume only once the cause is fixed.
- **Who:** keeper operator.
- **Steps** (reference tooling `poppie state ...`; the latch is the `halt` field of the keeper state (`state.json`; on C the GCS object `gs://poppie-keeper-state/arbitrum-c/state.json`); on Fly prefix each command with `fly ssh console -C "/poppie ..."`):
  1. `poppie state show` shows the halt reason, time and failure streak.
  2. Fix the cause: RPC, KMS signing or timeout, low keeper balance, no chunk landing, or keeper-address mismatch. **An unexplained keeper-address mismatch may mean the keeper slot was changed: go to R5.**
  3. `poppie state unhalt --operator NAME --reason WHY`. The running service applies it within seconds and pushes resume on the next cycle.
  4. During an incident, `poppie state halt --operator NAME --reason WHY` stops pushes deliberately. D21 pauses still go out while halted (`Keeper.md`, K-46).
- **Verify:** the next cycle lands a `PricesRefreshed`; `halted` stops paging.

### R8. Reality trips, delisted and relisted holds

The reference keeper keeps these in the Reality book of its state (`state.json`; oracleSystem `internal/state/reality.go` `RealityBook`): trips for control changes and the delisted set for flagged tokens. The operator commands are `poppie state show`, `clear-trip --token 0x...|beacon`, `clear-delisted --token 0x...`, `release --label ...`; each takes `--operator` and `--reason`, is logged in `operator.log` and applied by the running service (on Fly: `fly ssh console -C "/poppie state ..."`). **Production should require a second person** for each clear (`Keeper.md`, K-55); the MVP tool does not.

- **Beacon upgrade** (`reality_beacon_changed`; halts **every** Reality name, so the whole hub goes stale within `maxPriceAge`):
  1. Review the new implementation as in section 5.7, ideally already done from Reality's notice.
  2. If balances or semantics changed (static `balanceOf`, `uiMultiplier`, `isDelisted`, `rebaseIndex() == 1e18`, no holder burn or seizure), do not clear: wind the hub down (R9 for every name).
  3. Otherwise accept it: in the reference keeper, set the reviewed implementation (`reality.implementation` in the embedded profile `internal/profile/profiles/arbitrum-c.json`, compiled into the binary) and redeploy, then `poppie state clear-trip --token beacon --operator NAME --reason WHY`. A beacon upgrade to the reviewed implementation does not trip (`reality_beacon_upgraded`, Info). Production should make the reviewed implementation configuration, not code, so it ships in minutes.
  4. Re-seed if any name went beyond the breaker while halted (R1).
- **Registry replaced** (`reality_registry_replaced`, per token):
  1. Find the new registry and whether Reality replaced it for every token or one.
  2. The reference keeper supports one registry per deployment (profile `reality.registry`). If the new registry becomes canonical for all tokens, update the configuration and rescan. If only one token moved, keep that name held and consider R9 for it.
  3. Clear the trip (`poppie state clear-trip --token 0x...`) only after review.
- **Delisted** (`reality_delisted`, page; the keeper stops pricing that name): R9 should already be complete. The Oracle Safe pauses the asset (`pauseAssets([token])`), so no stale-then-revived price can be used. Keep the hold.
- **Relisted** (`reality_relisted`, page; held until a human clears it):
  1. Ask Reality why. Check the RFQ is active again (`reality-api-snapshot.py`) and the market price is sane.
  2. To reopen: `poppie state clear-delisted --token 0x... --operator NAME --reason WHY` (removes it from the delisted set), re-seed if paused (R2), and reopen caps and LTVs as for a new listing (half the band ceiling, small caps).

### R9. Reality delisting wind-down

- **Trigger:** any early signal: a deal or delisting announcement in market data, a Reality notice, the ticker turning `inactive` in Reality's tickers API (Reality says ops will mark delisted names this way going forward, RE-21), or the name's RFQ turning inactive. The on-chain flag (`Delisted()`, `isDelisted()`) is the last signal, not the first.
- **Goal:** every position in the name closed or liquidated **before** the flag. After it, the token is worthless in the escrow and the RFQ exit is gone, while holders are paid in stables elsewhere (RE-18, RE-20).
- **Who:** `MS_OPS`; Emergency Safe; incident lead.
- **Steps:**
  1. **Close the supply cap** on the name's escrow to current supply (Emergency Safe, `setCaps`, via the governor). No new collateral.
  2. **Borrow LTV to 0** for the name on the hub (Emergency Safe, `setLTV(escrow, 0, liqLTV, 0)`). Accounts relying on it can no longer borrow; repay and liquidation continue.
  3. **Ramp the liquidation LTV down** (`MS_OPS`, `setLTV(escrow, 0, lowerLiqLTV, ramp)`). Policy is ≤ 5 points per call and a ramp ≥ 72 h (`../design/Design.md`, "Risk limits and what enforces them"). If the flag is sooner, use a shorter ramp and record why.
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
- **Duplicate open action** (`registry_duplicate_open`, page once): ask Reality to cancel it. Close the name's supply cap until it is cancelled. A name with an open action past its effective time should not have been listed (section 3.1).
- **Execution window changed** (`reality_execution_window_changed`, Error): read the new window. If it widened, rerun `reality-open-actions.py` and update the keeper's window (profile `reality.execution_window`, 2880 h = 120 days, and `reality.prune_after`) and the follower lookback (`follower.initial_lookback_blocks`).
- **Unexplained multiplier change** (`unexplained_multiplier_change`, page; the keeper skips, the name goes stale):
  1. Check the registry: actions executed on the token since the last accepted push (Arbiscan logs, `reality-open-actions.py`).
  2. Confirm with a second source: the corporate-action calendar, other issuers of the same stock, and Reality's published market price or a token-denominated RFQ quote.
  3. **One execution that matches a real split:** add the calendar entry: `poppie state calendar-add --ticker AAPL --type split|reverse_split|approval --ex-date YYYY-MM-DD --ratio R --operator NAME --reason WHY`. The calendar is part of the keeper state, so the next cycle sees it.
  4. **No execution, or two executions** (a duplicate): a calendar entry cannot clear it; the Reality gate requires exactly one executed action (`internal/reality/gate.go` `Gate`). Ask Reality to reverse it. If Reality states the new multiplier is economically correct (its own mint, redeem and RFQ price the token at equity × new multiplier, as for rHON, RE-21), accept it by setting the keeper's accepted multiplier and re-seeding if needed (R1). The reference keeper has no `poppie state` command for this (it would set the name's `last_multiplier` in the state); production should provide one.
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

- **Trigger:** `M-x (sequencer down)`; keeper `sequencer_gate` (Error). The keeper reads Chainlink's L2 sequencer uptime feed and does not push while down or for 20 min after a restart (profile `keeper.sequencer_grace`, KEEP-17).
- **Steps:** nothing on-chain can be done while the sequencer is down (Safe transactions do not land). After restart: wait out the grace; watch for names that come back beyond the breaker (R1); watch liquidations, which resume on the first push. Do not widen staleness to "help": it fires D21 and lets old prices be used.

### R13. Chainlink Data Streams outage

- **Trigger:** `M-x (every name skipped)`; keeper primary errors (invalid primary, zero mid, no session feed); HTTP 401 means an entitlement problem (`../evidence/TestInstanceC.md`, "Data Streams dev keys").
- **Steps:**
  1. Check Chainlink's status and the credentials. Escalate to Chainlink.
  2. Names go stale after `maxPriceAge`. Stale names block borrowing, so no extra freeze is needed.
  3. Do not push the second source's price (D11) and do not widen staleness.
  4. Only if a long outage leaves unhealthy accounts that cannot be liquidated: targeted `adminSetPrice` (R1, including its reference-keeper order) from two agreeing independent sources, intents registered, Oracle Safe decision. The price goes stale again after `maxPriceAge`.

### R14. All second sources down

- **Trigger:** `M-x (every second source unavailable during a priced session)`.
- **Steps:** the keeper fails closed: no push without a fresh agreeing quote. Escalate to the vendors; switch the keeper's configuration to the backup vendor if one is contracted (Keeper.md). **Never** point the second source at the primary or an echo, and never remove it to "unblock" pushes: a keeper with the gate on and no second source configured fails every cycle with `no_second_sources`, trips the halt latch on the third, and in the production tier refuses to start.

### R15. P1 guardian pause and unpause

- **Pause** (freeze service, Emergency Safe): `cast calldata "pause(address,uint256)" $HUB $SECONDS` to `$P1`, `$SECONDS ≤ maxPauseDuration`. A pause only extends an existing one. Renew before `pausedUntil` while the incident lasts.
- **Effect:** borrow reverts `Paused`; flash loans blocked; repay, liquidation, deposits and withdrawals continue.
- **Unpause** (`MS_OPS` only): `cast calldata "unpause(address)" $HUB` to `$P1`. After a D21 freeze, a control change that is to be undone is reverted **before** the unpause: reverting after it fires a new F2. A re-seed with `adminSetPrice` is not an F2: on a paused asset it pages (M-3) and the asset stays paused; on an unpaused asset it is the asset freeze (F1).
- **Verify:** `cast call $P1 "cfg(address)(bool,uint8,uint16,uint32,uint40,uint40,uint128,address,uint256)" $HUB --rpc-url $R`; the fifth field is `pausedUntil`. A simulated borrow reverts `Paused` while paused (as `c-check.sh` step G).

### R16. Emergency cap and LTV freeze

- **Who:** Emergency Safe (`CAPS_EMERGENCY_ROLE`, `LTV_EMERGENCY_ROLE`); the freeze service may lower hub borrow caps only.
- **Caps:** `setCaps(supply, borrow)` sent through the governor with the vault suffix. Hub borrow cap to current borrows stops new borrowing; an escrow supply cap to current supply stops new collateral. Never raw 0 (unlimited).
- **Borrow LTV:** `setLTV(escrow, newBorrowLTV, currentLiqLTV, 0)` through the governor with the hub suffix. The liquidation LTV must be unchanged or the call reverts (B1). At 0, every indebted account relying on that name freezes (no borrow, no withdraw) until it repays or adds collateral.
- **Undo:** `MS_OPS` raises; the cap steward can restore caps within its factor.
- **Verify:** `caps()` on the vault; `LTVFull(escrow)` on the hub.

### R17. Euler all-ops disable, and re-installing P1

- **When:** catastrophe only, such as an EVK or P1 bug being exploited where caps and the P1 pause do not bound it. Prefer the P1 pause: the disable blocks repay and liquidation too (`../evidence/TenderlyAnalysis.md`, "Governance and listing batches").
- **Disable** (Emergency Safe, `HOOK_EMERGENCY_ROLE`): `setHookConfig` through the governor with the vault suffix. The governor sets `(address(0), OP_MAX_VALUE − 1)`. On the hub this **replaces P1** in the hook slot.
- **Undo on the hub** (`MS_OPS`): `setHookConfig(P1, ops)` with the manifest's `hookOps` (20544 at launch; instance C uses 20579). P1's per-hub configuration survives in P1's storage.
- **Undo on an escrow** (`MS_OPS`): `setHookConfig(address(0), 32)`. **Never `(0, 0)`, which re-enables `skim`.**
- **Verify:** `hookConfig()` on each vault; the configuration check (P1 is the hook with the expected ops; `setHub` configured and not paused; escrows on the stock skim block).

### R18. Bad debt repayment from the reserve Safe

- **Trigger:** `M-x (account with debt and no collateral)`.
- **Steps:**
  1. Confirm no liquidation is pending and the collateral is gone or worthless.
  2. Read `cast call $HUB "debtOf(address)(uint256)" $ACCOUNT`.
  3. Reserve Safe batch: USDC `approve($HUB, amount)`, then hub `repay(amount, $ACCOUNT)`. Simulate, sign, execute.
  4. If the reserve cannot cover it: `MS_OPS` turns loss-sharing back on (`setConfigFlags` without `CFG_DONT_SOCIALIZE_DEBT`). Debt already orphaned before the switch is socialized only when a liquidation runs on the account (fork test before launch: POP-119). Disclose.
- **Verify:** `debtOf` is 0; the hub's share price no longer overstates assets.

### R19. Dividend larger than the breaker

- **Trigger:** keeper warning `dividend_exceeds_breaker` before the ex-date (KEEP-27; rehearsal variant V4 in `../evidence/RealitySplitRehearsal.md`).
- **Steps:**
  1. Before the ex-date: check the name's LTV buffer exceeds the dividend. If not, close its supply cap and cut its borrow LTV ahead (`../design/Design.md`, "Corporate actions", item 1).
  2. Prepare the `adminSetPrice` for the ex-date open: ex-dividend market price × multiplier.
  3. At the open the keeper skips the name (`guard_skip`) and it goes stale. Register the intent and land the `adminSetPrice` (R1, including its reference-keeper order). The keeper resumes.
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
  3. `MS_OPS` decides, with the price evidence, whether to keep the fixed rate (a short depeg) or route USDC to a market feed (a router `govSetConfig`; register the control intent with the monitor first, section 5.6).
- **Verify:** `paused` on P1 for each hub; caps read back; the router route for USDC matches the decision.
- **Who:** on-call; `MS_OPS` for the routing decision.

### R21. Other key compromise

- **Emergency Safe owner, freeze service or cap steward key:** a denial of service or bounded cap raises, not theft. `MS_OPS` revokes the role (governor `revokeRole`, P1 `revokeRole`), restores settings, and grants a new holder. Swap the owner on the Emergency Safe.

### R22. Key rotation

- **Trigger:** a key or Safe owner suspected compromised, or a planned move of an authority to a new key or contract.
- **Who:** the holders of each role, top down.
- **Rules:** every step is an on-chain write by a person. Simulate each batch first (section 5.4). Never paste private keys into a shell. Every step ends with a read that must show the new value; do not move on until it does. Register each planned change with the monitor (section 5.6).
- **Order:** rotate from the top of the trust chain down. A new keeper is pointless while an attacker still holds the admin that can replace it.
  1. Safe owners (if a Safe signer is compromised);
  2. oracle and adapter admin;
  3. router governance and vault governor;
  4. keeper (R4);
  5. re-seed prices if anything was paused (R2).

**1. Replace a Safe owner** (on the affected Safe, signed by the remaining honest owners):

```sh
cast call $SAFE "getOwners()(address[])" --rpc-url $R
cast call $SAFE "getThreshold()(uint256)" --rpc-url $R
# prevOwner = the owner listed just before oldOwner in getOwners(), or 0x…01 (SENTINEL) if oldOwner is first
cast calldata "swapOwner(address,address,address)" $PREV_OWNER $OLD_OWNER $NEW_OWNER
# or, to grow first and remove later:
cast calldata "addOwnerWithThreshold(address,uint256)" $NEW_OWNER $THRESHOLD
cast calldata "removeOwner(address,address,uint256)" $PREV_OWNER $OLD_OWNER $THRESHOLD
```

Check: `getOwners()` no longer lists the old owner; `getThreshold()` is unchanged (section 2.1). If the honest owners can no longer reach the threshold, the Safe is lost: recover the role from another Safe only if that Safe holds it (R5 step 4, R6 step 5).

**2. Move the oracle and adapter admin** (two steps: the current admin starts, the new admin accepts; the oracle's admin is the Oracle Safe, the adapter's is `MS_OPS`):

```sh
cast calldata "transferAdmin(address)" $NEW_ADMIN      # to $ORACLE from the Oracle Safe; to $ADAPTER from MS_OPS
cast calldata "acceptAdmin()"                          # to $ORACLE, then to $ADAPTER, from $NEW_ADMIN
cast call $ORACLE  "admin()(address)" --rpc-url $R      # == $NEW_ADMIN
cast call $ORACLE  "pendingAdmin()(address)" --rpc-url $R  # == 0x0
cast call $ADAPTER "admin()(address)" --rpc-url $R      # == $NEW_ADMIN
```

A pending transfer to a wrong address is cancelled by calling `transferAdmin` again with the right one before it is accepted.

**3. Router governance and vault governor** (`MS_OPS`):

```sh
cast calldata "transferGovernance(address)" $NEW_GOV          # to $ROUTER (one step)
cast calldata "grantRole(bytes32,address)" $ROLE $NEW_HOLDER  # on $GOV, then revokeRole(bytes32,address) for the old holder
cast calldata "setGovernorAdmin(address)" $NEW_GOV            # only to replace the governor itself, on the hub and every escrow
```

Check: `governor()` on the router; `hasRole(bytes32,address)` on the governor and P1 for every role and holder; `governorAdmin()` on the hub and every escrow in the manifest.

**4. Keeper:** R4 (failover to the standby key). The keeper service is stopped before `setKeeper`, so the old and new key never race nonces.

**5. Re-seed:** R2.

**After any rotation:**

- Update `roles` in `deployments/arbitrum-prod.json` and the monitor configuration file, then rerun the configuration check (section 3.2).
- Confirm the monitor alerted on each admin call, and record the incident.
- If any key was held anywhere outside KMS or a Safe, rotate it too.

## 8. Recommendations for the production build

| Topic | Recommended | Ticket |
| --- | --- | --- |
| Governor deployment | Deploy `GovernorAccessControlEmergencyV2` directly (Euler's audited code, outside the factory, which refuses a delay under 1 day) to keep D12's instant `MS_OPS`. Rerun B1–B3 on it | POP-14 |
| Control intents | The monitor accepts intents for planned control changes (`setKeeper`, thresholds, listings), so a planned failover does not pause borrowing (`Monitor.md`, section 5.3) | POP-119 |
| Standby keeper | A second key in the same key ring with the same IAM, never running. D14's intent (one signer process at a time) holds | POP-119 |
| Keeper-state tooling | A reviewed, two-person command with an audit log to clear Reality trips and delisted holds, release operator holds and accept a multiplier. Hand edits of keeper JSON are test-only | POP-119 |
| Reviewed Reality implementation | Configuration, pre-loaded from Reality's notice, so a reviewed upgrade does not need a rebuild | POP-119 |
| Reality delisting and merger notices | Reality's BD sends them to the same receiver as upgrade notices. Meanwhile rely on market data, tickers turning `inactive` and RFQ status | POP-107 |
| Debt orphaned before loss-sharing is switched on | Fork-test whether a liquidation socializes it (R18 step 4) before launch | POP-119 |
| Counsel | Narrow launch gate: screening and disclosures (section 6.2) | POP-120 |
| P1 hub ops | 20544 at launch; 20579 if counsel requires lender screening | POP-120 |
| Flash loans | Off at launch (D19). Turning them on is `MS_OPS` `setHub`; a P1 pause blocks them anyway | — |
| Weekends | Names stay unpriced at weekends until a second source covers them (D11). Rerun the payout-float and RFQ-limit reads once Reality's weekend session covers listed names (a one-stock pilot from 2026-12-19, batches from the week of 12-21; RE-22) | POP-118 |
| `MS_OPS` as role admin | `MS_OPS` is the governor's role admin and P1's admin, so a compromised `MS_OPS` can revoke every tightening key. Accepted at launch (D12); a separate role-admin Safe with a higher threshold can come once TVL justifies it | — |
| Rota sizing | Run the gap-frequency soak and the historical replay before sizing the rota (section 5.2) | POP-98 |
