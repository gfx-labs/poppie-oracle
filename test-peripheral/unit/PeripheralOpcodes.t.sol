// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Opcodes} from "../lib/Opcodes.sol";
import {MockEVC, MockSanctions, MockFactory} from "../lib/Mocks.sol";
import {HubGuard} from "../../src/peripheral/capability/HubGuard.sol";
import {EscrowGuard} from "../../src/peripheral/capability/EscrowGuard.sol";

/// @dev No custody, no upgrades: deployed runtime code has no DELEGATECALL/CALLCODE/SELFDESTRUCT/CREATE*,
///      and holds no ETH.
contract PeripheralOpcodesTest is Test {
    address internal safe = makeAddr("safe");

    function _p1() internal returns (address) {
        return address(new HubGuard(address(new MockEVC()), address(new MockFactory()), address(new MockSanctions()), 100, 1 days, safe));
    }

    function _p2() internal returns (address) {
        return address(
            new EscrowGuard(address(new MockEVC()), address(new MockFactory()), address(new MockSanctions()), 1 hours, 3, 1 days, safe)
        );
    }

    function _assertClean(address c) internal {
        assertGt(c.code.length, 0);
        (bool found, uint256 pos, uint8 op) = Opcodes.findForbidden(c.code);
        if (found) emit log_named_uint(string.concat("forbidden opcode at ", vm.toString(pos)), op);
        assertFalse(found, "forbidden opcode");
        assertEq(c.balance, 0);
    }

    function test_P1_clean() public {
        _assertClean(_p1());
    }

    function test_P2_clean() public {
        _assertClean(_p2());
    }
}
