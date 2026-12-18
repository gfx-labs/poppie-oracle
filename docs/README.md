# Poppie v2 on Arbitrum: start here

Poppie v2 lends USDC on Euler V2 (Arbitrum One) against Reality rTokens. These docs are the recommended design and guidelines handed to the production team. They describe decided or implemented state only; open work is in Linear (project Euler v2, team Poppie). `production/` is the final recommendation; every other folder is rationale or evidence behind it.

## Launch configuration (decided)

- One Reality USDC hub (D20); the audited v1 oracle and adapter (tag `v1-bsc`), redeployed unchanged; stock Euler.
- P1 `HubGuard` on the hub (D19): hourly borrow limit, guardian pause, borrower screening; fee 0 (D16); flash loans off.
- Escrows on the stock hook config `(address(0), OP_SKIM)`; no Euler Earn; no timelocks (D12, D13).
- Oracle Safe for the oracle admin; `MS_OPS` through `GovernorAccessControlEmergency`; one KMS keeper key with a standby (D12–D14).
- D21 automated freeze: specified, not yet built.
- Exit through third parties via Reality's RFQ (CoW, 0x, 1inch Fusion, UniswapX) and the Uniswap pools; no KYB redemption and no Poppie liquidator (D9).
- Deploy with the current scripts from a fresh EOA, then hand every role to the KMS keys and Safes (`production/Operations.md`, section 4).
- xStocks and other issuers parked (POP-72); P2 escrow guard parked; the P3–P5 hardening contracts were deleted (git history, tag `pre-handoff-2026-12`).

## Start here, by role

- **Production build team:** `production/Parameters.md` → `production/Operations.md` (roles, checks, launch, runbooks) → `production/Keeper.md` → `production/Monitor.md`.
- **Reviewer or auditor:** `design/Design.md` (D1–D21, risk register, R1–R10) → `design/P1-HubGuard.md` → `evidence/Contracts.md`.
- **Risk and issuer:** `issuerResearch/Reality.md` → `evidence/TenderlyAnalysis.md`.
- **One-page summary:** `Overview.md`.

## Sources of truth

- **Recommendations:** `production/` only.
- **Expected on-chain state:** `deployments/arbitrum-prod.json` (planned launch) and `deployments/arbitrum-c.json` (test instance C), checked by `script-lending/CheckConfig.s.sol` (`FOUNDRY_PROFILE=arb-lending`, `STRICT=1`; what it checks: `production/Operations.md`, section 3.2).
- **Open work:** Linear. Live tickets:

| Ticket | Scope |
| --- | --- |
| POP-118 | Calibration and launch values (every Placeholder in `production/Parameters.md`) |
| POP-119 | Production keeper and monitor build: owner, repo and infrastructure, second-source vendors, RPCs, the D21 freeze service and amendments, paging, standby keeper, operator tools |
| POP-120 | Counsel items: screening, lender screening, account freeze, claims, non-US securities, disclosures, tax, Reality's entity and custody |
| POP-14 | Deploy and listing scripts: governor deploy path, `CheckConfig` invariants, hub-list scripts and two-hub fork test, KMS deploy |
| POP-99 | Reality gaps in the reference keeper (K-29, K-35, K-37, K-38, K-40) |
| POP-100, POP-33 | P1 audit (Euler funding) and P1 at launch |
| POP-70 | Exit-route evidence (executed fill at size, repeats, weekends) |
| POP-106, POP-108 | Data Streams entitlements; 24/5 alignment |
| POP-107, POP-96 | Reality follow-ups; registry open-action cancels |
| POP-98 | Test instance C |
| POP-110 | Post-quantum keeper account and Safe owners |
| POP-111 | rToken limit orders in the app |
| POP-114 | Reference monitor prototype |
| POP-115 | Rate curve (IRM) method |
| POP-72 | Later issuers |
| POP-95, POP-109 | BSC keeper fixes |

## Folder map

| Folder | Contents |
| --- | --- |
| `production/` | `production/Parameters.md` (values, method, status, manifest keys), `production/Operations.md` (roles and keys, listing checks, `CheckConfig`, launch, on-call, runbooks R1–R22), `production/Keeper.md` (requirements K-n, codes, configuration, vendors), `production/Monitor.md` (alert catalogue M-n, D21 freeze) |
| `design/` | `design/Design.md` (rationale and decisions D1–D21), `design/P1-HubGuard.md` (P1 specification, code map, audit scope), `design/KeeperAccount.md` (post-quantum keeper slot; implemented, not deployed) |
| `evidence/` | `evidence/Contracts.md` (oracle, adapter and stock Euler findings), `evidence/Keeper.md` (keeper prototype findings), `evidence/TenderlyAnalysis.md` (exit route, exit depth, fixtures, governance batches), `evidence/RealitySplitRehearsal.md`, `evidence/TestInstanceC.md`; raw data in `evidence/data/` |
| `issuerResearch/` | `issuerResearch/README.md` (issuer comparison), `issuerResearch/Reality.md`, `issuerResearch/xStocks.md`, `issuerResearch/Robinhood.md`, `issuerResearch/Dinari-Ondo.md`, `issuerResearch/HONx-Multiplier-Incident.md`; raw data in `issuerResearch/data/` |

## Code and tools map

- `src/`: the oracle and adapter, identical to `v1-bsc` (`test-peripheral/guard.sh` checks it).
- `src/peripheral/capability/`: P1 (`HubGuard.sol`, `hub/`) and the parked P2 (`EscrowGuard.sol`, `escrow/`); `src/peripheral/pq/`: `KeeperAccount` (not deployed).
- `test-peripheral/` (`FOUNDRY_PROFILE=peripheral`); `eval/` (evaluation suites behind `evidence/Contracts.md`); `test-arb/` (`FOUNDRY_PROFILE=arb-lending`).
- `script-lending/`: deploy (`DeployV2Arb`), listing (`ListRealityArb`), `CheckConfig`. `script/arbitrum/`: test-instance and analysis tools.
- oracleSystem `v2` (github.com/jbarber13/poppieKeeper): the reference keeper and test tooling (`V2.md` there). liteUi `admin/`: the test admin UI. Both are reference implementations, not the production build.

## Test instance C

Instance C has run on Arbitrum One since 2026-12-03 and runs the launch configuration as stage S1 since 2026-12-11: P1 on the hub, the stock skim block on 89 escrows, 83 Reality names listed and 73 seeded, the reference keeper hosted with live Data Streams. Instances A and B were retired on 2026-12-03. Details: `evidence/TestInstanceC.md`.

## IDs

- **Decisions** D1–D21: `design/Design.md`, "Decisions". **Risk metrics** R1–R10: `design/Design.md`, "Risk metrics". **Runbooks** R1–R22: `production/Operations.md`, section 7. **Keeper requirements** K-n: `production/Keeper.md`. **Alerts** M-n and the D21 freezes F1, F2: `production/Monitor.md`.
- **Findings:** RE, XS, RH, DN, ON in `issuerResearch/`; KEEP in `evidence/Keeper.md` (KEEP-1 in `evidence/Contracts.md`); A, B, DIV, PATH, PAUSE in `evidence/Contracts.md`.
- **Parameter status:** Recommended, Placeholder, Calibrated (`production/Parameters.md`, section 1). **Control labels:** [v1], [Euler], [P1], [Safe], [Policy] (`design/Design.md`, "How to read the controls").

## Conventions

- Dates are UTC, ISO format.
- Values cite their source: a manifest key, a `file:line` in this repo, or a file and function in oracleSystem `v2`.
- No open questions in docs: an item that depends on a third party or a later decision names its Linear ticket.
