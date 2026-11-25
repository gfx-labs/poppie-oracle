// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ArbAddresses} from "../script/arbitrum/ArbAddresses.sol";
import {IEVC, IEVault} from "./EulerInterfaces.sol";

/// @notice Arbitrum TEST instance: escrow the wallet's whole balance of the escrow's asset (no wrapping; for
/// tokens that are their own oracle base, e.g. Reality rTokens) for EVC sub-account SUB_ID, then one EVC batch:
/// enable collateral + controller for the sub-account and borrow BORROW_USDC to the wallet.
/// The asset's oracle price must be fresh.
///
/// Env: HUB, ESCROW, BORROW_USDC (6 dp), SUB_ID (default 2)
contract EscrowBorrowArb is Script {
    function run() external {
        IEVault hub = IEVault(vm.envAddress("HUB"));
        IEVault escrow = IEVault(vm.envAddress("ESCROW"));
        uint256 borrowAmt = vm.envUint("BORROW_USDC");
        uint256 subId = vm.envOr("SUB_ID", uint256(2));
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One");
        require(subId > 0 && subId < 256, "SUB_ID");
        IERC20 asset = IERC20(escrow.asset());

        vm.startBroadcast();
        (, address w,) = vm.readCallers();
        address sub = address(uint160(w) ^ uint160(subId));
        uint256 amt = asset.balanceOf(w);
        require(amt > 0, "no asset balance");
        asset.approve(address(escrow), amt);
        escrow.deposit(amt, sub);
        IEVC.BatchItem[] memory b = new IEVC.BatchItem[](3);
        b[0] = IEVC.BatchItem(ArbAddresses.EVC, address(0), 0, abi.encodeCall(IEVC.enableCollateral, (sub, address(escrow))));
        b[1] = IEVC.BatchItem(ArbAddresses.EVC, address(0), 0, abi.encodeCall(IEVC.enableController, (sub, address(hub))));
        b[2] = IEVC.BatchItem(address(hub), sub, 0, abi.encodeCall(IEVault.borrow, (borrowAmt, w)));
        IEVC(ArbAddresses.EVC).batch(b);
        vm.stopBroadcast();

        (uint256 cv, uint256 lv) = hub.accountLiquidity(sub, false);
        (uint256 cvl,) = hub.accountLiquidity(sub, true);
        console.log("sub-account:", sub);
        console.log("asset escrowed:", amt, "escrow shares:", escrow.balanceOf(sub));
        console.log("collateral value at borrow LTV / at liq LTV / liability (USD 18dp):", cv, cvl, lv);
        console.log("debt (USDC 6dp):", hub.debtOf(sub));
    }
}
