# Poppie v2 on Arbitrum: launch overview

## What Poppie is building

USDC lending on Euler V2 (Arbitrum One) against tokenized US stocks and ETFs. Reality rTokens (Bitget) are the launch assets (D10): 83 names are listable today. Lenders deposit USDC into a hub and earn interest; borrowers post rTokens as collateral in per-name escrow vaults. The long-term goal is about 500 names across several issuers.

## What ships at launch

- **One USDC hub, the Reality hub** (D20). Each later issuer gets its own hub, so lenders in one hub bear only that issuer's failure. Inside a hub, each name gets its own LTV and cap by risk band.
- **The audited v1 oracle and adapter** (`PoppieEulerOracle`, `PoppieEulerAdapter`, tag `v1-bsc`), redeployed unchanged, and **stock Euler**: EVK vaults, EulerRouter, `GovernorAccessControlEmergency`, `CapRiskSteward`.
- **One Poppie contract: the P1 hub guard** on the hub (D19): an hourly borrow limit, a renewable guardian pause, borrower screening, flash loans off, origination fee 0 (D16). Launch is gated on P1's audit (POP-100).
- **Escrows** with `skim` disabled by the stock hook config `(address(0), OP_SKIM)`; no escrow hook (P2 parked).
- **No Euler Earn vault and no timelocks** (D12, D13).
- **A keeper**, one long-lived process, that pushes one price per name every 30 minutes from one KMS key (D14), after blocking checks: the stock price must agree with an independent second source, and every issuer multiplier step must be explained (D11). The reference keeper (oracleSystem `v3`) is an MVP: it runs on instance C with test-tier stand-ins for the signer, state store, RPC and second source, and refuses to start in its production tier until they are swapped (`README.md`, "MVP to production").
- **An automated freeze** (D21): an unexpected admin price write pauses that asset; an unplanned control change pauses borrowing on every hub. Tighten-only; never an unpause or raise. The asset freeze is built in the reference keeper; the monitor and the control freeze are built as a reference on instance C (`arbitrumTest/Monitor.md`).

## Trust model

| Who | Can do | Limited by |
| --- | --- | --- |
| Keeper (automated) | Push prices; pause an asset on a D21 trigger | The oracle's per-push breaker and per-window cumulative cap; one KMS key used only by the keeper service |
| Freeze service (automated, monitor) | Pause P1 on every hub; lower hub borrow caps; request a keeper asset pause if the trigger moves to the monitor (POP-119) | Tighten only (D21) |
| Emergency Safe (on call) | Lower caps and borrow LTVs, pause P1, disable a vault | Euler's emergency roles and P1: tighten only |
| Cap steward (automated) | Routine cap changes | Euler's `CapRiskSteward`: a bounded step per interval |
| Oracle Safe | Any price or oracle setting | Its signers (D13); every write is checked by D21 |
| `MS_OPS` | Hubs, escrows, LTVs, caps, routes, listings, P1 settings | Its signers (D12); alerts on every change |

**What bounds a loss** is set in advance: supply caps per name sized to exit liquidity, the hub borrow cap, P1's hourly limit, LTV buffers sized for weekend gaps and dividends, blocking price checks, and a loss reserve that repays bad debt. Repay and liquidation always stay open. In the Kelp/Aave case of April 2026 an attacker borrowed about $230M against forged collateral within minutes; a multisig takes minutes to hours to sign, so limits set in advance are the real bound.

**Not possible:** seizing, freezing or returning funds; stopping an issuer from minting, burning or changing a token beyond capping exposure to it; liquidating a name while it is unpriced (overnight, weekends); bounding `MS_OPS` or the Oracle Safe on-chain.

## Main risks

1. **Reality's exit liquidity.** Liquidators sell to Reality's RFQ through aggregators (CoW, 0x, 1inch Fusion, UniswapX) with no registration, at $12k–$96k per trade by name, or into four shallow Uniswap pools. A one-transaction liquidation plus RFQ sale passes in simulation, a third party liquidated capital-free on test instance C, and CoW quotes reach the RFQ up to the per-trade limit at about 1% or less off the oracle. An executed fill at size and weekend RFQ behaviour are not yet shown; that residual risk is accepted at launch caps (`production/Parameters.md`, section 4, "Exit route"). Caps are therefore small: 10% of one trade's exit depth per name.
2. **Reality's controls.** One beacon upgrades every rToken with no timelock; most of Reality's contracts are unverified; splits have been executed early, late and twice. The keeper holds and pages rather than mispricing; the monitor freezes on an unplanned beacon upgrade.
3. **Price coverage.** Names are priced only in sessions both Chainlink Data Streams and a second source cover: 04:00–20:00 ET on weekdays. Overnight and at weekends, names go stale, so borrowing and liquidation against them stop until the next priced session.
4. **Key compromise.** The Oracle Safe and `MS_OPS` are unbounded on-chain. Signer hygiene, decoded and simulated review of every batch, and the D21 freeze are the defences.

## Where to read next

- Recommended values, keeper, monitor, roles, launch and runbooks: `production/` (start at `README.md`).
- Rationale and decisions D1–D21: `design/Design.md`; P1: `design/P1-HubGuard.md`.
- Evidence: `evidence/`; issuer research: `issuerResearch/`.
- Open work: Linear (project Euler v2, team Poppie).
