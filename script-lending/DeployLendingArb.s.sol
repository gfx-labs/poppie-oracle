// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Legacy (instance A, retired); not manifest-driven.

import {Script, console} from "forge-std/Script.sol";
import {EulerRouter} from "euler-price-oracle/EulerRouter.sol";
import {FixedRateOracle} from "euler-price-oracle/adapter/fixed/FixedRateOracle.sol";
import {ArbAddresses} from "../script/arbitrum/ArbAddresses.sol";
import {IGenericFactory, IKinkIRMFactory, IEVault, AmountCap} from "./EulerInterfaces.sol";

/// @notice Arbitrum TEST instance: the zero-contract lending stack around an already-deployed
/// PoppieEulerOracle + PoppieEulerAdapter (script/arbitrum/DeployOracleArb + ListAssetsArb).
///
/// Deploys / creates (Design.md "Contracts Poppie deploys on Arbitrum", reduced to one hub):
///   - FixedRateOracle USDC/USD = 1.0
///   - EulerRouter (governor: broadcaster)
///   - one kink IRM from Euler's factory (the `scale` branch "Prime" placeholder curve)
///   - one USDC hub from Euler's EVault factory: oracle = router, unit of account = USD
///   - one escrow vault per collateral wrapper (EVK escrow config: no oracle, no unit of account)
/// and wires:
///   - router: USDC -> USD -> FixedRateOracle; wrapper -> USD -> Poppie adapter;
///     escrow resolved to its wrapper. The wrapper is NEVER a resolved vault (PATH-2).
///   - hub: IRM, fee receiver (else 100% of the interest fee goes to Euler), caps, liquidation
///     discount, cool-off, LTV per escrow.
///
/// Test-only simplifications (vs. production): no Euler Earn, no emergency governor / cap steward
/// (D12), no hook (D15), governor/admin is the broadcaster EOA, a single hub, tiny finite caps.
///
/// Profile: FOUNDRY_PROFILE=arb-lending (euler-price-oracle remappings).
///   FOUNDRY_PROFILE=arb-lending ADAPTER=0x.. COLLATERALS=0x..,0x.. \
///     forge script script-lending/DeployLendingArb.s.sol --rpc-url http://127.0.0.1:8545 --private-key .. --broadcast
///
/// Env (all optional except ADAPTER, COLLATERALS):
///   FEE_RECEIVER         default broadcaster
///   BORROW_LTV, LIQ_LTV  1e4 scale, default 5000 / 6000 (half-ish of a blue-chip ceiling)
///   HUB_SUPPLY_CAP_USDC  whole USDC, default 100
///   HUB_BORROW_CAP_USDC  whole USDC, default 50
///   ESCROW_CAP_SHARES    whole wrapper shares per escrow, default 1
contract DeployLendingArb is Script {
    // "Prime" placeholder kink curve from the scale branch config (per-second rates, ray-ish units as EVK expects)
    uint256 internal constant IRM_BASE = 634195839675291730;
    uint256 internal constant IRM_SLOPE1 = 738301127;
    uint256 internal constant IRM_SLOPE2 = 33223550757;
    uint32 internal constant IRM_KINK = 3435973836; // 80%

    uint16 internal constant MAX_LIQ_DISCOUNT = 1500; // 15%
    uint16 internal constant LIQ_COOL_OFF = 1; // seconds
    uint16 internal constant INTEREST_FEE = 1000; // 10%

    struct Params {
        address adapter;
        address[] collaterals; // V2 wrappers, already configured + seeded on the oracle and registered on the adapter
        address feeReceiver;
        uint16 borrowLTV;
        uint16 liqLTV;
        uint256 hubSupplyCapUsdc;
        uint256 hubBorrowCapUsdc;
        uint256 escrowCapShares;
    }

    struct Deployment {
        address usdcUsdOracle;
        EulerRouter router;
        address irm;
        IEVault hub;
        IEVault[] escrows;
    }

    function run() external returns (Deployment memory d) {
        vm.startBroadcast();
        (, address sender,) = vm.readCallers();
        Params memory p = Params({
            adapter: vm.envAddress("ADAPTER"),
            collaterals: vm.envAddress("COLLATERALS", ","),
            feeReceiver: vm.envOr("FEE_RECEIVER", sender),
            borrowLTV: uint16(vm.envOr("BORROW_LTV", uint256(5000))),
            liqLTV: uint16(vm.envOr("LIQ_LTV", uint256(6000))),
            hubSupplyCapUsdc: vm.envOr("HUB_SUPPLY_CAP_USDC", uint256(100)),
            hubBorrowCapUsdc: vm.envOr("HUB_BORROW_CAP_USDC", uint256(50)),
            escrowCapShares: vm.envOr("ESCROW_CAP_SHARES", uint256(1))
        });
        d = _deploy(sender, p);
        vm.stopBroadcast();
        check(d, p, sender);
        _log(d, p);
    }

    function runAs(address sender, Params memory p) external returns (Deployment memory d) {
        vm.startBroadcast(sender);
        d = _deploy(sender, p);
        vm.stopBroadcast();
        check(d, p, sender);
    }

    function _deploy(address governor, Params memory p) internal returns (Deployment memory d) {
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One (or a fork of it)");
        require(p.collaterals.length > 0, "no collaterals");
        require(p.borrowLTV > 0 && p.borrowLTV < p.liqLTV && p.liqLTV < 1e4, "LTVs");

        // Price routes
        d.usdcUsdOracle = address(new FixedRateOracle(ArbAddresses.USDC, ArbAddresses.USD, 1e18));
        d.router = new EulerRouter(ArbAddresses.EVC, governor);
        d.router.govSetConfig(ArbAddresses.USDC, ArbAddresses.USD, d.usdcUsdOracle);

        // IRM + hub
        d.irm = IKinkIRMFactory(ArbAddresses.KINK_IRM_FACTORY).deploy(IRM_BASE, IRM_SLOPE1, IRM_SLOPE2, IRM_KINK);
        d.hub = IEVault(
            IGenericFactory(ArbAddresses.EVAULT_FACTORY).createProxy(
                address(0), true, abi.encodePacked(ArbAddresses.USDC, address(d.router), ArbAddresses.USD)
            )
        );
        d.hub.setInterestRateModel(d.irm);
        d.hub.setMaxLiquidationDiscount(MAX_LIQ_DISCOUNT);
        d.hub.setLiquidationCoolOffTime(LIQ_COOL_OFF);
        d.hub.setInterestFee(INTEREST_FEE);
        d.hub.setFeeReceiver(p.feeReceiver);
        d.hub.setCaps(_capWhole(p.hubSupplyCapUsdc, 6), _capWhole(p.hubBorrowCapUsdc, 6));
        // EVK vaults are created with every operation disabled; enable all, no hook (D15 test simplification)
        d.hub.setHookConfig(address(0), 0);

        // Escrows, routes, LTVs
        d.escrows = new IEVault[](p.collaterals.length);
        for (uint256 i; i < p.collaterals.length; ++i) {
            address w = p.collaterals[i];
            IEVault e = IEVault(
                IGenericFactory(ArbAddresses.EVAULT_FACTORY).createProxy(
                    address(0), true, abi.encodePacked(w, address(0), address(0))
                )
            );
            e.setCaps(_capWhole(p.escrowCapShares, IEVault(w).decimals()), 0);
            e.setHookConfig(address(0), 0);
            d.router.govSetConfig(w, ArbAddresses.USD, p.adapter);
            d.router.govSetResolvedVault(address(e), true);
            d.hub.setLTV(address(e), p.borrowLTV, p.liqLTV, 0);
            d.escrows[i] = e;
        }
    }

    /// @notice Config check (POP-14 subset). Reverts on the first difference.
    function check(Deployment memory d, Params memory p, address governor) public view {
        IGenericFactory f = IGenericFactory(ArbAddresses.EVAULT_FACTORY);
        require(f.isProxy(address(d.hub)), "hub not from factory");
        require(d.hub.asset() == ArbAddresses.USDC, "hub asset");
        require(d.hub.oracle() == address(d.router), "hub oracle");
        require(d.hub.unitOfAccount() == ArbAddresses.USD, "hub unit");
        require(d.hub.feeReceiver() == p.feeReceiver && p.feeReceiver != address(0), "fee receiver");
        require(d.hub.governorAdmin() == governor, "hub governor");
        (uint16 sc, uint16 bc) = d.hub.caps();
        require(sc != 0 && bc != 0, "hub caps must be finite");
        (address ht, uint32 hops) = d.hub.hookConfig();
        require(ht == address(0) && hops == 0, "hub operations not enabled");
        require(d.router.governor() == governor, "router governor");
        require(d.router.getConfiguredOracle(ArbAddresses.USDC, ArbAddresses.USD) == d.usdcUsdOracle, "usdc route");
        for (uint256 i; i < p.collaterals.length; ++i) {
            address w = p.collaterals[i];
            IEVault e = d.escrows[i];
            require(f.isProxy(address(e)), "escrow not from factory");
            require(e.asset() == w, "escrow asset");
            require(e.oracle() == address(0) && e.unitOfAccount() == address(0), "escrow must have no oracle");
            (uint16 esc,) = e.caps();
            require(esc != 0, "escrow cap must be finite");
            (ht, hops) = e.hookConfig();
            require(ht == address(0) && hops == 0, "escrow operations not enabled");
            require(d.router.getConfiguredOracle(w, ArbAddresses.USD) == p.adapter, "wrapper route != adapter");
            require(d.router.resolvedVaults(w) == address(0), "wrapper must never be a resolved vault (PATH-2)");
            require(d.router.resolvedVaults(address(e)) == w, "escrow not resolved to wrapper");
            require(d.hub.LTVBorrow(address(e)) == p.borrowLTV, "borrow LTV");
            require(d.hub.LTVLiquidation(address(e)) == p.liqLTV, "liquidation LTV");
        }
    }

    /// @dev Cap of `whole` units of a token with `dec` decimals: mantissa 100 * 10^(dec + log10(whole)) / 100.
    function _capWhole(uint256 whole, uint8 dec) internal pure returns (uint16) {
        require(whole > 0, "cap 0");
        uint16 exp = dec;
        uint256 m = whole * 100;
        while (m > 1023) {
            require(m % 10 == 0, "cap not representable");
            m /= 10;
            exp++;
        }
        return AmountCap.encode(uint16(m), exp);
    }

    function _log(Deployment memory d, Params memory p) internal pure {
        console.log("USDC/USD FixedRateOracle:", d.usdcUsdOracle);
        console.log("EulerRouter:             ", address(d.router));
        console.log("Kink IRM:                ", d.irm);
        console.log("USDC hub:                ", address(d.hub));
        for (uint256 i; i < d.escrows.length; ++i) {
            console.log("escrow for", p.collaterals[i], address(d.escrows[i]));
        }
    }
}
