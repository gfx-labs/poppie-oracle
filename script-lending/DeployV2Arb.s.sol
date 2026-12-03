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

interface IMultiplierView {
    function convertToAssets(uint256) external view returns (uint256);
    function uiMultiplier() external view returns (uint256);
    function decimals() external view returns (uint8);
}

/// @notice Arbitrum TEST instance C (POP-101): the v2 design around a freshly deployed audited oracle + adapter
/// (deploy those first with script/arbitrum/DeployOracleArb.s.sol: admin = broadcaster, KEEPER = the keeper key).
///
/// Design: stock Euler; P1 HubGuard on the USDC hub and P2 EscrowGuard on every escrow (current role-based code);
/// no P3-P5 (D19), so the broadcaster keeps the oracle admin and router governor roles and the keeper key holds the
/// oracle keeper slot directly. Skim is blocked on every escrow (RE-9).
///
/// Collateral: deployments/arbitrum-c-assets.json, passed in by script/arbitrum/deploy-c.sh as aligned lists:
///   ASSETS    priced and escrowed asset (xStocks V2 wrapper, or Reality rToken)
///   REALITY   true for Reality (price = stock x uiMultiplier), false for xStocks (stock x convertToAssets(1e18))
///   PRICES18  stock price, 18 dp, read from Data Streams at deploy time (script/arbitrum/seed-prices.py)
/// Env: ORACLE, ADAPTER, FEE_RECEIVER (P1 origination-fee receiver)
contract DeployV2Arb is Script {
    uint32 internal constant HUB_OPS = 20579; // DEPOSIT|MINT|SKIM|BORROW|FLASHLOAN|VAULT_STATUS_CHECK
    uint32 internal constant ESCROW_OPS = 63; // DEPOSIT|MINT|WITHDRAW|REDEEM|TRANSFER|SKIM
    address internal constant GROUP_BACKED = address(1);
    address internal constant GROUP_REALITY = address(2);

    // test parameters (placeholders; real values: POP-33 / POP-43)
    uint256 internal constant MAX_FEE_BPS = 100;
    uint16 internal constant FEE_BPS = 50;
    uint128 internal constant LIMIT = 10e6; // 10 USDC of net new borrows per window
    uint32 internal constant LIMIT_WINDOW = 1 hours;
    uint256 internal constant MAX_PAUSE = 1 days;
    uint256 internal constant MAX_WINDOW_LEN = 1 hours;
    uint256 internal constant MAX_WINDOWS_PER_DAY = 3;
    uint16 internal constant BREAKER_BPS = 2000;
    uint16 internal constant CUM_CAP_BPS = 3000;
    uint16 internal constant LTV_BORROW = 5000;
    uint16 internal constant LTV_LIQ = 6000;

    // Prime placeholder curve (same as DeployLendingArb)
    uint256 internal constant IRM_BASE = 634195839675291730;
    uint256 internal constant IRM_SLOPE1 = 738301127;
    uint256 internal constant IRM_SLOPE2 = 33223550757;
    uint32 internal constant IRM_KINK = 3435973836;

    address public oracle;
    address public adapter;
    address public usdcUsdOracle;
    address public router;
    address public irm;
    address public hub;
    address public p1;
    address public p2;
    address[] public assets;
    address[] public escrows;
    bool[] internal reality;
    uint256[] internal stockPrices;
    address internal w;
    address internal feeReceiver;

    function run() external {
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One");
        oracle = vm.envAddress("ORACLE");
        adapter = vm.envAddress("ADAPTER");
        feeReceiver = vm.envAddress("FEE_RECEIVER");
        assets = vm.envAddress("ASSETS", ",");
        reality = vm.envBool("REALITY", ",");
        stockPrices = vm.envUint("PRICES18", ",");
        require(assets.length == reality.length && assets.length == stockPrices.length, "list lengths");

        vm.startBroadcast();
        (, w,) = vm.readCallers();
        require(IPoppieEulerOracle(oracle).admin() == w, "oracle admin must be the broadcaster");
        require(IPoppieEulerOracle(oracle).keeper() != w, "keeper must be its own key (nonce clashes)");
        require(feeReceiver != w && feeReceiver != address(0), "fee receiver must differ from the borrower's receiver");
        _lending();
        _guards();
        _collateral();
        vm.stopBroadcast();
        check();
        _log();
    }

    function _lending() internal {
        usdcUsdOracle = address(new FixedRateOracle(ArbAddresses.USDC, ArbAddresses.USD, 1e18));
        EulerRouter r = new EulerRouter(ArbAddresses.EVC, w);
        router = address(r);
        r.govSetConfig(ArbAddresses.USDC, ArbAddresses.USD, usdcUsdOracle);
        irm = IKinkIRMFactory(ArbAddresses.KINK_IRM_FACTORY).deploy(IRM_BASE, IRM_SLOPE1, IRM_SLOPE2, IRM_KINK);

        IEVault h = IEVault(_proxy(ArbAddresses.USDC, router, ArbAddresses.USD));
        hub = address(h);
        h.setInterestRateModel(irm);
        h.setMaxLiquidationDiscount(1500);
        h.setLiquidationCoolOffTime(1);
        h.setInterestFee(1000);
        h.setFeeReceiver(w); // EVK interest-fee share; the P1 origination fee goes to `feeReceiver`
        h.setCaps(AmountCap.encode(100, 9), AmountCap.encode(500, 8)); // 1,000 / 500 USDC
    }

    function _guards() internal {
        p1 = address(new HubGuard(ArbAddresses.EVC, ArbAddresses.EVAULT_FACTORY, ArbAddresses.CHAINALYSIS, MAX_FEE_BPS, MAX_PAUSE, w));
        p2 = address(
            new EscrowGuard(
                ArbAddresses.EVC, ArbAddresses.EVAULT_FACTORY, ArbAddresses.CHAINALYSIS, MAX_WINDOW_LEN, MAX_WINDOWS_PER_DAY, MAX_PAUSE, w
            )
        );
        HubGuard g1 = HubGuard(p1);
        g1.grantRole(g1.GUARDIAN_ROLE(), w);
        g1.grantRole(g1.DENYLISTER_ROLE(), w);
        EscrowGuard g2 = EscrowGuard(p2);
        g2.grantRole(g2.GUARDIAN_ROLE(), w);
        g2.grantRole(g2.SCHEDULER_ROLE(), w);
        g2.grantRole(g2.DENYLISTER_ROLE(), w);
        // configure first, then hook (setting the hook also enables every un-hooked operation)
        g1.setHub(hub, LIMIT, LIMIT_WINDOW, FEE_BPS, feeReceiver, 0); // flash loans off
        IEVault(hub).setHookConfig(p1, HUB_OPS);
    }

    function _collateral() internal {
        uint256 n = assets.length;
        uint16[] memory cb = new uint16[](n);
        uint16[] memory cc = new uint16[](n);
        for (uint256 i; i < n; ++i) (cb[i], cc[i]) = (BREAKER_BPS, CUM_CAP_BPS);
        IPoppieEulerOracle(oracle).configureAssets(assets, cb, cc);

        EulerRouter r = EulerRouter(router);
        EscrowGuard g2 = EscrowGuard(p2);
        for (uint256 i; i < n; ++i) {
            address a = assets[i];
            uint8 dec = IMultiplierView(a).decimals();
            uint256 mult = reality[i] ? IMultiplierView(a).uiMultiplier() : IMultiplierView(a).convertToAssets(10 ** dec);
            // price of one whole token, 18 dp: stock price x multiplier (both 18 dp; mult scaled to the token's dp)
            // forge-lint: disable-next-line(unsafe-typecast) stock price x multiplier is far below 2^128
            IPoppieEulerOracle(oracle).adminSetPrice(a, uint128(stockPrices[i] * mult / 10 ** dec));
            PoppieEulerAdapter(adapter).registerBase(a, dec);
            r.govSetConfig(a, ArbAddresses.USD, adapter);

            address e = _proxy(a, address(0), address(0));
            escrows.push(e);
            IEVault(e).setCaps(AmountCap.encode(100, uint16(dec) + 1), 0); // 10 whole tokens
            g2.setEscrow(e, reality[i] ? GROUP_REALITY : GROUP_BACKED);
            g2.setSkimDisabled(e, true);
            IEVault(e).setHookConfig(p2, ESCROW_OPS);
            r.govSetResolvedVault(e, true);
            IEVault(hub).setLTV(e, LTV_BORROW, LTV_LIQ, 0);
        }
    }

    function _proxy(address asset, address o, address unit) internal returns (address) {
        return IGenericFactory(ArbAddresses.EVAULT_FACTORY).createProxy(address(0), true, abi.encodePacked(asset, o, unit));
    }

    function check() public view {
        IPoppieEulerOracle o = IPoppieEulerOracle(oracle);
        EulerRouter r = EulerRouter(router);
        IEVault h = IEVault(hub);
        require(o.admin() == w && r.governor() == w, "admin roles");
        require(h.governorAdmin() == w && h.oracle() == router && h.asset() == ArbAddresses.USDC, "hub wiring");
        (address ht, uint32 hops) = h.hookConfig();
        require(ht == p1 && hops == HUB_OPS, "hub hook");
        (bool configured,,,,,,,,) = HubGuard(p1).cfg(hub);
        require(configured, "P1 hub not configured");
        require(r.getQuote(1e6, ArbAddresses.USDC, ArbAddresses.USD) == 1e18, "USDC route");
        for (uint256 i; i < assets.length; ++i) {
            IEVault e = IEVault(escrows[i]);
            require(e.asset() == assets[i] && e.oracle() == address(0), "escrow");
            (ht, hops) = e.hookConfig();
            require(ht == p2 && hops == ESCROW_OPS, "escrow hook");
            require(EscrowGuard(p2).skimDisabled(escrows[i]), "skim");
            require(r.getConfiguredOracle(assets[i], ArbAddresses.USD) == adapter, "route");
            require(r.resolvedVaults(assets[i]) == address(0), "asset resolved (PATH-2)");
            require(r.resolvedVaults(escrows[i]) == assets[i], "escrow resolved");
            require(h.LTVBorrow(escrows[i]) == LTV_BORROW && h.LTVLiquidation(escrows[i]) == LTV_LIQ, "LTV");
            require(o.getPrice(assets[i]) > 0, "price");
            require(r.getQuote(1e18, escrows[i], ArbAddresses.USD) > 0, "escrow quote");
        }
    }

    function _log() internal view {
        console.log("ADDR oracle", oracle);
        console.log("ADDR adapter", adapter);
        console.log("ADDR usdcUsdOracle", usdcUsdOracle);
        console.log("ADDR router", router);
        console.log("ADDR irm", irm);
        console.log("ADDR hub", hub);
        console.log("ADDR P1_HubGuard", p1);
        console.log("ADDR P2_EscrowGuard", p2);
        for (uint256 i; i < assets.length; ++i) {
            console.log("ESCROW", assets[i], escrows[i]);
        }
    }
}
