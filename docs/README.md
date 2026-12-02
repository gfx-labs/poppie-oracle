# Docs

Poppie v2 on Arbitrum has two candidate designs: **zero-contract** (no new Poppie contracts) and **peripheral-contract** (the same core plus five small Poppie contracts). Start with `Overview.md`.

| File | Contents |
| --- | --- |
| `Overview.md` | Executive comparison of the two designs: risk trade-offs, costs, recommendation |
| `zeroContracts/Overview.md` | One-page summary of the zero-contract design |
| `zeroContracts/Design.md` | **Baseline design**, with everything both designs share: hubs, issuers, risk register and metrics, liquidity policy, prices and corporate actions, governance, monitoring, decisions, known limitations |
| `peripheralContracts/Overview.md` | One-page summary of the peripheral-contract design |
| `peripheralContracts/EulerAuditProposal.md` | Proposal for Euler to fund P1's audit and adopt it into `evk-periphery`; nLOC and scope |
| `peripheralContracts/Design.md` | What the peripheral design changes, and the specifications of contracts P1–P5 (code: `src/peripheral/capability` for P1–P2, `src/peripheral/hardening` for P3–P5; tests: `test-peripheral`, run with `FOUNDRY_PROFILE=peripheral forge test`; fork tests need `ALCHEMY_API_KEY` or `ARB_RPC`) |
| `issuerResearch/` | Per-issuer research and findings (`xStocks.md`, `Robinhood.md`, `Reality.md`, `Dinari-Ondo.md`, which also holds the BSC findings), a one-page issuer comparison, and the HONx incident |
| `evaluation/` | Evidence from testing: `Contracts.md` (v1 oracle and adapter, stock Euler, tests and how to run them) and `Keeper.md` (keeper prototype) |
| `legacy/` | Superseded material: the original evaluation brief, the BSC threat model and the earlier rebuild plan |

IDs used across the docs:

- **Findings:** XS, RH, RE, DN, ON in `issuerResearch/`; KEEP in `evaluation/Keeper.md` (KEEP-1 in `Contracts.md`); A, B, C, DIV, PATH, PAUSE in `evaluation/Contracts.md`.
- **Decisions (D1–D19):** `zeroContracts/Design.md`, "Decisions"; the peripheral design overrides some in `peripheralContracts/Design.md`.
- **Gaps between the designs (G1–G12), and capability vs hardening tiers (what each peripheral contract actually adds):** `Overview.md`.
- **Risk metrics (R1–R10):** `zeroContracts/Design.md`, "Risk metrics".
- **Peripheral contracts (P1–P5):** `peripheralContracts/Design.md`, "Contract specifications".

The keeper code is in the oracleSystem repo, branch `v2` (`V2.md` there).

Open items and planning live in Linear (project Euler v2, team Poppie).
