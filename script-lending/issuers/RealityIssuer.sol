// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

interface IRealityToken {
    function uiMultiplier() external view returns (uint256);
    function decimals() external view returns (uint8);
}

/// @notice Reality (Bitget) rTokens as collateral in the Arbitrum test scripts: the issuer-specific part of a
/// listing. The rToken itself is the oracle base and the escrowed asset (no wrapper, RE-1); its price is the
/// underlying equity (Chainlink Data Streams) x uiMultiplier() / 1e18. The asset list is generated
/// (deployments/arbitrum-reality-assets.json, oracleSystem scripts/v2/gen_arbitrum_reality.py).
/// Another issuer (e.g. Backed xStocks, parked) gets its own library with the same shape.
library RealityIssuer {
    /// @dev P2 EscrowGuard group for every Reality escrow.
    address internal constant P2_GROUP = address(2);

    /// @notice Price of one whole token, 18 dp, from the equity price (18 dp).
    function price(address token, uint256 equity18) internal view returns (uint128) {
        uint8 dec = IRealityToken(token).decimals();
        uint256 p = equity18 * IRealityToken(token).uiMultiplier() / 10 ** dec;
        require(p > 0 && p < type(uint128).max, "reality price");
        // forge-lint: disable-next-line(unsafe-typecast) bounded above
        return uint128(p);
    }

    function decimals(address token) internal view returns (uint8) {
        return IRealityToken(token).decimals();
    }
}
