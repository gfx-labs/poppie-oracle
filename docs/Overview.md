# Poppie v2 on Arbitrum: Overview

*Nov 16, 2026; launch plan updated Dec 1 (Reality primary; triage rubric) and Dec 10 (D19 amended: P1 hub guard at launch). A one-page comparison of the two candidate designs. One-pagers: `docs/zeroContracts/Overview.md`, `docs/peripheralContracts/Overview.md`. Full detail: each folder's `Design.md`.*

## What Poppie is building

USDC lending on Euler V2 (Arbitrum) against tokenized US stocks and ETFs. Reality rTokens (Bitget) are the primary launch assets (D10, decided 2026-12-01); the launch name count and caps are not set yet. The long-term goal is about 500 names. Lenders earn interest; borrowers post stock tokens as collateral.

Both designs reuse Poppie's audited BSC oracle unchanged and the standard Euler contracts. They differ in one choice:

- **Zero-contract:** Poppie writes no new contracts. Risk is controlled by limits set in advance, Euler's built-in controls and off-chain policy.
- **Peripheral-contract:** Poppie adds up to five small contracts around the same core.

**Official plan (D19, amended 2026-12-10): launch with the zero-contract baseline plus one Poppie contract, the P1 hub guard, on every hub. Launch is gated on P1's audit, proposed for Euler funding (POP-100). P2 is parked; the hardening contracts are not planned.** (D19 as decided on 2026-12-01 launched with no Poppie contracts and added P1 afterwards; it was changed because the hourly borrow limit is the one control nothing off-chain can replace, and Euler auditing P1 removes most of its launch cost.) Every open item is sorted with the triage rubric below ("Triage rubric"). In short:

- **Capability:** the hub guard P1 (hourly borrow limit; fee module deployed at 0 bps). At launch, audited ("Euler audit proposal").
- **Speed:** controls that only make an honest response faster: P1's guardian pause (it takes the hub hook slot, so Euler's `HookTargetGuardian` is not used, D15), the emergency key and the cap steward (D12).
- **Hardening:** the oracle admin guard (P3), keeper forwarder (P4), router governor (P5) and all timelocks. Not planned; risks they bound are handled off-chain first.

## At a glance

The launch configuration (D19, amended) sits between the two columns: the zero-contract baseline plus P1 on every hub.

