// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ForkUtil} from "../test-peripheral/lib/ForkUtil.sol";
import {PoppieEulerOracle} from "../src/PoppieEulerOracle.sol";
import {PoppieEulerAdapter} from "../src/PoppieEulerAdapter.sol";
import {IPoppieEulerOracle} from "../src/interfaces/IPoppieEulerOracle.sol";
import {ArbAddresses} from "../script/arbitrum/ArbAddresses.sol";
import {DeployOracleArb} from "../script/arbitrum/DeployOracleArb.s.sol";
import {ListAssetsArb} from "../script/arbitrum/ListAssetsArb.s.sol";
import {DeployLendingArb} from "../script-lending/DeployLendingArb.s.sol";
import {IEVC, IEVault} from "../script-lending/EulerInterfaces.sol";

interface IWrapper {
    function deposit(uint256 assets, address receiver) external returns (uint256);
    function redeem(uint256 shares, address receiver, address owner) external returns (uint256);
    function convertToAssets(uint256) external view returns (uint256);
}

/// @notice Arbitrum TEST instance rehearsal on a fork (no broadcast): runs the real deploy, listing and
/// lending scripts against canonical Euler, then a full user cycle at the planned minimum sizes:
/// lend USDC, wrap + escrow an xStock, borrow, keeper price drop, third-party liquidation, repay.
///
///   FOUNDRY_PROFILE=arb-lending forge test -vv
contract ArbStackForkTest is ForkUtil {
    /// @dev The dev wallet that will deploy and operate the mainnet test instance (impersonated on the fork).
    address internal constant DEV_WALLET = 0x3CB68a6762041aA05E762814A8791CA9d98E79A0;
    address internal deployer = DEV_WALLET;
    address internal keeper = makeAddr("keeper");
    address internal lender = makeAddr("lender");
    address internal borrower = makeAddr("borrower");
    address internal liquidator = makeAddr("liquidator");

    IEVC internal constant EVC = IEVC(ArbAddresses.EVC);
    IERC20 internal constant USDC = IERC20(ArbAddresses.USDC);

    // Planned minimum-size test amounts (docs/arbitrumTest/Runbook.md, "Minimum amounts")
    // Backed's minimum order is $10 (xStocks API limitsPerPeriod.minOrderFiatValue = 1000 cents); below it
    // Enso routes through thin DEX liquidity at ~34% impact. So collateral is $10.50 of AAPLx.
    uint256 internal constant LEND_USDC = 5.2e6; // $5.20
    uint256 internal constant COLLATERAL_USD = 10.5e18; // $10.50 of AAPLx (18 dp USD)
    uint256 internal constant BORROW_USDC = 5e6; // $5.00 (~47.6% of collateral, borrow LTV 50%)

    uint256 internal constant AAPL = 353e18; // ~AAPLx/USDC on Backed via Enso, 2026-11-24 (18 dp stock price)
    uint256 internal constant SPY = 680e18;

    PoppieEulerOracle internal oracle;
    PoppieEulerAdapter internal adapter;
    DeployLendingArb.Deployment internal d;
    DeployLendingArb.Params internal lp;
    ListAssetsArb internal lister;
    IEVault internal hub;
    IEVault internal escrow; // AAPLx escrow

    function setUp() public {
        if (!_forkArbitrum()) return;

        // 1. oracle + adapter
        (oracle, adapter) = new DeployOracleArb().runAs(
            deployer,
            DeployOracleArb.Params({admin: deployer, keeper: keeper, maxPriceAge: 3600, anchorWindow: 86400})
        );

        // 2. listing: configure, seed, register
        lister = new ListAssetsArb();
        address[] memory assets = new address[](2);
        (assets[0], assets[1]) = (ArbAddresses.AAPLX_WRAPPER, ArbAddresses.SPYX_WRAPPER);
        uint256[] memory px = new uint256[](2);
        (px[0], px[1]) = (AAPL, SPY);
        lister.runAs(
            deployer,
            ListAssetsArb.Params({
                oracle: IPoppieEulerOracle(address(oracle)),
                adapter: adapter,
                assets: assets,
                stockPrices: px,
                breakerBps: 2000,
                cumCapBps: 3000
            })
        );

        // 3. lending stack
        lp.adapter = address(adapter);
        lp.collaterals = assets;
        lp.feeReceiver = deployer;
        lp.borrowLTV = 5000;
        lp.liqLTV = 6000;
        lp.hubSupplyCapUsdc = 100;
        lp.hubBorrowCapUsdc = 50;
        lp.escrowCapShares = 1;
        d = new DeployLendingArb().runAs(deployer, lp);
        hub = d.hub;
        escrow = d.escrows[0];
    }

    modifier onlyFork() {
        if (block.chainid != ArbAddresses.CHAIN_ID) return;
        _;
    }

    // ── deployment / config ──

    function test_arb_deploymentWiring() public view onlyFork {
        assertEq(oracle.admin(), deployer);
        assertEq(oracle.keeper(), keeper);
        // the router prices escrow shares through the Poppie adapter
        uint256 m = IWrapper(ArbAddresses.AAPLX_WRAPPER).convertToAssets(1e18);
        uint256 q = d.router.getQuote(1e18, address(escrow), ArbAddresses.USD);
        // fresh escrow: 1 share ~ 1 wrapper share (EVK virtual deposit rounding aside)
        assertApproxEqRel(q, AAPL * m / 1e18, 1e15);
        assertEq(d.router.getQuote(1e6, ArbAddresses.USDC, ArbAddresses.USD), 1e18);
        console.log("AAPLx wrapper oracle price (18dp):", oracle.getPrice(ArbAddresses.AAPLX_WRAPPER));
    }

    function test_arb_listingIsIdempotent() public onlyFork {
        address[] memory assets = new address[](1);
        assets[0] = ArbAddresses.AAPLX_WRAPPER;
        uint256[] memory px = new uint256[](1);
        px[0] = 271e18;
        lister.runAs(
            deployer,
            ListAssetsArb.Params({
                oracle: IPoppieEulerOracle(address(oracle)),
                adapter: adapter,
                assets: assets,
                stockPrices: px,
                breakerBps: 2000,
                cumCapBps: 3000
            })
        );
        assertEq(uint256(oracle.getPrice(assets[0])), lister.wrapperPrice(assets[0], 271e18));
    }

    // ── full user cycle at minimum sizes ──

    function test_arb_lendBorrowLiquidate() public onlyFork {
        // lender supplies $5
        deal(address(USDC), lender, LEND_USDC);
        vm.startPrank(lender);
        USDC.approve(address(hub), type(uint256).max);
        hub.deposit(LEND_USDC, lender);
        vm.stopPrank();

        // borrower: ~$6 of AAPLx token -> V2 wrapper -> escrow; enable on EVC; borrow $2.50
        uint256 tokenAmt = COLLATERAL_USD * 1e18 / AAPL; // token units at M~1
        vm.prank(ArbAddresses.BACKED_EOA);
        IERC20(ArbAddresses.AAPLX_TOKEN).transfer(borrower, tokenAmt);
        vm.startPrank(borrower);
        IERC20(ArbAddresses.AAPLX_TOKEN).approve(ArbAddresses.AAPLX_WRAPPER, type(uint256).max);
        uint256 wShares = IWrapper(ArbAddresses.AAPLX_WRAPPER).deposit(IERC20(ArbAddresses.AAPLX_TOKEN).balanceOf(borrower), borrower);
        IERC20(ArbAddresses.AAPLX_WRAPPER).approve(address(escrow), type(uint256).max);
        escrow.deposit(wShares, borrower);
        EVC.enableCollateral(borrower, address(escrow));
        EVC.enableController(borrower, address(hub));
        hub.borrow(BORROW_USDC, borrower);
        vm.stopPrank();
        assertEq(USDC.balanceOf(borrower), BORROW_USDC);

        (uint256 cv, uint256 lv) = hub.accountLiquidity(borrower, true);
        console.log("collateral value (liq-adjusted, USD 18dp):", cv);
        console.log("liability value (USD 18dp):               ", lv);
        assertGt(cv, lv, "healthy after borrow");

        // keeper: -19% then -8% (each inside the 20% breaker; ~25.5% total inside the 30% cumulative cap)
        vm.warp(block.timestamp + 60);
        uint128 p0 = uint128(uint256(oracle.getPrice(ArbAddresses.AAPLX_WRAPPER)));
        _push(ArbAddresses.AAPLX_WRAPPER, p0 * 81 / 100);
        (cv, lv) = hub.accountLiquidity(borrower, true);
        assertGt(cv, lv, "still healthy after -19%");
        uint128 p1 = p0 * 81 / 100 * 92 / 100;
        _push(ArbAddresses.AAPLX_WRAPPER, p1);
        (cv, lv) = hub.accountLiquidity(borrower, true);
        assertLt(cv, lv, "liquidatable after -25.5%");

        // guards: a 21% single move trips the breaker; a further -10% (33% from the anchor) trips the cumulative cap
        address[] memory a = new address[](1);
        a[0] = ArbAddresses.AAPLX_WRAPPER;
        uint128[] memory pp = new uint128[](1);
        pp[0] = p1 * 79 / 100;
        vm.prank(keeper);
        vm.expectRevert();
        oracle.keeperPushPrices(a, pp);
        pp[0] = p1 * 90 / 100;
        vm.prank(keeper);
        vm.expectRevert();
        oracle.keeperPushPrices(a, pp);

        // liquidator: in one EVC batch, liquidate (takes debt + escrow shares) and repay the debt
        (uint256 maxRepay, uint256 maxYield) = hub.checkLiquidation(liquidator, borrower, address(escrow));
        assertGt(maxRepay, 0);
        console.log("maxRepay (USDC 6dp):", maxRepay, "maxYield (escrow shares):", maxYield);
        deal(address(USDC), liquidator, maxRepay + 1e6);
        vm.startPrank(liquidator);
        USDC.approve(address(hub), type(uint256).max);
        EVC.enableController(liquidator, address(hub));
        EVC.enableCollateral(liquidator, address(escrow));
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = IEVC.BatchItem(
            address(hub), liquidator, 0, abi.encodeCall(IEVault.liquidate, (borrower, address(escrow), maxRepay, 0))
        );
        items[1] = IEVC.BatchItem(address(hub), liquidator, 0, abi.encodeCall(IEVault.repay, (type(uint256).max, liquidator)));
        EVC.batch(items);
        // exit: escrow -> wrapper -> xStock token (selling it is via Backed/Enso, out of scope on a fork)
        uint256 sh = escrow.balanceOf(liquidator);
        uint256 w = escrow.redeem(sh, liquidator, liquidator);
        uint256 tok = IWrapper(ArbAddresses.AAPLX_WRAPPER).redeem(w, liquidator, liquidator);
        vm.stopPrank();
        assertEq(hub.debtOf(liquidator), 0);
        assertGt(tok, 0);
        console.log("liquidator AAPLx tokens received:", tok);
        console.log("borrower remaining debt (USDC 6dp):", hub.debtOf(borrower));

        // borrower repays the rest and leaves; lender withdraws what cash allows
        uint256 rest = hub.debtOf(borrower);
        if (rest > 0) {
            deal(address(USDC), borrower, USDC.balanceOf(borrower) + rest);
            vm.startPrank(borrower);
            USDC.approve(address(hub), type(uint256).max);
            hub.repay(type(uint256).max, borrower);
            vm.stopPrank();
        }
        assertEq(hub.totalBorrows(), 0);
        uint256 lenderShares = hub.balanceOf(lender);
        vm.prank(lender);
        hub.redeem(lenderShares, lender, lender);
        console.log("lender USDC back (6dp):", USDC.balanceOf(lender));
    }

    /// @notice The mainnet test cannot wait for a 25% market drop, so it triggers liquidation the way
    /// governance would wind a name down: cut the liquidation LTV below the position's current LTV.
    function test_arb_liquidateViaLtvCut() public onlyFork {
        _lendAndBorrow();
        (uint256 cv, uint256 lv) = hub.accountLiquidity(borrower, true);
        assertGt(cv, lv);

        vm.warp(block.timestamp + 60);
        _push(ArbAddresses.AAPLX_WRAPPER, uint128(uint256(oracle.getPrice(ArbAddresses.AAPLX_WRAPPER)))); // keep fresh
        vm.prank(deployer);
        hub.setLTV(address(escrow), 3000, 4000, 0); // ~48% position LTV > 40% liquidation LTV
        (cv, lv) = hub.accountLiquidity(borrower, true);
        assertLt(cv, lv, "liquidatable after the LTV cut");

        // liquidator == lender wallet in the mainnet plan; funded with the borrowed USDC
        (uint256 maxRepay,) = hub.checkLiquidation(lender, borrower, address(escrow));
        assertGt(maxRepay, 0);
        vm.prank(borrower);
        USDC.transfer(lender, BORROW_USDC);
        deal(address(USDC), lender, USDC.balanceOf(lender) + 0.1e6); // debt rounds up; keep a small buffer
        vm.startPrank(lender);
        EVC.enableController(lender, address(hub));
        EVC.enableCollateral(lender, address(escrow));
        IEVC.BatchItem[] memory items = new IEVC.BatchItem[](2);
        items[0] = IEVC.BatchItem(
            address(hub), lender, 0, abi.encodeCall(IEVault.liquidate, (borrower, address(escrow), maxRepay, 0))
        );
        items[1] = IEVC.BatchItem(address(hub), lender, 0, abi.encodeCall(IEVault.repay, (type(uint256).max, lender)));
        EVC.batch(items);
        vm.stopPrank();
        assertEq(hub.debtOf(lender), 0);
        console.log("repaid (USDC 6dp):", maxRepay, "borrower debt left:", hub.debtOf(borrower));
        console.log("seized escrow shares:", escrow.balanceOf(lender));
    }

    /// @notice The mainnet plan with ONE funded wallet: the dev wallet is deployer, admin, governor, lender and
    /// liquidator (EVC account 0); the borrower is its EVC sub-account 1. Collateral arrives as AAPLx token
    /// (what the Enso -> Backed route delivers), is wrapped and escrowed for the sub-account.
    function test_arb_devWalletSubAccountCycle() public onlyFork {
        address W = DEV_WALLET;
        address sub1 = address(uint160(W) ^ 1);
        uint256 tokenAmt = COLLATERAL_USD * 1e18 / AAPL;
        vm.prank(ArbAddresses.BACKED_EOA);
        IERC20(ArbAddresses.AAPLX_TOKEN).transfer(W, tokenAmt); // stands in for the Enso buy
        deal(address(USDC), W, LEND_USDC + 0.1e6);

        vm.startPrank(W);
        // lend
        USDC.approve(address(hub), type(uint256).max);
        hub.deposit(LEND_USDC, W);
        // wrap + escrow for sub-account 1, enable, borrow to W
        IERC20(ArbAddresses.AAPLX_TOKEN).approve(ArbAddresses.AAPLX_WRAPPER, type(uint256).max);
        uint256 ws = IWrapper(ArbAddresses.AAPLX_WRAPPER).deposit(IERC20(ArbAddresses.AAPLX_TOKEN).balanceOf(W), W);
        IERC20(ArbAddresses.AAPLX_WRAPPER).approve(address(escrow), type(uint256).max);
        escrow.deposit(ws, sub1);
        IEVC.BatchItem[] memory b = new IEVC.BatchItem[](3);
        b[0] = IEVC.BatchItem(address(EVC), address(0), 0, abi.encodeCall(IEVC.enableCollateral, (sub1, address(escrow))));
        b[1] = IEVC.BatchItem(address(EVC), address(0), 0, abi.encodeCall(IEVC.enableController, (sub1, address(hub))));
        b[2] = IEVC.BatchItem(address(hub), sub1, 0, abi.encodeCall(IEVault.borrow, (BORROW_USDC, W)));
        EVC.batch(b);
        vm.stopPrank();
        (uint256 cv, uint256 lv) = hub.accountLiquidity(sub1, true);
        console.log("sub1 collateral (liq-adj) / liability, USD 18dp:", cv, lv);
        assertGt(cv, lv);

        // keeper keeps the price fresh; governor cuts the liquidation LTV below the position
        vm.warp(block.timestamp + 60);
        _push(ArbAddresses.AAPLX_WRAPPER, uint128(uint256(oracle.getPrice(ArbAddresses.AAPLX_WRAPPER))));
        vm.prank(W);
        hub.setLTV(address(escrow), 3000, 4000, 0);

        // W (account 0) liquidates its own sub-account 1, then repays the debt it took over
        (uint256 maxRepay, uint256 maxYield) = hub.checkLiquidation(W, sub1, address(escrow));
        console.log("maxRepay (USDC 6dp) / maxYield (escrow shares):", maxRepay, maxYield);
        assertGt(maxRepay, 0, "same-owner liquidation not allowed");
        vm.startPrank(W);
        IEVC.BatchItem[] memory l = new IEVC.BatchItem[](4);
        l[0] = IEVC.BatchItem(address(EVC), address(0), 0, abi.encodeCall(IEVC.enableController, (W, address(hub))));
        l[1] = IEVC.BatchItem(address(EVC), address(0), 0, abi.encodeCall(IEVC.enableCollateral, (W, address(escrow))));
        l[2] = IEVC.BatchItem(address(hub), W, 0, abi.encodeCall(IEVault.liquidate, (sub1, address(escrow), maxRepay, 0)));
        l[3] = IEVC.BatchItem(address(hub), W, 0, abi.encodeCall(IEVault.repay, (type(uint256).max, W)));
        EVC.batch(l);

        // wind down: exit all escrow shares (W's seized + sub1's remainder), unwrap, withdraw the loan
        escrow.redeem(escrow.balanceOf(W), W, W);
        IEVC.BatchItem[] memory x = new IEVC.BatchItem[](1);
        x[0] = IEVC.BatchItem(address(escrow), sub1, 0, abi.encodeCall(IEVault.redeem, (escrow.balanceOf(sub1), W, sub1)));
        EVC.batch(x);
        IWrapper(ArbAddresses.AAPLX_WRAPPER).redeem(IERC20(ArbAddresses.AAPLX_WRAPPER).balanceOf(W), W, W);
        uint256 shares = hub.balanceOf(W);
        hub.redeem(shares, W, W);
        vm.stopPrank();

        assertEq(hub.debtOf(sub1), 0);
        assertEq(hub.debtOf(W), 0);
        console.log("W end: USDC (6dp)", USDC.balanceOf(W));
        console.log("W end: AAPLx token", IERC20(ArbAddresses.AAPLX_TOKEN).balanceOf(W), "started with", tokenAmt);
    }

    function _lendAndBorrow() internal {
        deal(address(USDC), lender, LEND_USDC);
        vm.startPrank(lender);
        USDC.approve(address(hub), type(uint256).max);
        hub.deposit(LEND_USDC, lender);
        vm.stopPrank();
        uint256 tokenAmt = COLLATERAL_USD * 1e18 / AAPL;
        vm.prank(ArbAddresses.BACKED_EOA);
        IERC20(ArbAddresses.AAPLX_TOKEN).transfer(borrower, tokenAmt);
        vm.startPrank(borrower);
        IERC20(ArbAddresses.AAPLX_TOKEN).approve(ArbAddresses.AAPLX_WRAPPER, type(uint256).max);
        uint256 wShares = IWrapper(ArbAddresses.AAPLX_WRAPPER).deposit(tokenAmt, borrower);
        IERC20(ArbAddresses.AAPLX_WRAPPER).approve(address(escrow), type(uint256).max);
        escrow.deposit(wShares, borrower);
        EVC.enableCollateral(borrower, address(escrow));
        EVC.enableController(borrower, address(hub));
        hub.borrow(BORROW_USDC, borrower);
        vm.stopPrank();
    }

    function test_arb_stalePriceBlocksBorrow() public onlyFork {
        deal(address(USDC), lender, LEND_USDC);
        vm.startPrank(lender);
        USDC.approve(address(hub), type(uint256).max);
        hub.deposit(LEND_USDC, lender);
        vm.stopPrank();

        uint256 tokenAmt = COLLATERAL_USD * 1e18 / AAPL;
        vm.prank(ArbAddresses.BACKED_EOA);
        IERC20(ArbAddresses.AAPLX_TOKEN).transfer(borrower, tokenAmt);
        vm.startPrank(borrower);
        IERC20(ArbAddresses.AAPLX_TOKEN).approve(ArbAddresses.AAPLX_WRAPPER, type(uint256).max);
        uint256 wShares = IWrapper(ArbAddresses.AAPLX_WRAPPER).deposit(tokenAmt, borrower);
        IERC20(ArbAddresses.AAPLX_WRAPPER).approve(address(escrow), type(uint256).max);
        escrow.deposit(wShares, borrower);
        EVC.enableCollateral(borrower, address(escrow));
        EVC.enableController(borrower, address(hub));
        vm.warp(block.timestamp + 3601); // keeper silent for > maxPriceAge
        vm.expectRevert();
        hub.borrow(1e6, borrower);
        vm.stopPrank();
    }

    function _push(address asset, uint128 price) internal {
        address[] memory a = new address[](1);
        a[0] = asset;
        uint128[] memory p = new uint128[](1);
        p[0] = price;
        vm.prank(keeper);
        oracle.keeperPushPrices(a, p);
    }
}
