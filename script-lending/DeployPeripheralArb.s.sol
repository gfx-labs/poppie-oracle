// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {EulerRouter} from "euler-price-oracle/EulerRouter.sol";
import {FixedRateOracle} from "euler-price-oracle/adapter/fixed/FixedRateOracle.sol";
import {ArbAddresses} from "../script/arbitrum/ArbAddresses.sol";
import {IGenericFactory, IKinkIRMFactory, IEVault, AmountCap} from "./EulerInterfaces.sol";
import {IPoppieEulerOracle} from "../src/interfaces/IPoppieEulerOracle.sol";
import {PoppieEulerAdapter} from "../src/PoppieEulerAdapter.sol";
import {HubGuard} from "../src/peripheral/capability/HubGuard.sol";
import {EscrowGuard} from "../src/peripheral/capability/EscrowGuard.sol";
import {OracleAdminGuard} from "../src/peripheral/hardening/OracleAdminGuard.sol";
import {KeeperForwarder} from "../src/peripheral/hardening/KeeperForwarder.sol";
import {RouterGovernor} from "../src/peripheral/hardening/RouterGovernor.sol";
import {IEVCSubset} from "../src/peripheral/interfaces/IEVCSubset.sol";
import {ISanctionsList} from "../src/peripheral/interfaces/ISanctionsList.sol";
import {IEulerRouterSubset} from "../src/peripheral/interfaces/IEulerRouterSubset.sol";
import {IAdapterSubset} from "../src/peripheral/interfaces/IAdapterSubset.sol";
import {IFactorySubset} from "../src/peripheral/interfaces/IFactoryAndAssetSubset.sol";

interface IMultiplierView {
    function convertToAssets(uint256) external view returns (uint256);
    function uiMultiplier() external view returns (uint256);
}

