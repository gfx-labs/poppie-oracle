// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice Canonical Arbitrum One (42161) addresses used by the Arbitrum test-instance scripts.
/// Euler: euler-xyz/euler-interfaces `addresses/42161` (same values as POP-12 fork checks and the
/// `scale` branch ForkBase). xStocks: oracleSystem `pkg/chains/arbitrum_xstocks_gen.go` and
/// eval/fork/XStocksArbFork.t.sol. The priced and escrowed asset is always the V2 *wrapper*.
library ArbAddresses {
    uint256 internal constant CHAIN_ID = 42161;

    // Euler core / periphery
    address internal constant EVC = 0x6302ef0F34100CDDFb5489fbcB6eE1AA95CD1066;
    address internal constant EVAULT_FACTORY = 0x78Df1CF5bf06a7f27f2ACc580B934238C1b80D50;
    address internal constant PROTOCOL_CONFIG = 0x06c1Ab0A1672E8FC7F7D10BD7B869B4116D18a2c;
    address internal constant KINK_IRM_FACTORY = 0xE055ea126c7704fFCf3Bd8a8F46aC93A6965560E;

    // Tokens
    address internal constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831; // native USDC, 6 dp
    address internal constant USD = address(840); // ERC-7726 unit of account

    // Chainalysis sanctions oracle (read by P1/P2)
    address internal constant CHAINALYSIS = 0x40C57923924B5c5c5455c48D93317139ADDaC8fb;

    // Chainlink L2 sequencer uptime feed (read by the keeper only)
    address internal constant SEQUENCER_UPTIME_FEED = 0xFdB631F5EE196F0ed6FAa767959853A9F217697D;

    // xStocks (Backed) V2 wrappers (priced + escrowed) and the tokens behind them
    address internal constant AAPLX_WRAPPER = 0x943BF64D566c32A2Bcd41AC92FB63C111cC9De8f;
    address internal constant AAPLX_TOKEN = 0x9d275685dC284C8eB1C79f6ABA7a63Dc75ec890a;
    address internal constant SPYX_WRAPPER = 0xE7E553Cd128F0011777323A0b44a7b96EA1CB540;
    address internal constant SPYX_TOKEN = 0x90A2a4c76b5D8c0bc892A69EA28Aa775a8f2dD48;
    address internal constant NVDAX_WRAPPER = 0xa8ddb5Cd96b5222AFe198316E9A57CAA642850D5;
    address internal constant NVDAX_TOKEN = 0xc845b2894dBddd03858fd2D643B4eF725fE0849d;

    // Reality rTokens (ERC-8056: static balance, splits via uiMultiplier; priced and escrowed as-is, no wrapper)
    address internal constant RAAPL = 0xaBa5e0C80e9f58E391214689fB342049C0d31892;
    address internal constant RAAPL_USDC_UNIV3_POOL = 0x70A690E54860cA1140cdCe260a1EBa0277cdB806; // 0.05%

    /// @dev Holds Backed inventory on Arbitrum; impersonated on forks only to fund test accounts.
    address internal constant BACKED_EOA = 0x5F7A4c11bde4f218f0025Ef444c369d838ffa2aD;
}
