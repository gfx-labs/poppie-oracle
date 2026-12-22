# Poppie v2 on Arbitrum: start here

Poppie v2 lends USDC on Euler V2 (Arbitrum One) against Reality rTokens. These docs are the recommended design and guidelines handed to the production team. They describe decided or implemented state only; open work is in Linear (project Euler v2, team Poppie). `production/` is the final recommendation; every other folder is rationale or evidence behind it.

## Project posture: MVP, not production-ready

The goal is a functional MVP and proof of concept handed to the production team. It is not meant to be 100% production-ready. The production team makes it production-ready mainly by swapping in paid tiers and real credentials, listed below. The reference keeper (oracleSystem `v3`) encodes this as two tiers: `test` starts with one WARN listing every relaxed guarantee; `production` refuses to start while any is missing (`poppie config validate --tier production` prints the list; `production/Keeper.md`, section 1). Instance C runs the second source (regular session), the read quorum, DON signature verification and the GCS state store; the KMS signer is implemented and not deployed there.

### MVP to production: what to swap

| Component | Test-tier stand-in today | What production needs | Ticket |
| --- | --- | --- | --- |
| Keeper signer | Local key (`KEEPER_PRIVATE_KEY`) on Fly. The GCP KMS signer is implemented and tested, not deployed | A KMS HSM key on a dedicated key ring (K-56, K-59) | POP-119 |
| Keeper state store | No stand-in: C runs the GCS store since 2026-12-21 (generation preconditions; bucket `poppie-keeper-state` with versioning and a 30-day noncurrent lifecycle). The file store is the option when the profile omits `state` | Nothing to swap: the production tier requires the GCS store (K-51) | POP-124 |
| RPC | The read quorum is implemented in the reference. C runs three free endpoints (arb1, publicnode, drpc) with the log scan on arb1, the only free endpoint that serves the keeper's log filter (100k blocks) | Paid providers: two or more independent with a quorum (three recommended), and a paid log RPC (K-71, K-72) | POP-119 |
| Second price source (D11) | Alpaca free IEX feed, gate on for the regular session only (tolerance 1%, max quote age 5 min, placeholders). Extended hours and overnight are planned skips: IEX trades 08:00-17:00 ET | One or two contracted real-time vendors that cover the priced sessions, tolerances calibrated (K-15 to K-22) | POP-119, POP-118 |
| Data Streams DON signature verification | Implemented in the reference: off-chain ECDSA, f+1 distinct signers from the Arbitrum verifier proxy config (K-14) | Nothing to swap: the production tier refuses to start without it | POP-123 |
| Paging | Discord webhook from the keeper | A paging tool with escalation, acknowledgement and an API (`production/Monitor.md`, section 8) | POP-119 |
| Monitor and freeze service | Built as a reference (watcher, catalogue, freeze service) on instance C; results in `arbitrumTest/Monitor.md`. The P1 pause ran live on C; the borrow-cap freeze is fork-tested only (C has no governor). The F1 asset freeze runs in the keeper | Paging vendor, KMS/HSM freeze keys, a paid log RPC, governor and Safes, the intent registry, risk metrics R1-R10 and positions, and the rest of the not-built list (`production/Monitor.md`, section 8.1) | POP-114, POP-119 |
| Deploy roles | Dev wallet (EOA) holds every admin role on instance C | Safes and KMS keys for every role, deploy from a fresh EOA then hand-off (`production/Operations.md`, section 4) | POP-14 |
| Calibration values | Placeholders in `production/Parameters.md` | Calibrated values from shadow data | POP-118 |
| Counsel positions | Open | Positions recorded on the items in `production/Operations.md`, section 6.2 | POP-120 |
| P1 audit | Not audited | Audit findings closed before launch | POP-100 |

## Launch configuration (decided)

