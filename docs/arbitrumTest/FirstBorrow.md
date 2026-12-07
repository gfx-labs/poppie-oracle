# First borrow on Arbitrum One (2026-11-25)

> **Historical (retired 2026-12-03, POP-102).** This ran on instance A, which is retired; its funds were recovered. Data Streams dev keys arrived 2026-12-02, and instance C is priced by the hosted keeper (`Instances.md`, POP-98).

A one-wallet end-to-end test of the zero-contract design with real funds: the audited oracle and adapter, an Euler USDC hub, and an AAPLx escrow. The keeper ran locally (kms-emu + vendor-emu) with a hand-fed price from a web quote, because there are no Data Streams credentials yet.

**Wallets:**
- Dev wallet `0x3CB68a6762041aA05E762814A8791CA9d98E79A0`: every role, and the lender.
- Its EVC sub-account 1 `0x3CB68A6762041aa05E762814a8791ca9D98e79A1`: the borrower.

## Contracts

| Contract | Address |
| --- | --- |
| PoppieEulerOracle (verified) | [0x4651…0177](https://arbiscan.io/address/0x4651d9C39786fd9e1e0801B5B4a7F4713B410177) |
| PoppieEulerAdapter (verified) | [0xE2cC…FbAb](https://arbiscan.io/address/0xE2cCa96ccF150Edd6c64e6963913fBa8804FFbAb) |
| FixedRateOracle USDC/USD (verified) | [0x304f…Fa3A](https://arbiscan.io/address/0x304f2DBbdf3c1f85813a376aB1CD131Dc362Fa3A) |
| EulerRouter (verified) | [0x7d48…36a7](https://arbiscan.io/address/0x7d48bbcAf0bD29d67D2864458368Ec02B4B636a7) |
| Kink IRM | [0x0C7b…565e](https://arbiscan.io/address/0x0C7b013cA1d546FCfad91ef984C68aF67740565e) |
| USDC hub (EVK) | [0xC008…31fe](https://arbiscan.io/address/0xC008349b206f5457F8Ed9d0FAFAdF2A1A48e31fe) |
| AAPLx escrow (EVK) | [0x3b30…6b4F](https://arbiscan.io/address/0x3b305f7fE4234f3B787a7c725F13FCB0D4806b4F) |

Hub settings:
- LTV on the escrow: 50% borrow, 60% liquidation.
- Caps: 100 USDC supply, 50 USDC borrow; 1 share on the escrow.
- AAPLx oracle guards: 20% circuit breaker, 30% cumulative cap.

## Deploy

| Step | Tx |
| --- | --- |
| Deploy oracle | [0xdc1f05a4…](https://arbiscan.io/tx/0xdc1f05a426ab82df85e85f94ea40dc4861153007432689118acdc2ecf79a9698) |
| Deploy adapter | [0x998a6f51…](https://arbiscan.io/tx/0x998a6f51ae292b7cfcac4c2ec17c2b60a195905d918e10f606e904e4bbc0b938) |
| `configureAssets` (AAPLx wrapper) | [0xb6dcb651…](https://arbiscan.io/tx/0xb6dcb6516572d20d4d4ae0c700cf99a69d3f21df88bc703ce39b4bec47647b7e) |
| `adminSetPrice` $357.494 (AAPL $356.14 × multiplier 1.0038) | [0xac4dee87…](https://arbiscan.io/tx/0xac4dee87c5561dd22ffb865b9b0b211f9bca58ccf5cfd4d3dfe47371e6ecfca8) |
| `registerBase` | [0x3de4bb46…](https://arbiscan.io/tx/0x3de4bb462ff89e45bbea75961974ded3997df7addc8ade446b82094a041311db) |
| Lending stack: 18 txs, first and last shown (full list in `broadcast/DeployLendingArb.s.sol/42161/run-latest.json`) | [0x5357cea0…](https://arbiscan.io/tx/0x5357cea0a0203bdfc8c675f2c8489feb234cf39e8063b04a2bde481eddafd335) … [0xbae29e52…](https://arbiscan.io/tx/0xbae29e528603f928dafbdc2d03a67d10e71cc143968cb44eb08f24be52f48a53) |
| First keeper push: $357.389 | [0x719c5733…](https://arbiscan.io/tx/0x719c5733fddb4397a155a939bd13f190e01ebfd1325ff2923f47f2817799a1c6) |

## Borrow

| Step | Tx |
| --- | --- |
| Lend 5.00 USDC into the hub (approve, deposit) | [0x97178e32…](https://arbiscan.io/tx/0x97178e325aec40ee3968b2a1b983e00b5f93aaf5c3f4e83fcf58c29723cf73b6), [0x56a06622…](https://arbiscan.io/tx/0x56a0662234da592327156d614fd366996214f5f3a97f5a22d915a2e03c72a5c8) |
| Wrap 0.029123 AAPLx into the V2 wrapper | [0x91071b6b…](https://arbiscan.io/tx/0x91071b6b9a059255a35e6a3e383e8f2048a322ad0bd8e3f3a51c19cdd1af13e5), [0xa5b186a0…](https://arbiscan.io/tx/0xa5b186a0f592e621182179527513780fcb4829d1cb5e9a0a1abfcf0d13a2995b) |
| Escrow 0.029012 shares (≈ $10.37) for sub-account 1 | [0xcb2e758e…](https://arbiscan.io/tx/0xcb2e758e7589011de756c1f9739fd3bf1df6b9fe7909e82f7ff3b9a8b48653b7), [0xda37f27f…](https://arbiscan.io/tx/0xda37f27f8d614eb8cae20e4b616478a170a07bcbeded296e43d7ff9974e6dacf) |
| EVC batch: enable collateral and controller, borrow 4.50 USDC | [0x0fd4584c…](https://arbiscan.io/tx/0x0fd4584c1c84a47f349cfa86f68033023789548d05ef21b301aa918d3ac2f3a7) |

After the borrow, sub-account 1 had $5.18 of borrowing capacity and $6.22 before liquidation, against $4.50 of debt.

## Repay

| Step | Tx |
| --- | --- |
| Approve 4.60 USDC | [0x1200fc77…](https://arbiscan.io/tx/0x1200fc77a052fe4153d92d2683658a089fa5b160d8d3051df5e9395ea80007d6) |
| EVC batch: `repay(max, sub1)` (4.500074 USDC, including interest), then `disableController` for sub-account 1 | [0xd9501b58…](https://arbiscan.io/tx/0xd9501b580f19dc83c427752b2ed49bb8b85bd6b96e64425a959201f12eb4c3a4) |
| Revoke the leftover allowance | [0x9a4ee002…](https://arbiscan.io/tx/0x9a4ee0024be66cca3a8324c40e352d3b3e92c3cae5291b715ebbe1ddc2f01543) |

The repay ran while the oracle price was stale, which confirms that repayment doesn't need a fresh price.

## End state

- **Hub:** no debt; 5.000074 USDC cash. The extra 0.000074 is interest paid to the hub's lender, the dev wallet.
- **Sub-account 1:** no debt and no controller. It still holds 0.029012 escrow shares, kept for future tests (recovered on 2026-12-03, POP-102).
- **Dev wallet:** 0.394 USDC, 0.01006 ETH, 5.0 hub shares.
- **Total gas** for deploy, borrow and repay: ≈ 0.00018 ETH.
