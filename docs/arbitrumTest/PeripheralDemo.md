# Peripheral instance (B) on Arbitrum One: deploy and feature demo (2026-11-26)

> **Historical (retired 2026-12-03, POP-102).** Instance B is retired and its funds were recovered. P1 and P2 now run on instance C; P3–P5 are not planned (D19). The live test plan is POP-98; addresses are in `Instances.md`.

The first run of the peripheral contracts P1–P5 on real Euler vaults: the canonical EVK factory, EVC and hooks, with real Chainalysis and real xStocks and Reality tokens. It is also the first time P1's origination fee and borrow limit ran against EVK's own status-check hook; until now they had only been tested on mocks (POP-33).

How it was run:
- **Rehearsal:** the whole sequence was rehearsed first on an anvil fork (`script/arbitrum/peripheral-run.sh`, `MODE=fork`), then run live with `MODE=live` from commit `b86cbf3`.
- **Prices:** the AAPL close of $355.58 on 2026-11-25 (the market was closed for Thanksgiving), pushed through P4.
- **Allowed actions** were sent as transactions.
- **Blocked actions** ran as `eth_call` against the live state. The runner checked each revert selector, and the run stops on any mismatch.

Addresses are in `Instances.md` and `deployments/archive/arbitrum-ab.json`. All P1–P5 contracts, the oracle, the adapter, the router and the USDC/USD oracle are verified on Arbiscan.

## Results

| Feature | Shown |
| --- | --- |
| **Origination fee (P1)** | A borrow without a fee leg reverts `FeeShort`. With the fee leg in the same EVC batch, the borrow lands and the fee receiver (Oku agent) is paid. 2.00 USDC borrowed: +0.01 fee, debt 2.010001. 0.50 borrowed: +0.0025, debt 0.5025. The agent wallet's Arbitrum USDC went 0 → 0.0125, exactly 50 bps of 2.50 |
| Borrow limit (P1) | A further 1.50 in the same hour reverts `LimitExceeded` |
| Flash loans off (P1) | `FlashDisabled` |
| Sanctions (P1) | A borrow to a Chainalysis-listed receiver reverts `Blocked` |
| Denylist (P1) | `deny` blocks deposits to the account; `removeDenied` clears it |
| Guardian pause (P1) | Borrows revert `Paused`; repay still works; owner `unpause` |
| P3 instant band | +2% landed instantly |
| P3 queue | −6%, −8% and −12% were queued, and none applied. Executing −6% before its eta reverts `TooEarly` |
| P3 second admin | `approveQueued` landed −8% at once |
| P3 guardian cancel | The guardian cancelled −12% |
| P3 delayed execute | −6% executed after 10 min |
| P4 forwarding | Every price went through `P4.push` |
| P4 pause budget | One pause per hour; a second reverts `BudgetExceeded` |
| P4 pause recovery | The pause wiped rAAPL's price. With no pre-pause record, P3 queued the recovery; the second admin approved it; the next P4 push unpaused rAAPL |
| P2 window | Inside a scheduled window, an escrow deposit and an escrow withdrawal both revert `InWindow`. After the window, the deposit lands |
| P2 freeze | A frozen account's escrow-share transfer reverts `Frozen`; `unfreeze` clears it |
| P5 add-only | Re-adding a route reverts `RouteExists`; re-adding a resolved vault reverts `IsResolvedVault`; a vault whose asset isn't on the adapter reverts `AssetNotRouted`; a non-ops caller reverts `Unauthorized` |
| Wind-down | Repay isn't hooked: both loans repaid in one batch and controllers disabled |

## Deploy

