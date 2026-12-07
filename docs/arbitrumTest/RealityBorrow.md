# Reality rAAPL borrow on Arbitrum One (2026-11-25)

> **Historical (retired 2026-12-03, POP-102).** This ran on instance A, which is retired; its funds were recovered. Reality is now the primary launch issuer (D10, 2026-12-01), and instance C lists 16 rTokens priced by the hosted keeper (`Instances.md`, POP-98).

A second collateral on the live test instance, borrowed against and then repaid (`FirstBorrow.md`): Reality's rAAPL, an ERC-8056 token with a static balance whose splits change `uiMultiplier()`. It is priced and escrowed as-is, with no wrapper. The oracle price is AAPL × `uiMultiplier()` (1.0), set by hand, because the v2 keeper supported only xStocks at the time (POP-77; Reality support added 2026-11-30, KEEP-23). At the time D10 said not listable; this tested the mechanics only. (D10 changed on 2026-12-01: Reality is the primary launch issuer.)

**Accounts:**
- Dev wallet `0x3CB68a6762041aA05E762814A8791CA9d98E79A0`: every role, and the lender.
- Borrower: its EVC sub-account 2, `0x3Cb68A6762041aa05e762814A8791ca9d98e79a2`.

## Contracts

| | Address |
| --- | --- |
| rAAPL (Reality, beacon proxy) | [0xaBa5…1892](https://arbiscan.io/address/0xaBa5e0C80e9f58E391214689fB342049C0d31892) |
| rAAPL escrow (EVK, new) | [0x20f2…6d1b](https://arbiscan.io/address/0x20f2e3AbB5FDdc26B15D4EcED00D7182E2626d1b) |
| Oracle, adapter, router and USDC hub | Existing, see `FirstBorrow.md` |

Settings:
- rAAPL oracle guards: 20% circuit breaker, 30% cumulative cap.
- Hub LTV on the escrow: 50% borrow, 60% liquidation.
- Escrow cap: 1 rAAPL.

## Acquire

| Step | Tx |
| --- | --- |
| Approve exactly 5.00 USDC to the Enso router | [0xd8f06996…](https://arbiscan.io/tx/0xd8f06996eeeded270bc8df1997035ebdd61e8469a8f14f6a680fbabc7c27d587) |
| Enso swap: 5.00 USDC → 0.014050 rAAPL ($355.87, 20 bps impact, via the Uniswap v3 0.05% pool) | [0x8f54564a…](https://arbiscan.io/tx/0x8f54564acf2db0e1e432ef41657d373846f174ccd9f9db0312ef0488ff0a2174) |

## List and wire

All of it was rehearsed first on an anvil fork with the dev wallet impersonated (`script/arbitrum/raapl-steps.sh`, `MODE=fork`).

| Step | Tx |
| --- | --- |
| `configureAssets` (rAAPL) | [0x73cd05d6…](https://arbiscan.io/tx/0x73cd05d6cec83909b74f68d397b8ae9537ccfd5c65b292f4f96f2e319925494a) |
| `adminSetPrice` $355.58: AAPL close × `uiMultiplier` 1.0 | [0x3d84e5ca…](https://arbiscan.io/tx/0x3d84e5ca9e4d9a7f91e27fa2f6d886c4afe9d611487e2ad7e211a17ad0f160b1) |
| `registerBase` | [0xd6e1af02…](https://arbiscan.io/tx/0xd6e1af028edbdb86d39bab1dd663de6f801765052e740a4c27e04f3d918d18da) |
| Create escrow (Euler factory) | [0x8aea0653…](https://arbiscan.io/tx/0x8aea065373a4de90600c64695af75c70c296af0ced2a98d2e8caf010892028e3) |
| Escrow `setCaps`, `setHookConfig(0,0)` | [0x8cd8f19e…](https://arbiscan.io/tx/0x8cd8f19e2f0057c9d2b084cbf1f2d195a86177799322faec46ddfdf79dbd700d), [0x9e003349…](https://arbiscan.io/tx/0x9e0033496bca7fb04ae5740e9f8a203dd36b43230e74410393066170580edccb) |
| Router: rAAPL → USD via adapter; escrow resolved to rAAPL | [0xf2399d75…](https://arbiscan.io/tx/0xf2399d75430bd036171ac29b3b6dfb56b43190eecd783d8e461f279af73695bf), [0xd8e6fb15…](https://arbiscan.io/tx/0xd8e6fb1524e30322b820d16a009f209eaa0d07b61ce1f163638ca25315ecc6b5) |
| Hub `setLTV` 50/60 | [0x40170476…](https://arbiscan.io/tx/0x40170476b52ee753d1c672233f15993efb3a88d20f1a35dbbf6f0eb6164737dd) |

The config check passed on-chain: the escrow came from the factory and has no oracle; the route goes through the Poppie adapter; rAAPL itself is not a resolved vault.

## Borrow

| Step | Tx |
| --- | --- |
| Approve and deposit 0.014050 rAAPL into the escrow for sub-account 2 | [0xeb9f1963…](https://arbiscan.io/tx/0xeb9f1963471ddb2f7e55f9b0bf8795cc9980db0d2e6e5d511b840ada9accee84), [0xa8027f12…](https://arbiscan.io/tx/0xa8027f12240faa0b182733e3faf31e23fe60f85fca797dfe300063925260c5d1) |
| EVC batch: enable collateral and controller, borrow 2.00 USDC | [0x86eda86a…](https://arbiscan.io/tx/0x86eda86a3f1b1d97c569b5932d7d6d6e2e629a0a08391950b5a3dadaa654fdee) |

## Repay

| Step | Tx |
| --- | --- |
| Approve 2.10 USDC to the hub | [0x76601968…](https://arbiscan.io/tx/0x76601968d8592442072b72b25142e37c9513007d7800280236a80d93340ecfd8) |
| EVC batch: `repay(max, sub2)` (2.000002 USDC, including interest), then `disableController` for sub-account 2 | [0xcf2c5970…](https://arbiscan.io/tx/0xcf2c597085db687c91f74c45e53cd2afcc759890eed6ee5ac2ae11ae79ba92fb) |
| Revoke the leftover allowance | [0x90d8a6fd…](https://arbiscan.io/tx/0x90d8a6fd22a75228d3a706a8b0c459705dc30a09881661021ea98a153a710fff) |

The repay ran with a stale oracle price, which confirms again that repayment doesn't need a fresh price.

## End state

- **Sub-account 2:** no debt and no controller. It still holds 0.014050 rAAPL in the escrow, kept for future tests (recovered on 2026-12-03, POP-102).
- **Hub:** no borrows; 5.000076 USDC cash.
- **Dev wallet:** 0.41 USDC, 0.01061 ETH, 5.0 hub shares.

## Notes

- **Price staleness:** the rAAPL price goes stale 1 h after the last push. Push by hand with `cast send <oracle> 'keeperPushPrices(address[],uint128[])'`, at AAPL × `uiMultiplier()`, before any borrow, withdraw or liquidation. Repay works while stale.
- **Splits:** check `uiMultiplier()` before every push. Reality's admin Safe can execute a split before its effective time (RE-2). The v2 keeper now handles Reality (KEEP-23 to KEEP-29) and lists rAAPL in its Arbitrum assets, but it has not run against this instance; prices here are still pushed by hand. Neither escrow disables `skim` (the instance A escrow has no hook; instance B's P2 predates the `skim` block). Not fixed: both instances were retired instead (POP-102). Instance C disables `skim` on every escrow.
- **Dividends:** paid separately in USDT0. Merkl doesn't cover this escrow, so the dividend is withheld for the depositor and the price drops on the ex-date (RE-9). The next AAPL ex-date is around February.
