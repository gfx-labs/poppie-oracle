# Poppie v2 on Arbitrum: Overview

*Nov 16, 2026. A one-page comparison of the two candidate designs. One-pagers: `docs/zeroContracts/Overview.md`, `docs/peripheralContracts/Overview.md`. Full detail: each folder's `Design.md`.*

## What Poppie is building

USDC lending on Euler V2 (Arbitrum) against tokenized US stocks and ETFs. About 100 names at launch, growing toward 500. Lenders earn interest; borrowers post stock tokens as collateral.

Both designs reuse Poppie's audited BSC oracle unchanged and the standard Euler contracts. They differ in one choice:

- **Zero-contract:** Poppie writes no new contracts. Risk is controlled by limits set in advance, Euler's built-in controls and off-chain policy.
- **Peripheral-contract:** Poppie adds up to five small contracts around the same core.

The contracts are not all equal. Only two solve problems the zero-contract design has no other answer to: the hourly borrow limit (P1) and an oracle admin that is both fast and bounded (P3). The rest harden checks Poppie already makes off-chain, or duplicate what stock Safe, Zodiac Roles and timelock contracts already do. See "What peripheral contracts actually add".

## At a glance

| | Zero-contract | Peripheral-contract |
| --- | --- | --- |
| New code to audit | None | About 5 contracts, roughly 100–300 lines each (estimate) |
| Time to launch | Sooner | Later by the build and audit time, unless the contracts are added after launch |
| Can Poppie code block borrowing? | No | Yes, if a contract has a bug, until it is removed |
| Integrators | Call Euler directly | Must batch each borrow with the fee (Poppie's SDK does this) |
| Keys to secure | Fewer | Adds guardian, scheduler and denylist keys (each can only tighten) |
| Oracle admin | Choose one: fast and unbounded (plain Safe), or bounded and slow (timelock; every fix waits) | Both: small fixes instant, large ones delayed or second-approved |
| Main appeal | Simple, cheap, fast | An hourly borrow limit and a fast, bounded oracle admin; on-chain enforcement of checks the app and SDK already make |

## Risk management: who bounds each risk better

| ID | Risk | Zero-contract | Peripheral-contract | Better |
| --- | --- | --- | --- | --- |
| G1 | **Fast loss** (fake collateral, bad price, stolen issuer key) | Borrow caps kept just above current borrows and raised daily | An hourly borrow limit per hub | Peripheral |
| G2 | **Response speed** | Emergency key freezes caps or LTVs in seconds; optional fixed-time hub pause (Euler's `HookTargetGuardian`, D15) | Same, plus pauses the guardian can renew | Similar |
| G3 | **Oracle admin compromised, and gap fixes** | Fast and unbounded (Safe), or bounded and slow (timelock: every gap fix and re-seed waits) | Fast and bounded: ±X% instant, larger moves delayed or second-approved | **Peripheral** |
| G4 | **Price keeper key stolen** | Can wipe every price with one key; with a keeper Safe whose Roles allow only price pushes (D14, preferred), it can't pause at all | Can wipe at most N prices per budget window | Similar |
| G5 | **Ops multisig compromised** | Optional delay on loosening changes | Same | Equal |
| G6 | **Price route overwritten** | Router behind a timelock: overwrites delayed; listings wait too, but can be queued ahead | Listings instant, overwrites delayed | Similar |
| G7 | **Sanctioned or stolen funds** | Issuer tokens and USDC block listed addresses on-chain; Poppie screens the rest in its app and SDK | Also blocked on-chain for direct hub deposits and borrows, except deposits through Earn vaults | Peripheral (narrow) |
| G8 | **Issuer maintenance windows** | Issuer's own pause reverts on-chain; app and SDK block the rest | Also enforced on-chain where the issuer doesn't pause | Marginal |
| G9 | **Origination fee** | Only charged through Poppie's app and SDK | Charged on every borrow | Peripheral (revenue) |
| G10 | **Flash loans** | On or off; paused with the hub pause if D15 is used | On, off or paused (no flash fee) | Marginal |
| G11 | **One account too large** | Alert only | Optional per-account cap (easy to dodge) | Marginal |
| G12 | **Cap upkeep** | Borrow caps raised daily by an automated, bounded key; users can hit "cap reached" on busy days | No daily raises; large borrows may wait for the next hour | Peripheral |

**Why limits set in advance matter.** In April 2026 an attacker forged about $292M of a bridged token and borrowed about $230M from Aave against it within minutes. A multisig takes minutes to hours to sign. So in both designs the real bound on a loss is the caps and limits already in place, not how fast the team reacts.

**Neither design can:**

- seize, freeze or return stolen funds;
- stop an issuer from minting, burning or changing a token, beyond capping exposure to it;
- liquidate a position while its stock market is closed, or create buyers for seized collateral;
- block an attacker before they appear on a sanctions list;
- stop the ops multisig changing vault settings (a timelock only delays it).

## What peripheral contracts actually add

Each peripheral benefit falls into one of four groups. Only groups 1 and 2 are reasons to build a contract; group 3 comes free once P1 or P2 exists; group 4 needs no Poppie contract. IDs refer to the risk table above.

**1. Solves a problem the zero-contract design has no other answer to**

| Problem | Contract | What it does | What stays |
| --- | --- | --- | --- |
| Borrow bursts are bounded only by tight caps, which means daily cap raises and "cap reached" errors on busy days (G1, G12) | P1 hub guard | Hourly borrow limit per hub. Caps can be sized to exit depth alone, so no daily raises | A burst up to one hour's limit; a large borrow may wait for the next hour |
| Gaps beyond the breaker, moves above +100% and re-seeds after a pause need `adminSetPrice`. The keeper can't push them in one step; walking the price in steps puts a wrong price live and breaks the keeper's verified-prices rule (G3) | P3 oracle admin guard | The exact price lands as soon as a second Safe approves; fixes within ±X% are instant; tightening oracle settings is instant | Value depends on how often gaps exceed the breaker, against the timelock delay |

**2. Bounds a compromised key**

| Key | Zero-contract | Contract | Bound |
| --- | --- | --- | --- |
| Oracle Safe (G3) | Fast and unbounded (plain Safe), or bounded and slow (timelock) | P3 | ±X% of a per-window reference instantly; anything larger is queued, alerted and cancellable, unless both Safes are compromised |

**3. Moves a check Poppie already makes off-chain on-chain** (closes the gap for callers who skip Poppie's app and SDK)

| Check | Already on-chain without Poppie code | Contract | Added | What stays |
| --- | --- | --- | --- | --- |
| Sanctions (G7) | xStocks tokens and wrappers check Chainalysis for every sender, receiver and spender; USDC and Robinhood blacklists | P1, P2 | Direct hub deposits and borrows by listed addresses, and borrowed USDC sent to them | Earn depositors, hub share transfers, attackers not yet listed |
| Origination fee (G9) | None | P1 | Every borrow pays the fee | Revenue, not risk. Integrators must batch each borrow with the fee |
| Issuer maintenance windows (G8) | The issuer's own pause reverts direct calls | P2 | Windows the issuer doesn't pause on-chain | Marginal: the docs name no loss this prevents |

**4. Zero-contract already covers it with stock contracts**

| Contract | Zero-contract alternative | What the contract adds over it |
| --- | --- | --- |
| P4 keeper forwarder (G4) | A keeper Safe with Zodiac Roles (D14, preferred): several keeper keys may only call `keeperPushPrices`. The v2 keeper never pauses (PAUSE-1), so a stolen key can't wipe any price. `pauseAssets` goes to a separate on-call role in the same module, or is left with the oracle admin | Instant revocation by a guardian; a pause budget for keepers. Needs a keeper change (KEEP-21) |
| P5 router governor (G6) | Router governance behind its own timelock: overwrites, deletions and governance transfers are delayed | Instant listings. Under the timelock, listings are queued ahead; the price is configured and seeded first anyway |
| P1 and P2 renewable pauses (G2, G10) | Euler's `HookTargetGuardian` (D15): fixed-time pause of hub borrows and flash loans; emergency key cuts caps and LTVs | Guardian-renewable pauses; a deposit pause per escrow |

**Optional:** P2 account freeze, if counsel requires one (POP-55); P1 per-account debt cap (easy to dodge, G11).

**Not mitigated by any contract:** seizing or returning funds.

## Costs

| | Zero-contract | Peripheral-contract |
| --- | --- | --- |
| Contract audit | None (oracle and adapter already audited) | About 5 small contracts plus their Euler integration; cost not yet estimated (POP-50) |
| Engineering | Deployment scripts, keeper, monitoring | The same, plus writing and testing 5 contracts; estimate: POP-50 |
| Launch delay | None | Estimate: POP-50; none if contracts are added after launch |
| Running cost | Keeper about 0.00009 ETH per run at today's gas (71 names) | Slightly more gas per borrow, deposit and price push |
| Operations | Daily automated cap raises; oracle fixes wait for the timelock (or, without one, need the full oracle multisig and are unbounded); listings queued ahead | No daily raises; small oracle fixes instant; more keys to hold |

## Recommendation

**Launch with the zero-contract design, hardened with stock contracts, then add P1, and P3 only if the data supports it.** Each contract can be added on its own and plugs into the core without changing it.

1. **At launch, no Poppie contracts:**
   - oracle admin behind a timelock, with a second Safe as canceller (D13 option B), so a compromised Oracle Safe is bounded;
   - keeper behind a Safe with Zodiac Roles allowing only price pushes (D14, preferred);
   - router governance behind a timelock; listings queued ahead.
2. **P1 hub guard first:** the hourly borrow limit is the one control with no zero-contract equivalent (G1, G12). Sanctions and the fee come with it (G7, G9).
3. **P3 oracle admin guard, if gaps beyond the breaker are frequent enough that the timelock delay hurts** (G3). Measure gap frequency at the chosen breaker settings first.
4. **P2, P4, P5: not planned.** Stock contracts cover P4 and P5 (group 4); P2's windows are marginal. Build P2 only if counsel requires an account freeze.

## Risks shared by both designs

1. **No issuer has a usable market on Arbitrum yet.** xStocks (Backed) is the only launch candidate. Its only exit is Backed's own inventory: up to $1M per trade on major names in market hours, about $10k on smaller names overnight, and nothing at weekends. Poppie runs no liquidator; third parties must step in. Exposure is limited by capping each name to the exit that exists.
2. **Price coverage.** Chainlink covers 71 xStocks names on Arbitrum, below the ~100 planned for launch. No second price source quotes overnight, so names are not priced (and cannot be borrowed against or liquidated) overnight until one does.
3. **Issuer keys.** Single issuer keys can change a token's share multiplier instantly, and Robinhood's can burn tokens from any holder. This has gone wrong: HONx was halved for 8 h 25 min, and a SOXX split was applied a day early. Poppie's price keeper blocks unexplained changes; per-issuer caps limit the rest.
4. **Corporate actions.** Mergers and delistings require winding a name down before the issuer's deadline.

Open items: tracked in Linear, project Euler v2 (Poppie).