| Step | Txs |
| --- | --- |
| Oracle and adapter (audited bytecode, default profile) | [0x9e73ca82…](https://arbiscan.io/tx/0x9e73ca826336534551a5137667de42465013b437da422b47abce745e8887b897), [0x6d1e4f8d…](https://arbiscan.io/tx/0x6d1e4f8d88cbf036d8fde95c5a413bd213d383d3860a73d70e712c8e3ba6feaf) |
| `DeployPeripheralArb`: lending stack, P1–P5, install, listing through P3 and P5 (42 txs, 13.2M gas; full list in `broadcast/DeployPeripheralArb.s.sol/42161/run-latest.json`) | [0x52e55065…](https://arbiscan.io/tx/0x52e55065a859806b0b5472f222af5d51ed5519adcd125ba0f7175e847a99012a) … [0x4bfb928c…](https://arbiscan.io/tx/0x4bfb928c49015249ec348a176485833f290515cb6a114f1fdce06b9881cb89d2) |

Install order, so that no step briefly leaves a vault unguarded:
1. `P1.setHub`, then `hub.setHookConfig(P1, 20579)`.
2. `P2.setEscrow` for each escrow, then `setHookConfig(P2, 63)` on each.
3. `oracle.setKeeper(P4)` and `P4.addKeeper`.
4. `oracle.transferAdmin(P3)` and `P3.acceptOracleAdmin`.
5. `router.transferGovernance(P5)`.

Listing then went through the guards:
- **P3:** `configureAssets` and the first prices, which were instant.
- **Adapter:** `registerBase`.
- **P5:** `addRoute` and `addResolvedVault`.

## Transactions and checks

### Funding: unwind instance A

| Action | Result |
| --- | --- |
| A hub: redeem 5000000 shares | [0x68617ce5…](https://arbiscan.io/tx/0x68617ce5086bb3bbbd4524d3c5b549ca1322f9df27ed560219a4d83700994938) |
| A escrow 0x3b305f7fE4234f3B787a7c725F13FCB0D4806b4F: redeem 29012324465114852 for 0x3CB68A6762041aa05E762814a8791ca9D98e79A1 | [0xdcbc8a72…](https://arbiscan.io/tx/0xdcbc8a72ee6728601cbce3fd74de418b822d1532368c87be1d72285c2be5c4c6) |
| A escrow 0x20f2e3AbB5FDdc26B15D4EcED00D7182E2626d1b: redeem 14050260018347433 for 0x3Cb68A6762041aa05e762814A8791ca9d98e79a2 | [0xc8eeb586…](https://arbiscan.io/tx/0xc8eeb586f185e4c781f85aeff16b4994d93006e3649a47a68dd5b51c46f2888d) |

### 1. P4: keeper pushes through the forwarder

| Action | Result |
| --- | --- |
| P4.push AAPLx 356932022921649241856, rAAPL 355580000000000000000 | [0xec369081…](https://arbiscan.io/tx/0xec369081f6fb5b53b3028e5f4a3bcbff0440aec16d24f3663a3e0a6b3972afff) |

### 2. P1: origination fee

| Action | Result |
| --- | --- |
| approve hub 5 USDC | [0x5cdf9fa9…](https://arbiscan.io/tx/0x5cdf9fa99627f513b2bc29ee7f29bf5431b485505ae58b2327030de11d78f162) |
| lend 5 USDC into hub (P1 deposit hook) | [0x32008c5f…](https://arbiscan.io/tx/0x32008c5f2170c372bc16e426b8b04a5545ac23cc8c1da2d1dd7065e9c101f50c) |
| approve AAPLx escrow | [0xbb383f64…](https://arbiscan.io/tx/0xbb383f64d3d6ad646560de001aa0c86c059c01e3dd2f7527f48d66fb345e578a) |
| escrow 29012324465114852 AAPLx wrapper shares for sub-account 1 (P2 deposit hook) | [0x8b47ad6a…](https://arbiscan.io/tx/0x8b47ad6a91506c97650f4c698f4e3add8d1a200f185ff21d8c45556abe40dc8c) |
| borrow 2.00 USDC without the fee leg | **reverts FeeShort() (eth_call)** |
| EVC batch: enable, borrow 2.00 to W, borrow 0.01 fee to fee receiver | [0x89735123…](https://arbiscan.io/tx/0x89735123757b4b5099f80bac12ccee3e7771fd8862c3577b8bcc6f45f919c976) |

### 3. P1: borrow limit (3 USDC per hour, net)

| Action | Result |
| --- | --- |
| borrow 1.50 more in the same hour | **reverts LimitExceeded() (eth_call)** |

### 4. P1: flash loans off

| Action | Result |
| --- | --- |
| flashLoan | **reverts FlashDisabled() (eth_call)** |

### 5. P1: sanctions and denylist

| Action | Result |
| --- | --- |
| borrow to a Chainalysis-listed receiver | **reverts Blocked(address) (eth_call)** |
| P1.deny sub-account 3 | [0x4b59c060…](https://arbiscan.io/tx/0x4b59c060df2c2d60744bf2baea568135da7179b91d735fe52addeab3a8f579d6) |
| deposit to denied sub-account 3 | **reverts Blocked(address) (eth_call)** |
| P1.removeDenied sub-account 3 | [0x66787e07…](https://arbiscan.io/tx/0x66787e07865b694be186b648cb650498a309fc0134d4bc8d2080c08769fe3ed1) |

### 6. P1: guardian pause (borrows only)

| Action | Result |
| --- | --- |
| approve hub 3 USDC for repays | [0xf19bb1cc…](https://arbiscan.io/tx/0xf19bb1cc281d815705417623edc818cfd2ff8179b51fa2ded7558cc27afa8359) |
| P1.pause(hub, 600s) | [0x7c69cb76…](https://arbiscan.io/tx/0x7c69cb7634ce22f8436696341ed60bdfb77a20e0677682ce29a9dda2b91b1a64) |
| borrow while paused | **reverts Paused() (eth_call)** |
| repay 0.01 while paused | **succeeds (eth_call)** |
| P1.unpause(hub) | [0x0bba6e2d…](https://arbiscan.io/tx/0x0bba6e2dc79b4d336435b21ba7a9152b1668451771151b3f541c3ce3d9ce7de9) |

### 7. P3: admin price paths (AAPLx wrapper; band 5%, delay 10 min)

| Action | Result |
| --- | --- |
| P3.submit +2% (in band: instant) | [0xb34ac7a7…](https://arbiscan.io/tx/0xb34ac7a7c1a3878fcb806e69ee70c8582967bf16c92ebc29f5b65fdd6e8dc00d) |
| P3.submit -6% (out of band: queued) | [0x06fee995…](https://arbiscan.io/tx/0x06fee9956a4f4b0ec0779b37506b2ecf194f31107a36fe2046ce54215252559f) |
| P3.submit -8% (queued) | [0xe46fe079…](https://arbiscan.io/tx/0xe46fe07928501d1179dab11b8a507f45eaaae10f5afd8262072029e34291a611) |
| P3.submit -12% (queued) | [0xb7749094…](https://arbiscan.io/tx/0xb7749094ad21d7b7362bb4838f398faa24c5c5a5a1157ecaae344c03da59b89d) |
| execute -6% before eta | **reverts TooEarly(bytes32) (eth_call)** |
| P3.approveQueued -8% (second admin: lands now) | [0x7695b2d0…](https://arbiscan.io/tx/0x7695b2d0d83c0c4aca521c37c8c08e2e650d552b775cdc4f6e856cd94296a996) |
| P3.cancel -12% (guardian) | [0xd06e8f0f…](https://arbiscan.io/tx/0xd06e8f0f86cfbcc763bd4ca2b08ec7e7c12debd4ca7830e9699d3285b603c210) |

### 8. P2: scheduled window

| Action | Result |
| --- | --- |
| P2.addWindow(group 1, +60s, +540s) | [0x59040a82…](https://arbiscan.io/tx/0x59040a820b491e0bef7d7d4aaa201fdfc14ae276e6bf041fe677d786c602b789) |
| approve rAAPL escrow | [0x33ae2ef2…](https://arbiscan.io/tx/0x33ae2ef2634ba5ed3cb154d5431aa76fdf99cb423f3cf7639e3e59333102577a) |
| rAAPL deposit inside the window | **reverts InWindow() (eth_call)** |
| AAPLx escrow withdrawal inside the window | **reverts InWindow() (eth_call)** |

### 9. P3: delayed execute

| Action | Result |
| --- | --- |
| P3.execute -6% after the delay | [0x22befb32…](https://arbiscan.io/tx/0x22befb3222c476db010edbdc24b19720f21471e51615adbb432e623439e4c6ca) |
| P4.push AAPLx back to market 356932022921649241856 | [0x9ffa695a…](https://arbiscan.io/tx/0x9ffa695ae7f66e72603fffbd169b1a5358cac172952c0a57947c3440e36c1098) |

### 10. P4: keeper pause budget and P3 recovery

| Action | Result |
| --- | --- |
| P4.pauseAssets rAAPL (keeper pause: price wiped) | [0x648e90d4…](https://arbiscan.io/tx/0x648e90d482250d62c3b1cb138ab515d377a43125567f58fd0b8e0e8303061f49) |
| second keeper pause in the window | **reverts BudgetExceeded() (eth_call)** |
| P3.submit rAAPL recovery price (no pre-pause record: queued) | [0xa0d2cf97…](https://arbiscan.io/tx/0xa0d2cf97389671510dfc5e85b097cdb2528b6ecfb5c3e03b900e2e400cb9b79e) |
| P3.approveQueued rAAPL recovery | [0x5a837b64…](https://arbiscan.io/tx/0x5a837b64f1ee7f4b09374badfc49b1b8ef455d7daba1ab01cc4dd3736542e03f) |
| P4.push rAAPL (unpauses) | [0xb6a848e1…](https://arbiscan.io/tx/0xb6a848e17968ef55d2417ae3c247a3b7ef85bc69fffa28ab5395acb96e86cc45) |

### 11. rAAPL collateral with a fee-paying borrow

| Action | Result |
| --- | --- |
| escrow 14050260018347433 rAAPL for sub-account 2 | [0x403ca601…](https://arbiscan.io/tx/0x403ca601cb7fb928586c69d9bc3755b96fafcaa380297f6bb6e6f1a10f340928) |
| EVC batch: enable, borrow 0.50 to W, borrow 0.0025 fee | [0x77f3a49f…](https://arbiscan.io/tx/0x77f3a49f6f3359dbc993f789523c7d8cd51add7455acd3fd83cf9634682c4522) |

### 12. P2: freeze

| Action | Result |
| --- | --- |
| P2.freeze sub-account 2 | [0xc17ce092…](https://arbiscan.io/tx/0xc17ce092bb13fc8416171c0eab9a7a1ec1edaabc9556aec405c6a29778a42467) |
| frozen account transfers escrow shares | **reverts Frozen(address) (eth_call)** |
| P2.unfreeze sub-account 2 | [0x620ccbce…](https://arbiscan.io/tx/0x620ccbce0516227a1c7681db31a75a709aef3ba50c0817e3cfd07a78e2709f75) |

### 13. P5: add-only router governance

| Action | Result |
| --- | --- |
| addRoute for an existing route | **reverts RouteExists(address) (eth_call)** |
| addResolvedVault for an existing entry | **reverts IsResolvedVault(address) (eth_call)** |
| addResolvedVault for a vault whose asset isn't routed to the adapter | **reverts AssetNotRouted(address,address) (eth_call)** |
| non-ops caller | **reverts Unauthorized() (eth_call)** |

### 14. Wind-down

| Action | Result |
| --- | --- |
| approve hub for repays | [0xca36a31a…](https://arbiscan.io/tx/0xca36a31af73e566a79db583082f3bfcc5e32b714ef8fde53e3923868d6d33287) |
| EVC batch: repay sub1 + sub2 in full, disable controllers | [0x67ea5662…](https://arbiscan.io/tx/0x67ea5662e80b8ea227c75de64acd7ed5e23858b5c8b787d4e9c32bc401342a68) |
| revoke hub allowance | [0x2b715f10…](https://arbiscan.io/tx/0x2b715f1085682c55d343ab7978d7ef4f0fccf743c68b2d01d83bef9defddc611) |
## End state

- **Debt:** none. Both sub-accounts' controllers are disabled.
- **Collateral:** sub-account 1 holds 0.029012 AAPLx wrapper shares; sub-account 2 holds 0.014050 rAAPL. Both stayed in instance B's escrows at the end of this demo. (On 2026-12-03 the positions were actually found in instance A and recovered by `sunset-ab.sh`; see `Instances.md`.)
- **Hub:** 5 USDC lent (dev wallet).
- **Origination fees** paid to the Oku agent: 0.0125 USDC.
- **Dev wallet:** 0.398 USDC, 0.01021 ETH.
- **Gas** for the whole run: ≈ 0.0004 ETH.

## Findings

- **P1 works on a real EVK hub.**
  - The borrow hook reads `hookConfig`, `totalBorrows` and the EVC account owner from inside the hook.
  - The status-check hook enforces the fee and the limit at the end of the batch.
  - A plain borrow cannot skip the fee, because EVK routes it through `EVC.call`.
- **The fee needs a fee leg in each borrow batch.** Apps and SDKs must add `borrow(ceil(amount × 50 bps), feeReceiver)` to every borrow batch. A borrow whose receiver *is* the fee receiver owes no fee, so the fee receiver must never be a user address.
- **P4 pauses can't be recovered instantly.** They don't record a pre-pause price, so recovery needs the queue or the second admin (shown in step 10).
- **The Go keeper can't drive instance B.** Its preflight requires the signer to equal `oracle.keeper()`, and it calls the oracle directly. P4 is not planned (D19), so this is not scheduled.
- **One EOA holds every P-contract role.** That defeats the two-Safe and timelock controls; it is fine for a demo only. P1–P5 remain unaudited (POP-33).