- One Reality USDC hub (D20); the audited v1 oracle and adapter (tag `v1-bsc`), redeployed unchanged; stock Euler.
- P1 `HubGuard` on the hub (D19): hourly borrow limit, guardian pause, borrower screening; fee 0 (D16); flash loans off.
- Escrows on the stock hook config `(address(0), OP_SKIM)`; no Euler Earn; no timelocks (D12, D13).
- Oracle Safe for the oracle admin; `MS_OPS` through `GovernorAccessControlEmergency`; one KMS keeper key with a standby (D12–D14).
- D21 automated freeze: the asset freeze (F1) is built in the reference keeper (in-process); the control freeze (F2) is built as a reference in the monitor's freeze service: its P1 pause half ran live on C (`arbitrumTest/Monitor.md`, section 4), and the borrow-cap freeze is fork-tested only (C has no governor) (`production/Monitor.md`, section 5).
- Exit through third parties via Reality's RFQ (CoW, 0x, 1inch Fusion, UniswapX) and the Uniswap pools; no KYB redemption and no Poppie liquidator (D9).
- Deploy with the current scripts from a fresh EOA, then hand every role to the KMS keys and Safes (`production/Operations.md`, section 4).
- xStocks and other issuers parked (POP-72); P2 escrow guard parked; the P3–P5 hardening contracts were deleted (git history, tag `pre-handoff-2026-12`).

## Start here, by role

- **Production build team:** `production/Parameters.md` → `production/Operations.md` (roles, checks, launch, runbooks) → `production/Keeper.md` → `production/Monitor.md`.
- **Reviewer or auditor:** `design/Design.md` (D1–D21, risk register, R1–R10) → `design/P1-HubGuard.md` → `evidence/Contracts.md` → `arbitrumTest/Monitor.md`.
- **Risk and issuer:** `issuerResearch/Reality.md` → `evidence/TenderlyAnalysis.md`.
- **One-page summary:** `Overview.md`.

## Sources of truth

- **Recommendations:** `production/` only.
- **Expected on-chain state:** `deployments/arbitrum-prod.json` (planned launch) and `deployments/arbitrum-c.json` (test instance C), checked by `script-lending/CheckConfig.s.sol` (`FOUNDRY_PROFILE=arb-lending`, `STRICT=1`; what it checks: `production/Operations.md`, section 3.2).
- **Open work:** Linear. Live tickets:

| Ticket | Scope |
| --- | --- |
| POP-118 | Calibration and launch values (every Placeholder in `production/Parameters.md`) |
| POP-119 | Production keeper and monitor build: owner, repo and infrastructure, second-source vendors, RPCs, the D21 freeze service and amendments (including where the D21 trigger lives), paging, standby keeper, operator tools |
| POP-122 | Reference keeper v3 (oracleSystem `v3`): phased rewrite and soak on instance C |
| POP-123 | Data Streams DON signature verification (K-14); implemented in the reference |
| POP-124 | GCS keeper state store (K-51); implemented in the reference and used by instance C since 2026-12-21 |
| POP-120 | Counsel items: screening, lender screening, account freeze, claims, non-US securities, disclosures, tax, Reality's entity and custody |
| POP-14 | Deploy and listing scripts: governor deploy path, `CheckConfig` invariants, hub-list scripts and two-hub fork test, KMS deploy |
| POP-99 | Reality gaps in the reference keeper: dividend cross-check (K-38) and Ethereum support (K-40). Action-change alert (K-29) and reorg handling (K-35) are implemented |
| POP-100, POP-33 | P1 audit (Euler funding) and P1 at launch |
| POP-106 | Data Streams production asks (24/7 product, rate limit, subscription dates); every listed name is readable on the dev key |
| POP-107, POP-96 | Reality follow-ups (including executed-fill and weekend exit evidence); registry open-action cancels |
| POP-98 | Test instance C |
| POP-110 | Post-quantum keeper account and Safe owners |
| POP-111 | rToken limit orders in the app |
| POP-114 | Reference monitor (built on C; `arbitrumTest/Monitor.md`) |
| POP-129 | Reference monitor soak on Fly (48 h, restarted 2026-12-22 17:35 UTC after the M-68 fix) |
| POP-115 | Rate curve (IRM) method |
| POP-72 | Later issuers |
| POP-95, POP-109 | BSC keeper fixes |

## Folder map

