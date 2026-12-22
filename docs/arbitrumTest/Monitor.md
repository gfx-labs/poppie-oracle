# Reference monitor and freeze service: test results

Results for the reference monitor and freeze service (oracleSystem `v3`, github.com/jbarber13/poppieKeeper; specification: `../production/Monitor.md`, section 5.12). Fork timing, failure drills and one live staging run on instance C. Open items and the soak result are in Linear, not here (POP-114, POP-119, POP-129).

## 1. Method

- Local anvil fork of C at block 535500000, mining every 250 ms.
- Profile: watcher pin depth 2, poll 1 s, freeze tick 2 s, receipt poll 1 s, one local RPC endpoint.
- 10 runs per trigger. Wall-clock deltas (the WSL2 clock is about +5% off).
- **These are not production numbers.** The Arbitrum sequencer and remote RPC latency add to every stage.

## 2. Timing (fork)

Wall-clock ms from the trigger receipt seen by the test (anvil block timestamps are whole seconds, not wall time). Stages: detect = finding logged; decide = freeze decision after detection (F1 fallback: includes the 30 s wait for the keeper); submit = decision to send; mined = send to receipt seen by the service; total = trigger to receipt; page = first chat message naming the trigger. p95 by nearest rank (10 runs: the maximum).

| Trigger | Runs | detect p95 | decide p95 | submit p95 | mined p95 | total p95 (median) | page p95 (median) | Budget |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| F2 setKeeper (M-9) | 10 | 768 | 1 | 0 | 3331 | 4098 (1839) | 768 (763) | pass |
| F2 setAssetThresholds loosened (M-4) | 10 | 3062 | 0 | 0 | 1084 | 4143 (1840) | 3062 (766) | pass |
| F2 setMaxPriceAge raised (M-6) | 10 | 775 | 1 | 0 | 1088 | 1847 (1839) | 775 (761) | pass |
| F2 transferAdmin (M-10) | 10 | 770 | 0 | 0 | 3225 | 3992 (1714) | 770 (633) | pass |
| F2 router govSetConfig (M-33) | 10 | 768 | 0 | 0 | 1089 | 1850 (1778) | 768 (697) | pass |
| F2 hub hook removed (M-40): P1 pause | 10 | 2672 | 0 | 0 | 1080 | 3743 (1709) | 2672 (633) | pass |
| F2 hub hook removed (M-40): borrow-cap freeze | 10 | 2672 | 154 | 0 | 1042 | 3847 (1809) | 2672 (633) | pass |
| F1 fallback adminSetPrice (M-1) | 10 | 769 | 31047 | 0 | 3068 | 32763 (31293) | 769 (635) | pass |

Budgets (ms, p95): detect 5000, decide 5000 (F1 fallback 35000, it includes the designed 30 s keeper wait), submit 10000, mined 30000, total 60000, page 30000; `T_freeze` 300000. All rows pass.

Earlier run, before the fixes: detect p95 about 7.7 s (failed the 5 s budget: the watcher read 20 blocks behind) and a blackholed endpoint froze at about 172 s. Both fixed: pin depth 2, and strict-majority reads (now about 3 s).

## 3. Failure drills (fork, all pass)

| Drill | Result |
| --- | --- |
| One endpoint dead | Detected and frozen; M-86 dead-endpoint alert |
| One endpoint lying | M-86 dissent |
| Two of three endpoints dead | M-86 page; the cursor is held; frozen once an endpoint returns |
| Blackholed endpoint | Frozen in about 3 s |
| Primary endpoint dead | Logs read from the others; the pause lands |
| Two freeze instances | Both send; the final paused-until equals one pause; no spurious pages. With one down, the other pauses |
| False-positive recovery (F2 and F1) | Then `unpause`: a borrow reverts as usual, renewals stop, a later trigger freezes again |
| Stale in-flight pause | A new trigger after `unpause` still pauses |
| Keeper down | The F1 fallback fires after 30 s of chain time; with the keeper first, nothing is sent |
| Key with no ETH; key role revoked | M-87 pages |
| Tightening change | Fires nothing |

## 4. Live staging on instance C, 2026-12-22

Real Arbitrum One. Monitor on Fly (`poppie-arb-monitor`). Guardian `0xb60df5dc9c7e34FE6ED7c77A3B2a547F5e51758a` funded with 0.001 ETH; `GUARDIAN_ROLE` granted by the dev wallet (tx `0xb2c6eab3931f889aeb134a1bf933f5ff68901f67015fdc93f02534a5890739ed`).

| Step | Result |
| --- | --- |
| Trigger | The dev wallet re-set the oracle keeper to its current value (`setKeeper`, tx `0x97e5ce162a97305ab13d8b0bdf888d1acccdf7d9cb4ef16ef2ca926f922dd0e3`, block 535729616, no state change) |
| Detect | M-9 F2 detected 1.97 s after the block time |
| Decide | 0.07 s later |
| Pause | Guardian P1 pause, tx `0x417193e3153993dca0946d06525df3600fc32930f13e0e9839d5f5810509e939`, included 2.32 s after submission. About 4.4 s from block time to included. Hub paused until block time + 86400 s |
| Cap freeze | Correctly skipped: the hub's hook is P1 |
| Recovery | The hub was unpaused by the dev wallet; the pause cleared |
| Cursor | Stayed within 0 to 2 s of the head |
| M-68 | Also paged during the open incident in this run. Fixed in oracleSystem `415ed1b`, deployed 2026-12-22 17:33 UTC |

The cap freeze and the Safe and governor rows have no live run: C has no governor or Safes. They are covered by fork and decoder tests only.

## 5. Not verified

- A real-account borrow revert: the borrow in the fork drill used an account with no collateral, and the fork cap freeze with non-zero borrows wrote `totalBorrows` by anvil storage.
- KMS signing.
- A two-instance live run.
- The 72 h pause length: C's P1 maximum is 24 h.
- The keeper-side holiday behaviour of M-22 and M-23.

## 6. Soak

The 48 h soak on Fly started 2026-12-22 17:15 UTC; its clock restarted at 2026-12-22 17:35 UTC after the M-68 fix. It is recorded in POP-129, not here.
