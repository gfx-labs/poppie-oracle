// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Legacy (instance A, retired); not manifest-driven.

import {Script, console} from "forge-std/Script.sol";
import {IPoppieEulerOracle} from "../../src/interfaces/IPoppieEulerOracle.sol";
import {PoppieEulerAdapter} from "../../src/PoppieEulerAdapter.sol";
import {ArbAddresses} from "./ArbAddresses.sol";

interface IWrapperView {
    function convertToAssets(uint256 shares) external view returns (uint256);
    function decimals() external view returns (uint8);
}

/// @dev ERC-8056 (Reality rTokens): static balances, splits carried by uiMultiplier (1e18 = 1).
interface IUiMultiplier {
    function uiMultiplier() external view returns (uint256);
}

/// @notice Arbitrum TEST instance: oracle listing steps 3 + adapter registration (Design.md "Listing"):
///   1. oracle.configureAssets (skips names already configured)
///   2. oracle.adminSetPrice = stock USD price x wrapper.convertToAssets(1e18) / 1e18
///   3. adapter.registerBase(wrapper, decimals) (skips names already registered)
/// Router routes and LTVs are in script-lending/DeployLendingArb.s.sol.
///
/// The broadcaster must be the oracle admin AND the adapter admin (true for the test deploy).
///
/// Env:
///   ORACLE, ADAPTER
///   ASSETS           comma-separated priced assets: xStocks V2 wrappers or ERC-8056 tokens (Reality)
///   STOCK_PRICES     comma-separated 18-dp USD *stock* prices (same order), e.g. from Data Streams.
///                    The seed must be within the breaker of the keeper's first push, so take it
///                    from the same source the keeper uses, minutes before the first run.
///   BREAKER_BPS      default 2000 (20%)  -- Design.md blue-chip proposal
///   CUM_CAP_BPS      default 3000 (30%)
contract ListAssetsArb is Script {
    struct Params {
        IPoppieEulerOracle oracle;
        PoppieEulerAdapter adapter;
        address[] assets;
        uint256[] stockPrices; // 18 dp
        uint16 breakerBps;
        uint16 cumCapBps;
    }

    function run() external {
        Params memory p = Params({
            oracle: IPoppieEulerOracle(vm.envAddress("ORACLE")),
            adapter: PoppieEulerAdapter(vm.envAddress("ADAPTER")),
            assets: vm.envAddress("ASSETS", ","),
            stockPrices: vm.envUint("STOCK_PRICES", ","),
            breakerBps: uint16(vm.envOr("BREAKER_BPS", uint256(2000))),
            cumCapBps: uint16(vm.envOr("CUM_CAP_BPS", uint256(3000)))
        });
        vm.startBroadcast();
        _list(p);
        vm.stopBroadcast();
    }

    function runAs(address sender, Params memory p) external {
        vm.startBroadcast(sender);
        _list(p);
        vm.stopBroadcast();
    }

    /// @notice Oracle price for an asset given the 18-dp stock price: stock x multiplier. The multiplier is
    /// `convertToAssets(1e18)` for an xStocks V2 wrapper, else `uiMultiplier()` for an ERC-8056 token (Reality).
    function wrapperPrice(address wrapper, uint256 stockPrice18) public view returns (uint128) {
        uint256 m;
        try IWrapperView(wrapper).convertToAssets(1e18) returns (uint256 v) {
            m = v;
        } catch {
            m = IUiMultiplier(wrapper).uiMultiplier();
        }
        uint256 px = stockPrice18 * m / 1e18;
        require(px > 0 && px <= type(uint128).max, "bad price");
        return uint128(px);
    }

    function _list(Params memory p) internal {
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One (or a fork of it)");
        uint256 n = p.assets.length;
        require(n > 0 && n == p.stockPrices.length, "ASSETS / STOCK_PRICES length");

        // 1. configure (only the names not yet configured)
        uint256 todo;
        for (uint256 i; i < n; ++i) {
            if (!p.oracle.getAssetConfig(p.assets[i]).configured) todo++;
        }
        if (todo > 0) {
            address[] memory a = new address[](todo);
            uint16[] memory cb = new uint16[](todo);
            uint16[] memory cc = new uint16[](todo);
            uint256 j;
            for (uint256 i; i < n; ++i) {
                if (p.oracle.getAssetConfig(p.assets[i]).configured) continue;
                (a[j], cb[j], cc[j]) = (p.assets[i], p.breakerBps, p.cumCapBps);
                j++;
            }
            p.oracle.configureAssets(a, cb, cc);
        }

        // 2. seed, 3. register
        for (uint256 i; i < n; ++i) {
            uint128 px = wrapperPrice(p.assets[i], p.stockPrices[i]);
            p.oracle.adminSetPrice(p.assets[i], px);
            (bool registered,) = p.adapter.getBaseInfo(p.assets[i]);
            if (!registered) {
                p.adapter.registerBase(p.assets[i], IWrapperView(p.assets[i]).decimals());
            }
            console.log("listed", p.assets[i], px);
        }
    }
}
