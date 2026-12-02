// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {P2Base} from "../lib/P2Base.sol";
import {EscrowSkimBlock} from "../../src/peripheral/capability/escrow/EscrowSkimBlock.sol";
import {EscrowGuardStorage} from "../../src/peripheral/capability/escrow/EscrowGuardStorage.sol";

/// @notice EscrowSkimBlock: `skim` refused per escrow (Reality dividend safety, RE-9); nothing else changes.
contract EscrowGuardSkimBlockTest is P2Base {
    event SkimDisabledSet(address indexed escrow, bool disabled);

    function test_skimDisabled_onlyThatEscrow() public {
        vm.expectEmit(address(g));
        emit SkimDisabledSet(address(e1), true);
        vm.prank(ops);
        g.setSkimDisabled(address(e1), true);
        assertTrue(g.skimDisabled(address(e1)));

        vm.startPrank(user);
        vm.expectRevert(EscrowSkimBlock.SkimDisabled.selector);
        e1.skim(1, user);
        e2.skim(1, user); // same group, not disabled
        e3.skim(1, user);
        vm.stopPrank();
    }

    function test_skimDisabled_leavesOtherOpsOpen() public {
        vm.prank(ops);
        g.setSkimDisabled(address(e1), true);
        vm.startPrank(user);
        e1.deposit(1, user);
        e1.mint(1, user);
        e1.withdraw(1, user, user);
        e1.redeem(1, user, user);
        vm.stopPrank();
    }

    function test_skimDisabled_checkedBeforeOtherInflowChecks() public {
        // An unconfigured escrow normally reverts NotEscrow on skim; the skim block wins first.
        vm.startPrank(ops);
        g.setSkimDisabled(address(e1), true);
        g.setEscrow(address(e1), address(0));
        vm.stopPrank();
        vm.prank(user);
        vm.expectRevert(EscrowSkimBlock.SkimDisabled.selector);
        e1.skim(1, user);
    }

    function test_skimDisabled_reenable() public {
        vm.startPrank(ops);
        g.setSkimDisabled(address(e1), true);
        g.setSkimDisabled(address(e1), false);
        vm.stopPrank();
        vm.prank(user);
        e1.skim(1, user);
    }

    function test_setSkimDisabled_ownerOnly() public {
        address[4] memory notOwner = [guardian, scheduler, denylister, user];
        for (uint256 i; i < notOwner.length; ++i) {
            vm.prank(notOwner[i]);
            vm.expectPartialRevert(IAccessControl.AccessControlUnauthorizedAccount.selector);
            g.setSkimDisabled(address(e1), true);
        }
    }
}