| | Zero-contract | Peripheral-contract |
| --- | --- | --- |
| New code to audit | None | About 5 contracts, about 90–290 lines each (launch: P1 only, ~297 nLOC) |
| Time to launch | Sooner | Later by the build and audit time (launch: P1's audit is the gate) |
| Can Poppie code block borrowing? | No | Yes, if a contract has a bug, until it is removed (launch: P1 is in the borrow path) |
| Integrators | Call Euler directly | Must batch each borrow with the fee (Poppie's SDK does this); not at launch, where P1's fee is 0 bps |
| Keys to secure | Fewer | Adds guardian, scheduler and denylist keys (each can only tighten) |
| Oracle admin | Plain Safe, as on BSC (fast, unbounded; D13) | Small fixes instant, large ones delayed or second-approved (P3, hardening) |
| Main appeal | Simple, cheap, fast | Capabilities: an hourly borrow limit, an enforced fee, and screening of callers who skip the app and SDK. Hardening: a fast, bounded oracle admin |

## Risk management: who bounds each risk better

| ID | Risk | Zero-contract | Peripheral-contract | Better |
| --- | --- | --- | --- | --- |
| G1 | **Fast loss** (fake collateral, bad price, stolen issuer key) | Borrow caps kept just above current borrows and raised daily | An hourly borrow limit per hub | Peripheral |
| G2 | **Response speed** | Emergency key freezes caps or LTVs in seconds; optional fixed-time hub pause (Euler's `HookTargetGuardian`) | Same, plus pauses the guardian can renew (P1; at launch, D15) | Similar |
| G3 | **Oracle admin compromised, and gap fixes** | Fast and unbounded (Safe), or bounded and slow (timelock: every gap fix and re-seed waits) | Fast and bounded: ±X% instant, larger moves delayed or second-approved | Peripheral (hardening: an honest plain Safe is already fast) |
| G4 | **Price keeper key stolen** | Can wipe every price with one key; the key lives in Google Cloud KMS, used only by the keeper (D14) | Can wipe at most N prices per budget window | Similar |
| G5 | **Ops multisig compromised** | Optional delay on loosening changes | Same | Equal |
| G6 | **Price route overwritten** | `MS_OPS` governs the router directly; alerts on every change (no timelock at launch) | Listings instant, overwrites delayed | Similar |
| G7 | **Sanctioned or stolen funds** | Issuer tokens and USDC block listed addresses on-chain; Poppie screens the rest in its app and SDK | Also blocked on-chain for direct hub deposits and borrows, except deposits through Earn vaults | Peripheral (narrow) |
| G8 | **Issuer maintenance windows** | Issuer's own pause reverts on-chain; app and SDK block the rest | Also enforced on-chain where the issuer doesn't pause | Marginal |
| G9 | **Origination fee** | Only charged through Poppie's app and SDK | Charged on every borrow | Peripheral (revenue) |
| G10 | **Flash loans** | On or off; paused with a `HookTargetGuardian` pause | On, off or paused (no flash fee); P1 at launch, flash off | Marginal |
| G11 | **One account too large** | Alert only | Optional per-sub-account cap in a hub, checked on borrow (easy to dodge) | Marginal |
| G12 | **Cap upkeep** | Borrow caps raised daily by an automated, bounded key; users can hit "cap reached" on busy days | No daily raises; large borrows may wait for the next hour | Peripheral |

**Why limits set in advance matter.** In April 2026 an attacker forged about $292M of a bridged token and borrowed about $230M from Aave against it within minutes. A multisig takes minutes to hours to sign. So in both designs the real bound on a loss is the caps and limits already in place, not how fast the team reacts.

**Neither design can:**

- seize, freeze or return stolen funds;
- stop an issuer from minting, burning or changing a token, beyond capping exposure to it;
- liquidate a position while its stock market is closed, or create buyers for seized collateral;
- block an attacker before they appear on a sanctions list;
- stop the ops multisig changing vault settings (a timelock only delays it).

## Triage rubric

Every open item, now and in future, is sorted by three questions, in order:

1. **Can honest keys plus correct off-chain code already do it?** If not, it is a **capability**: a reason to build a contract.
2. **If yes, does it only make it faster?** Then it is **speed**. Keep it if a stock contract gives it.
3. **Otherwise it is hardening.** If it is on-chain, grade it by the worst a compromised holder of the key can do with the control absent: theft or full control is **High**, denial of service is **Medium**, a nuisance is **Low**. Where `oracleSystem` (keeper, monitor, KMS) can be hardened to a similar effect, do that instead of adding a contract.

Linear tracks the class on each ticket (label group `tier`).

## What each contract and control adds

The code follows the tiers: `src/peripheral/capability/` holds P1 and P2, and `src/peripheral/hardening/` holds P3, P4 and P5. EVK allows one hook target per vault, so each guard is one contract made of feature modules (`capability/hub/`, `capability/escrow/`).

| Feature | Module or control | Class | Why | Plan |
| --- | --- | --- | --- | --- |
| Hourly borrow limit per hub (G1, G12) | P1 `HubBorrowLimit` | **Capability** | Caps bound the stock of borrows, not the flow; nothing off-chain stops a direct `borrow` burst | **At launch** on every hub, once audited (Euler proposal, POP-100). Limit per hub from POP-43 |
| Origination fee on every borrow (G9) | P1 `HubOriginationFee` | **Capability** | A direct `borrow` skips the SDK's fee | Deployed at 0 bps at launch; switched on with `setHub` when the fee is set (operational decision, POP-43) |
| Per-account debt cap (G11) | P1 `HubDebtCap` | Capability, weak | EVK caps are per vault; easy to split across sub-accounts | Optional module, off (cap 0) |
| Sanctions on direct hub callers (G7) | P1 `HubScreening` | Capability | A listed address can call the hub directly | **Always on for `borrow`:** P1 checks the borrower's owner and the receiver against the Chainalysis oracle and the denylist; there is no off switch. Lender screening is on only if deposit and mint are hooked. Whether to keep it is open (POP-55) |
| Renewable hub pause, flash switch (G2, G10) | P1 `HubGuardianPause` | Speed | The governor can disable operations; a guardian is faster. Stock: `HookTargetGuardian` | **At launch** (D15): the guardian pauses borrow and flash loans for up to `maxPauseDuration`, renewable, no cooldown; only the admin unpauses. Flash loans off |
| Escrow `skim` refused (Reality dividends, RE-9) | P2 `EscrowSkimBlock` | Not needed | Stock hook config `(address(0), OP_SKIM)` already does it | Use the hook config on every Reality escrow |
| Issuer maintenance windows (G8) | P2 `EscrowWindows` | Not needed | The issuer's own pause reverts on-chain; the app and SDK block the rest | Dropped |
| Escrow deposit pause | P2 `EscrowDepositPause` | Speed | The emergency key sets the supply cap to current supply | Not needed while P2 isn't built |
| Account freeze, escrow screening | P2 `EscrowFreeze`, `EscrowScreening` | Capability | No stock contract blocks one account | Out of scope for now (POP-55); P2 parked |
| Emergency key, cap steward | Euler `GovernorAccessControlEmergency`, `CapRiskSteward` (D12) | Speed | `MS_OPS` can tighten and raise caps; these do it in seconds | At launch |
| Bounded oracle admin (G3) | P3; or an oracle timelock (D13) | Hardening, **High** (any price, instantly: theft) | An honest Safe already fixes gaps at once | Not at launch. Off-chain: signer hygiene, decoded and simulated review, alerts on every admin call |
| Keeper pause budget (G4) | P4; or a keeper Safe with push-only roles | Hardening, **Medium** (pause every price: denial of service) | The keeper never pauses (PAUSE-1) | Not at launch. Off-chain: the key in Google Cloud KMS, used only by the keeper, IAM-limited; `setKeeper` runbook (D14) |
| Delayed route overwrites (G6) | P5; or a router timelock | Hardening, **High** (repoint a route: theft) | Correct listings need no delay | Not at launch. Off-chain: alerts on every router change |
| Delayed vault governance (G5) | Euler's wildcard timelock (D12) | Hardening, **High** (any LTV, route or hook: full control) | — | Not at launch. Off-chain: alerts, decoded review |
| Multiplier check in P4 | Future idea | Hardening, Medium | The keeper already checks every multiplier step against the registry and calendar (KEEP-25) | Dropped |

**A timelock could be a capability in one case:** a public, on-chain notice period for depositors and integrators, which off-chain code can't give. Revisit D12 and D13 if a partner (for example Euler's listing perspectives or an Earn curator) requires one.

**Not mitigated by any contract:** seizing or returning funds.

## Costs

| | Zero-contract | Peripheral-contract |
| --- | --- | --- |
| Contract audit | None (oracle and adapter already audited) | About 5 small contracts plus their Euler integration; cost not yet estimated (POP-50) |
| Engineering | Deployment scripts, keeper, monitoring | The same, plus writing and testing 5 contracts; estimate: POP-50 |
| Launch delay | None | Estimate: POP-50. At launch (P1 only): P1's audit and its findings closed (POP-100) |
| Running cost | Keeper about 0.00009 ETH per run at today's gas (71 names) | Slightly more gas per borrow, deposit and price push |
| Operations | Daily automated cap raises; oracle fixes wait for the timelock (or, without one, need the full oracle multisig and are unbounded); listings queued ahead | No daily raises; small oracle fixes instant; more keys to hold |

## Recommendation

**Decided (D19, amended 2026-12-10): launch with one Poppie contract, the P1 hub guard; P2 parked; hardening not planned.** (D19 of 2026-12-01 launched with zero Poppie contracts and added P1 afterwards.)

1. **At launch, P1 on every hub and no timelocks:**
   - oracle admin: a plain Oracle Safe, as on BSC (2-of-3, no timelock) (D13);
   - keeper: one key in Google Cloud KMS, used only by the keeper service (D14); no keeper Safe or Zodiac Roles;
   - vault governance: Euler's emergency governor with `MS_OPS` instant, an emergency key and the cap steward (D12); router governed by `MS_OPS`;
   - hubs: the P1 hub guard (D15): hourly borrow limit (per hub, POP-43), fee module at 0 bps, flash loans off, debt cap off, guardian pause; `MS_OPS` is its admin;
   - every escrow: `skim` disabled with the stock hook config `(address(0), OP_SKIM)`; no escrow hook;
   - hub topology (D20, 2026-12-11): one USDC hub per issuer; **launch is one hub, the Reality hub, with Reality rTokens only**. Bands are per-name LTV and cap tiers inside a hub. A second issuer's hub comes after the scripts take a hub list and a two-hub fork test passes (POP-14).
2. **Launch gate: P1's audit.** It is proposed for Euler funding, in exchange for adding it to Euler's public periphery ("Euler audit proposal", POP-100). If Euler declines or the timing doesn't fit, Poppie funds the audit or launches the zero-contract baseline and adds P1 later (the 2026-12-01 plan). P1 and P2 follow Euler's conventions (roles, licence, `BaseHookTarget`).
3. **P2 is parked:** the stock hook config replaces its skim block, and with sanctions and freezes out of scope its other features are not needed.
4. **Hardening (P3–P5, timelocks): not planned,** after hardening the off-chain side first.

Test evidence: instance C runs the launch configuration as stage S1 (`docs/arbitrumTest/Instances.md`, POP-98).

## Euler audit proposal

Euler already ships small single-purpose hook targets in `evk-periphery` (`HookTargetGuardian`, `HookTargetAccessControl`, `HookTargetAccessControlKeyring`, `HookTargetMarketStatus` for tokenized stocks' market hours, `HookTargetStakeDelegator`, `HookTargetTermsOfUse`). None limits borrow velocity or charges an origination fee. P1 fills that gap and has nothing Poppie-specific in it.

| Scope | Files | nLOC (non-blank, non-comment) |
| --- | --- | --- |
| P1 core: `HubGuard`, `HubGuardStorage`, `HubBorrowLimit`, `HubOriginationFee`, `HubGuardianPause` | 5 | 193 |
| P1 optional modules: `HubDebtCap`, `HubScreening` | 2 | 50 |
| Shared access control (`GuardAccessControl`) and interfaces | 3 | 54 |
| **P1 total** (Euler conventions, 2026-12-02) | **10** | **~297** |
| P2 (parked) | 7 | 220 |
| Hardening P3–P5 (not proposed) | 3 + interfaces | ~395 |

Details and the case for and against: `docs/peripheralContracts/EulerAuditProposal.md`.

## Risks shared by both designs

1. **Reality's exit liquidity.** Reality rTokens are the primary launch assets (D10). Supply sits with two or three Reality-linked addresses, and the only on-chain market is four Uniswap pools of about $190k each (RE-10). Reality's own RFQ is reachable without registration through UniswapX, CoW, 0x and 1inch Fusion, at $12k–$96k per trade by name in every session (weekends from about 2026-12-19). It settles in one transaction: thousands of fills are on record, including third-party arbitrage contracts, and a liquidation plus RFQ sale passes in simulation (RE-20). A quote at size for a liquidator is still unproven, and repeated trades are absorbed only on Reality's word (hedge-based, RE-21). Registered redemption needs KYB and is ruled out (D9, RE-19). Poppie runs no liquidator; third parties must step in, and caps (not set yet) must fit the exit that exists (POP-70).
2. **Price coverage.** Chainlink Data Streams has equity feeds for about 71 underlyings on Arbitrum; Reality names are priced off them. Vendor choice is on hold (POP-84). No second price source quotes overnight, so names are not priced (and cannot be borrowed against or liquidated) overnight until one does.
3. **Issuer keys.** Reality's admin Safe can change a token's multiplier at any time, and one beacon upgrades every rToken with no timelock (RE-2, RE-7). The token implementation is verified, but the beacon, registry, manager and RFQ contracts are not (RE-20, RE-21). Partners, Poppie included, get about a month's notice of upgrades (RE-19, RE-21). A bug in Reality's cancellation flow left 34 registry actions executable, some of which would repeat a split already applied (none on a listed name; cancels promised, RE-19). Robinhood's keys can burn tokens from any holder. This has gone wrong: HONx was halved for 8 h 25 min, and a SOXX split was applied a day early. Poppie's price keeper blocks unexplained changes; per-issuer caps limit the rest.
4. **Corporate actions.** Mergers and delistings require winding a name down before the issuer's deadline.

Open items: tracked in Linear (project Euler v2), which is the source of truth for open work.