| Folder | Contents |
| --- | --- |
| `production/` | `production/Parameters.md` (values, method, status, manifest keys), `production/Operations.md` (roles and keys, listing checks, `CheckConfig`, launch, on-call, runbooks R1–R22), `production/Keeper.md` (requirements K-n, codes, configuration, vendors), `production/Monitor.md` (alert catalogue M-n, D21 freeze) |
| `design/` | `design/Design.md` (rationale and decisions D1–D21), `design/P1-HubGuard.md` (P1 specification, code map, audit scope), `design/KeeperAccount.md` (post-quantum keeper slot; implemented, not deployed) |
| `arbitrumTest/` | `arbitrumTest/README.md` (index), `arbitrumTest/Monitor.md` (reference monitor and freeze service: fork timing, failure drills, live staging on C) |
| `evidence/` | `evidence/Contracts.md` (oracle, adapter and stock Euler findings), `evidence/Keeper.md` (keeper prototype findings), `evidence/TenderlyAnalysis.md` (exit route, exit depth, fixtures, governance batches), `evidence/RealitySplitRehearsal.md`, `evidence/TestInstanceC.md`; raw data in `evidence/data/` |
| `issuerResearch/` | `issuerResearch/README.md` (issuer comparison), `issuerResearch/Reality.md`, `issuerResearch/xStocks.md`, `issuerResearch/Robinhood.md`, `issuerResearch/Dinari-Ondo.md`, `issuerResearch/HONx-Multiplier-Incident.md`; raw data in `issuerResearch/data/` |

## Code and tools map

- `src/`: the oracle and adapter, identical to `v1-bsc` (`test-peripheral/guard.sh` checks it).
- `src/peripheral/capability/`: P1 (`HubGuard.sol`, `hub/`) and the parked P2 (`EscrowGuard.sol`, `escrow/`); `src/peripheral/pq/`: `KeeperAccount` (not deployed).
- `test-peripheral/` (`FOUNDRY_PROFILE=peripheral`); `eval/` (evaluation suites behind `evidence/Contracts.md`); `test-arb/` (`FOUNDRY_PROFILE=arb-lending`).
- `script-lending/`: deploy (`DeployV2Arb`), listing (`ListRealityArb`), `CheckConfig`. `script/arbitrum/`: test-instance and analysis tools.
- oracleSystem branch `v3` (github.com/jbarber13/poppieKeeper): the reference keeper, one Go process (`cmd/poppie`, `internal/keeper`; README there). liteUi `admin/`: the test admin UI. Both are reference implementations, not the production build.

## Test instance C

Instance C has run on Arbitrum One since 2026-12-03 and runs the launch configuration as stage S1 since 2026-12-11: P1 on the hub, the stock skim block on 89 escrows, 84 Reality names listed and 83 seeded, the reference keeper hosted with live Data Streams, the stock gate on for the regular session, a three-endpoint read quorum and DON signature verification (oracleSystem `v3` since 2026-12-18). Instances A and B were retired on 2026-12-03. Details: `evidence/TestInstanceC.md`.

## IDs

- **Decisions** D1–D21: `design/Design.md`, "Decisions". **Risk metrics** R1–R10: `design/Design.md`, "Risk metrics". **Runbooks** R1–R22: `production/Operations.md`, section 7. **Keeper requirements** K-n: `production/Keeper.md`. **Alerts** M-n and the D21 freezes F1, F2: `production/Monitor.md`.
- **Findings:** RE, XS, RH, DN, ON in `issuerResearch/`; KEEP in `evidence/Keeper.md` (KEEP-1 in `evidence/Contracts.md`); A, B, DIV, PATH, PAUSE in `evidence/Contracts.md`.
- **Parameter status:** Recommended, Placeholder, Calibrated (`production/Parameters.md`, section 1). **Control labels:** [v1], [Euler], [P1], [Safe], [Policy] (`design/Design.md`, "How to read the controls").

## Conventions

- Dates are UTC, ISO format.
- Values cite their source: a manifest key, a `file:line` in this repo, or a file and function in oracleSystem `v3`.
- No open questions in docs: an item that depends on a third party or a later decision names its Linear ticket.