/// @notice Arbitrum TEST instance B: the PERIPHERAL design around a freshly deployed audited oracle + adapter
/// (deploy those first with script/arbitrum/DeployOracleArb.s.sol, admin = keeper = broadcaster).
///
/// Order (one broadcaster = every role, test only):
///   1. USDC/USD FixedRateOracle, EulerRouter (USDC route set directly), kink IRM, USDC hub, AAPLx-wrapper and
///      rAAPL escrows (caps, LTVs, fees)
///   2. P1 HubGuard, P2 EscrowGuard, P3 OracleAdminGuard, P4 KeeperForwarder, P5 RouterGovernor
///   3. install: P1.setHub -> hub.setHookConfig(P1, 20579); P2.setEscrow -> escrow.setHookConfig(P2, 63);
///      oracle.setKeeper(P4) + P4.addKeeper; oracle.transferAdmin(P3) + P3.acceptOracleAdmin;
///      router.transferGovernance(P5)
///   4. list through the guards: P3.submit(configureAssets), P3.submit(adminSetPrice) (first prices are instant);
///      adapter.registerBase; P5.addRoute + P5.addResolvedVault
///   5. config check
///
/// Env: ORACLE, ADAPTER, FEE_RECEIVER (P1 origination-fee receiver), AAPL_PRICE18 (stock price, 18 dp)
contract DeployPeripheralArb is Script {
    // hub hook ops: DEPOSIT|MINT|SKIM|BORROW|FLASHLOAN|VAULT_STATUS_CHECK; escrow: DEPOSIT|MINT|WITHDRAW|REDEEM|TRANSFER|SKIM
    uint32 internal constant HUB_OPS = 20579;
    uint32 internal constant ESCROW_OPS = 63;
    address internal constant ESCROW_GROUP = address(1);

    // test parameters (placeholders; real values: POP-33). Instance B (2026-11-26) was deployed from f1445d5,
    // before P1/P2 moved to Euler conventions (role-based access, factory-checked isHookTarget).
    uint256 internal constant MAX_FEE_BPS = 100;
    uint16 internal constant FEE_BPS = 50;
    uint128 internal constant LIMIT = 3e6; // 3 USDC per window
    uint32 internal constant LIMIT_WINDOW = 1 hours;
    uint256 internal constant MAX_PAUSE = 1 days;
    uint256 internal constant MAX_WINDOW_LEN = 1 hours;
    uint256 internal constant MAX_WINDOWS_PER_DAY = 3;
    uint256 internal constant BAND_BPS = 500;
    uint256 internal constant DELAY = 10 minutes;
    uint256 internal constant LONG_DELAY = 30 minutes;
    uint32 internal constant KEEPER_PAUSES = 1;
    uint32 internal constant KEEPER_PAUSE_WINDOW = 1 hours;

    // Prime placeholder curve (same as DeployLendingArb)
    uint256 internal constant IRM_BASE = 634195839675291730;
    uint256 internal constant IRM_SLOPE1 = 738301127;
    uint256 internal constant IRM_SLOPE2 = 33223550757;
    uint32 internal constant IRM_KINK = 3435973836;

    struct D {
        address oracle;
        address adapter;
        address usdcUsdOracle;
        address router;
        address irm;
        address hub;
        address escrowAapl;
        address escrowRaapl;
        address p1;
        address p2;
        address p3;
        address p4;
        address p5;
    }

    D internal d;
    address internal w;
    address internal feeReceiver;

    function run() external returns (D memory) {
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One");
        d.oracle = vm.envAddress("ORACLE");
        d.adapter = vm.envAddress("ADAPTER");
        feeReceiver = vm.envAddress("FEE_RECEIVER");
        uint256 aapl = vm.envUint("AAPL_PRICE18");

        vm.startBroadcast();
        (, w,) = vm.readCallers();
        require(IPoppieEulerOracle(d.oracle).admin() == w && IPoppieEulerOracle(d.oracle).keeper() == w, "oracle roles");
        require(feeReceiver != w && feeReceiver != address(0), "fee receiver must differ from the borrower's receiver");
        _lending();
        _guards();
        _install();
        _list(aapl);
        vm.stopBroadcast();
        check();
        _log();
        return d;
    }

    function _lending() internal {
        d.usdcUsdOracle = address(new FixedRateOracle(ArbAddresses.USDC, ArbAddresses.USD, 1e18));
        EulerRouter router = new EulerRouter(ArbAddresses.EVC, w);
        d.router = address(router);
        router.govSetConfig(ArbAddresses.USDC, ArbAddresses.USD, d.usdcUsdOracle); // not an adapter route: P5 can't add it
        d.irm = IKinkIRMFactory(ArbAddresses.KINK_IRM_FACTORY).deploy(IRM_BASE, IRM_SLOPE1, IRM_SLOPE2, IRM_KINK);

        IEVault hub = IEVault(_proxy(ArbAddresses.USDC, d.router, ArbAddresses.USD));
        d.hub = address(hub);
        hub.setInterestRateModel(d.irm);
        hub.setMaxLiquidationDiscount(1500);
        hub.setLiquidationCoolOffTime(1);
        hub.setInterestFee(1000);
        hub.setFeeReceiver(w); // EVK interest-fee share; the P1 origination fee goes to `feeReceiver`
        hub.setCaps(AmountCap.encode(100, 8), AmountCap.encode(500, 7)); // 100 / 50 USDC

        d.escrowAapl = _escrow(ArbAddresses.AAPLX_WRAPPER);
        d.escrowRaapl = _escrow(ArbAddresses.RAAPL);
    }

    function _escrow(address asset) internal returns (address e) {
        e = _proxy(asset, address(0), address(0));
        IEVault(e).setCaps(AmountCap.encode(100, 18), 0); // 1 whole unit (18 dp)
    }

    function _proxy(address asset, address oracle, address unit) internal returns (address) {
        return IGenericFactory(ArbAddresses.EVAULT_FACTORY).createProxy(address(0), true, abi.encodePacked(asset, oracle, unit));
    }

    function _guards() internal {
        IEVCSubset evc = IEVCSubset(ArbAddresses.EVC);
        ISanctionsList s = ISanctionsList(ArbAddresses.CHAINALYSIS);
        d.p1 = address(
            new HubGuard(address(evc), ArbAddresses.EVAULT_FACTORY, address(s), MAX_FEE_BPS, MAX_PAUSE, w)
        );
        d.p2 = address(
            new EscrowGuard(
                address(evc), ArbAddresses.EVAULT_FACTORY, address(s), MAX_WINDOW_LEN, MAX_WINDOWS_PER_DAY, MAX_PAUSE, w
            )
        );
        HubGuard(d.p1).grantRole(HubGuard(d.p1).GUARDIAN_ROLE(), w);
        HubGuard(d.p1).grantRole(HubGuard(d.p1).DENYLISTER_ROLE(), w);
        EscrowGuard(d.p2).grantRole(EscrowGuard(d.p2).GUARDIAN_ROLE(), w);
        EscrowGuard(d.p2).grantRole(EscrowGuard(d.p2).SCHEDULER_ROLE(), w);
        EscrowGuard(d.p2).grantRole(EscrowGuard(d.p2).DENYLISTER_ROLE(), w);
        d.p3 = address(new OracleAdminGuard(IPoppieEulerOracle(d.oracle), BAND_BPS, DELAY, LONG_DELAY, w, w, w, w));
        d.p4 = address(new KeeperForwarder(IPoppieEulerOracle(d.oracle), w, w, KEEPER_PAUSES, KEEPER_PAUSE_WINDOW));
        d.p5 = address(
            new RouterGovernor(
                IEulerRouterSubset(d.router), IAdapterSubset(d.adapter), IFactorySubset(ArbAddresses.EVAULT_FACTORY), w, w
            )
        );
    }

    function _install() internal {
        // P1 on the hub: configure first, then hook (setting the hook also enables every un-hooked operation)
        HubGuard(d.p1).setHub(d.hub, LIMIT, LIMIT_WINDOW, FEE_BPS, feeReceiver, 0); // flash loans off
        IEVault(d.hub).setHookConfig(d.p1, HUB_OPS);
        // P2 on both escrows
        EscrowGuard(d.p2).setEscrow(d.escrowAapl, ESCROW_GROUP);
        EscrowGuard(d.p2).setEscrow(d.escrowRaapl, ESCROW_GROUP);
        IEVault(d.escrowAapl).setHookConfig(d.p2, ESCROW_OPS);
        IEVault(d.escrowRaapl).setHookConfig(d.p2, ESCROW_OPS);
        // P4 holds the keeper slot (set directly while the broadcaster is still the oracle admin)
        IPoppieEulerOracle(d.oracle).setKeeper(d.p4);
        KeeperForwarder(d.p4).addKeeper(w);
        // P3 holds the oracle admin slot
        IPoppieEulerOracle(d.oracle).transferAdmin(d.p3);
        OracleAdminGuard(d.p3).acceptOracleAdmin();
        // P5 holds the router governor slot
        EulerRouter(d.router).transferGovernance(d.p5);
    }

    function _list(uint256 aapl) internal {
        address[] memory a = new address[](2);
        (a[0], a[1]) = (ArbAddresses.AAPLX_WRAPPER, ArbAddresses.RAAPL);
        uint16[] memory cb = new uint16[](2);
        (cb[0], cb[1]) = (2000, 2000);
        uint16[] memory cc = new uint16[](2);
        (cc[0], cc[1]) = (3000, 3000);
        OracleAdminGuard p3 = OracleAdminGuard(d.p3);
        p3.submit(d.oracle, abi.encodeCall(IPoppieEulerOracle.configureAssets, (a, cb, cc)));
        uint128 pA = uint128(aapl * IMultiplierView(a[0]).convertToAssets(1e18) / 1e18);
        uint128 pR = uint128(aapl * IMultiplierView(a[1]).uiMultiplier() / 1e18);
        p3.submit(d.oracle, abi.encodeCall(IPoppieEulerOracle.adminSetPrice, (a[0], pA))); // first price: instant
        p3.submit(d.oracle, abi.encodeCall(IPoppieEulerOracle.adminSetPrice, (a[1], pR)));
        PoppieEulerAdapter(d.adapter).registerBase(a[0], 18);
        PoppieEulerAdapter(d.adapter).registerBase(a[1], 18);
        RouterGovernor(d.p5).addRoute(a[0]);
        RouterGovernor(d.p5).addRoute(a[1]);
        RouterGovernor(d.p5).addResolvedVault(d.escrowAapl);
        RouterGovernor(d.p5).addResolvedVault(d.escrowRaapl);
        IEVault(d.hub).setLTV(d.escrowAapl, 5000, 6000, 0);
        IEVault(d.hub).setLTV(d.escrowRaapl, 5000, 6000, 0);
    }

    function check() public view {
        IPoppieEulerOracle o = IPoppieEulerOracle(d.oracle);
        EulerRouter r = EulerRouter(d.router);
        IEVault hub = IEVault(d.hub);
        require(o.admin() == d.p3 && o.keeper() == d.p4, "oracle slots");
        require(OracleAdminGuard(d.p3).safe() == w, "P3 safe");
        require(KeeperForwarder(d.p4).isKeeper(w), "P4 keeper");
        require(r.governor() == d.p5, "router governor");
        require(IGenericFactory(ArbAddresses.EVAULT_FACTORY).isProxy(d.hub), "hub");
        require(hub.governorAdmin() == w && hub.oracle() == d.router && hub.asset() == ArbAddresses.USDC, "hub wiring");
        (address ht, uint32 hops) = hub.hookConfig();
        require(ht == d.p1 && hops == HUB_OPS, "hub hook");
        (bool configured,,,,,,,,) = HubGuard(d.p1).cfg(d.hub);
        require(configured, "P1 hub not configured");
        address[2] memory es = [d.escrowAapl, d.escrowRaapl];
        address[2] memory as_ = [ArbAddresses.AAPLX_WRAPPER, ArbAddresses.RAAPL];
        for (uint256 i; i < 2; ++i) {
            IEVault e = IEVault(es[i]);
            require(e.asset() == as_[i] && e.oracle() == address(0), "escrow");
            (ht, hops) = e.hookConfig();
            require(ht == d.p2 && hops == ESCROW_OPS, "escrow hook");
            require(EscrowGuard(d.p2).groupOf(es[i]) == ESCROW_GROUP, "P2 escrow");
            require(r.getConfiguredOracle(as_[i], ArbAddresses.USD) == d.adapter, "route");
            require(r.resolvedVaults(as_[i]) == address(0), "asset resolved (PATH-2)");
            require(r.resolvedVaults(es[i]) == as_[i], "escrow resolved");
            require(hub.LTVBorrow(es[i]) == 5000 && hub.LTVLiquidation(es[i]) == 6000, "LTV");
            require(o.getPrice(as_[i]) > 0, "price");
        }
    }

    function _log() internal view {
        console.log("USDC/USD FixedRateOracle:", d.usdcUsdOracle);
        console.log("EulerRouter:", d.router);
        console.log("Kink IRM:", d.irm);
        console.log("USDC hub:", d.hub);
        console.log("AAPLx escrow:", d.escrowAapl);
        console.log("rAAPL escrow:", d.escrowRaapl);
        console.log("P1 HubGuard:", d.p1);
        console.log("P2 EscrowGuard:", d.p2);
        console.log("P3 OracleAdminGuard:", d.p3);
        console.log("P4 KeeperForwarder:", d.p4);
        console.log("P5 RouterGovernor:", d.p5);
    }
}
