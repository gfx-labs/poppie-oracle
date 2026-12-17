// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Legacy (instance A, retired); not manifest-driven.

import {Script, console} from "forge-std/Script.sol";
import {EulerRouter} from "euler-price-oracle/EulerRouter.sol";
import {ArbAddresses} from "../script/arbitrum/ArbAddresses.sol";
import {IGenericFactory, IEVault, AmountCap} from "./EulerInterfaces.sol";

/// @notice Arbitrum TEST instance: add one collateral to the EXISTING hub + router (DeployLendingArb).
/// The asset must already be configured, seeded and registered (script/arbitrum/ListAssetsArb).
///   1. escrow vault for ASSET from Euler's factory (no oracle, no unit of account); cap; enable operations
///   2. router: ASSET -> USD via ADAPTER; escrow resolved to ASSET (ASSET itself is never resolved, PATH-2)
///   3. hub: LTV for the escrow
/// then reads everything back. Broadcaster must be the router governor and the hub governor.
///
/// Env: HUB, ROUTER, ADAPTER, ASSET; BORROW_LTV / LIQ_LTV (default 5000 / 6000); ESCROW_CAP (whole units, default 1)
///   FOUNDRY_PROFILE=arb-lending forge script script-lending/AddCollateralArb.s.sol --rpc-url .. --private-key .. [--broadcast]
contract AddCollateralArb is Script {
    function run() external returns (IEVault escrow) {
        IEVault hub = IEVault(vm.envAddress("HUB"));
        EulerRouter router = EulerRouter(vm.envAddress("ROUTER"));
        address adapter = vm.envAddress("ADAPTER");
        address asset = vm.envAddress("ASSET");
        uint16 bLtv = uint16(vm.envOr("BORROW_LTV", uint256(5000)));
        uint16 lLtv = uint16(vm.envOr("LIQ_LTV", uint256(6000)));
        uint256 cap = vm.envOr("ESCROW_CAP", uint256(1));
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One");
        require(bLtv > 0 && bLtv < lLtv && lLtv < 1e4, "LTVs");
        require(hub.oracle() == address(router), "hub oracle != router");

        vm.startBroadcast();
        escrow = IEVault(
            IGenericFactory(ArbAddresses.EVAULT_FACTORY).createProxy(address(0), true, abi.encodePacked(asset, address(0), address(0)))
        );
        escrow.setCaps(_capWhole(cap, IEVault(asset).decimals()), 0);
        escrow.setHookConfig(address(0), 0);
        router.govSetConfig(asset, ArbAddresses.USD, adapter);
        router.govSetResolvedVault(address(escrow), true);
        hub.setLTV(address(escrow), bLtv, lLtv, 0);
        vm.stopBroadcast();

        // config check
        require(IGenericFactory(ArbAddresses.EVAULT_FACTORY).isProxy(address(escrow)), "escrow not from factory");
        require(escrow.asset() == asset, "escrow asset");
        require(escrow.oracle() == address(0) && escrow.unitOfAccount() == address(0), "escrow must have no oracle");
        (uint16 esc,) = escrow.caps();
        require(esc != 0, "escrow cap must be finite");
        (address ht, uint32 hops) = escrow.hookConfig();
        require(ht == address(0) && hops == 0, "escrow operations not enabled");
        require(router.getConfiguredOracle(asset, ArbAddresses.USD) == adapter, "route != adapter");
        require(router.resolvedVaults(asset) == address(0), "asset must never be a resolved vault (PATH-2)");
        require(router.resolvedVaults(address(escrow)) == asset, "escrow not resolved to asset");
        require(hub.LTVBorrow(address(escrow)) == bLtv && hub.LTVLiquidation(address(escrow)) == lLtv, "LTV");
        console.log("escrow for", asset, address(escrow));
        console.log("1 escrow share in USD (18dp):", router.getQuote(1e18, address(escrow), ArbAddresses.USD));
    }

    function _capWhole(uint256 whole, uint8 dec) internal pure returns (uint16) {
        uint16 exp = dec;
        uint256 m = whole * 100;
        while (m > 1023) {
            require(m % 10 == 0, "cap not representable");
            m /= 10;
            exp++;
        }
        return AmountCap.encode(uint16(m), exp);
    }
}
