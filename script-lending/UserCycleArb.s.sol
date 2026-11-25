// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ArbAddresses} from "../script/arbitrum/ArbAddresses.sol";
import {IEVC, IEVault} from "./EulerInterfaces.sol";

interface IWrapperDeposit {
    function deposit(uint256 assets, address receiver) external returns (uint256);
    function asset() external view returns (address);
}

/// @notice Arbitrum TEST instance, user side, from ONE wallet (the broadcaster, EVC account 0):
///   1. lend LEND_USDC into the hub (as account 0)
///   2. wrap the wallet's whole xStock token balance into the V2 wrapper
///   3. deposit the wrapper shares into the escrow for EVC sub-account SUB_ID (default 1)
///   4. one EVC batch: enable escrow as collateral + hub as controller for the sub-account,
///      borrow BORROW_USDC to the wallet
/// Ends with an active borrow. The oracle price must be fresh (< maxPriceAge) when this runs.
///
/// Env: HUB, ESCROW, LEND_USDC (6 dp, default 5e6), BORROW_USDC (6 dp, default 4.5e6), SUB_ID (default 1)
///   FOUNDRY_PROFILE=arb-lending forge script script-lending/UserCycleArb.s.sol --rpc-url .. --private-key .. [--broadcast]
contract UserCycleArb is Script {
    function run() external {
        IEVault hub = IEVault(vm.envAddress("HUB"));
        IEVault escrow = IEVault(vm.envAddress("ESCROW"));
        uint256 lend = vm.envOr("LEND_USDC", uint256(5e6));
        uint256 borrowAmt = vm.envOr("BORROW_USDC", uint256(4.5e6));
        uint256 subId = vm.envOr("SUB_ID", uint256(1));
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One");
        require(subId > 0 && subId < 256, "SUB_ID");
        require(hub.asset() == ArbAddresses.USDC, "hub asset");
        address wrapper = escrow.asset();
        IERC20 token = IERC20(IWrapperDeposit(wrapper).asset());

        vm.startBroadcast();
        (, address w,) = vm.readCallers();
        address sub = address(uint160(w) ^ uint160(subId));

        // 1. lend
        IERC20(ArbAddresses.USDC).approve(address(hub), lend);
        hub.deposit(lend, w);

        // 2. wrap
        uint256 tok = token.balanceOf(w);
        require(tok > 0, "no xStock token balance");
        token.approve(wrapper, tok);
        uint256 shares = IWrapperDeposit(wrapper).deposit(tok, w);

        // 3. escrow for the sub-account
        IERC20(wrapper).approve(address(escrow), shares);
        escrow.deposit(shares, sub);

        // 4. enable + borrow
        IEVC.BatchItem[] memory b = new IEVC.BatchItem[](3);
        b[0] = IEVC.BatchItem(ArbAddresses.EVC, address(0), 0, abi.encodeCall(IEVC.enableCollateral, (sub, address(escrow))));
        b[1] = IEVC.BatchItem(ArbAddresses.EVC, address(0), 0, abi.encodeCall(IEVC.enableController, (sub, address(hub))));
        b[2] = IEVC.BatchItem(address(hub), sub, 0, abi.encodeCall(IEVault.borrow, (borrowAmt, w)));
        IEVC(ArbAddresses.EVC).batch(b);
        vm.stopBroadcast();

        (uint256 cv, uint256 lv) = hub.accountLiquidity(sub, false);
        console.log("wallet:     ", w);
        console.log("sub-account:", sub);
        console.log("token wrapped:", tok, "wrapper shares escrowed:", shares);
        console.log("borrow-LTV collateral value / liability (USD 18dp):", cv, lv);
        console.log("sub-account debt (USDC 6dp):", hub.debtOf(sub));
    }
}
