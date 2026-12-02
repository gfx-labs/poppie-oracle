// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {EthereumVaultConnector} from "ethereum-vault-connector/EthereumVaultConnector.sol";
import {MockFactory, MockSanctions} from "../lib/Mocks.sol";
import {HubGuard} from "../../src/peripheral/capability/HubGuard.sol";
import {EscrowGuard} from "../../src/peripheral/capability/EscrowGuard.sol";
import {EVCUtil} from "../../src/peripheral/capability/euler/EVCUtil.sol";
import {GuardAccessControl} from "../../src/peripheral/capability/euler/GuardAccessControl.sol";

/// @notice Euler-convention access control on the capability guards, against a real EVC: role admin only by an
///         EVC account owner (directly or through the EVC, never via a sub-account), role holders recognised
///         through EVC calls, and the constructor's zero checks.
contract GuardAccessControlEVCTest is Test {
    EthereumVaultConnector internal evc;
    MockFactory internal factory;
    MockSanctions internal sanc;
    HubGuard internal p1;
    EscrowGuard internal p2;

    address internal admin = makeAddr("admin");
    address internal guardian = makeAddr("guardian");
    address internal hub = makeAddr("hub");

    function setUp() public {
        evc = new EthereumVaultConnector();
        factory = new MockFactory();
        sanc = new MockSanctions();
        p1 = new HubGuard(address(evc), address(factory), address(sanc), 100, 7 days, admin);
        p2 = new EscrowGuard(address(evc), address(factory), address(sanc), 1 hours, 3, 7 days, admin);
    }

    function test_adminCanGrantDirectly() public {
        bytes32 r = p1.GUARDIAN_ROLE();
        vm.prank(admin);
        p1.grantRole(r, guardian);
        assertTrue(p1.hasRole(r, guardian));
        assertEq(p1.EVC(), address(evc));
        assertEq(address(p1.eVaultFactory()), address(factory));
    }

    function test_adminCanGrantThroughEVC() public {
        bytes32 r = p2.SCHEDULER_ROLE();
        vm.prank(admin);
        evc.call(address(p2), admin, 0, abi.encodeCall(IAccessControl.grantRole, (r, guardian)));
        assertTrue(p2.hasRole(r, guardian));
    }

    function test_subAccountCannotAdministerRoles() public {
        address sub = address(uint160(admin) ^ 1);
        bytes32 r = p1.GUARDIAN_ROLE();
        vm.prank(admin);
        vm.expectRevert(EVCUtil.NotAuthorized.selector);
        evc.call(address(p1), sub, 0, abi.encodeCall(IAccessControl.grantRole, (r, guardian)));
        assertFalse(p1.hasRole(r, guardian));
    }

    function test_roleHolderRecognisedThroughEVC() public {
        bytes32 r = p1.GUARDIAN_ROLE();
        vm.prank(admin);
        p1.grantRole(r, guardian);
        vm.prank(admin);
        p1.setHub(hub, 1e6, 1 hours, 0, address(0), 1);
        vm.prank(guardian);
        evc.call(address(p1), guardian, 0, abi.encodeCall(p1.pause, (hub, 1 hours)));
        (,,,, uint40 pausedUntil,,,,) = p1.cfg(hub);
        assertEq(pausedUntil, block.timestamp + 1 hours);
    }

    function test_nonHolderRejectedThroughEVC() public {
        vm.prank(guardian);
        vm.expectPartialRevert(IAccessControl.AccessControlUnauthorizedAccount.selector);
        evc.call(address(p1), guardian, 0, abi.encodeCall(p1.pause, (hub, 1 hours)));
    }

    function test_constructorZeroChecks() public {
        vm.expectRevert(EVCUtil.EVC_InvalidAddress.selector);
        new HubGuard(address(0), address(factory), address(sanc), 100, 7 days, admin);
        vm.expectRevert(GuardAccessControl.ZeroAddress.selector);
        new HubGuard(address(evc), address(0), address(sanc), 100, 7 days, admin);
        vm.expectRevert(GuardAccessControl.ZeroAddress.selector);
        new HubGuard(address(evc), address(factory), address(sanc), 100, 7 days, address(0));
        vm.expectRevert(GuardAccessControl.ZeroAddress.selector);
        new EscrowGuard(address(evc), address(factory), address(0), 1 hours, 3, 7 days, admin);
    }
}
