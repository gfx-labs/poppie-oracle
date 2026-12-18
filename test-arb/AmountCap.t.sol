// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {AmountCap} from "../script-lending/EulerInterfaces.sol";

/// @notice AmountCap encodes instance C's manifest caps exactly, and its raw boundaries (no RPC).
contract AmountCapTest is Test {
    function test_manifestCaps() public view {
        string memory j = vm.readFile("deployments/arbitrum-c.json");
        uint256 supply = vm.parseJsonUint(j, ".hubs[0].supplyCapUsdc") * 1e6;
        uint256 borrow = vm.parseJsonUint(j, ".hubs[0].borrowCapUsdc") * 1e6;
        uint256 escrow = vm.parseJsonUint(j, ".hubs[0].escrowCapTokens");
        assertEq(AmountCap.decode(AmountCap.encodeAmount(supply)), supply);
        assertEq(AmountCap.decode(AmountCap.encodeAmount(borrow)), borrow);
        uint16[3] memory decs = [uint16(6), 8, 18];
        for (uint256 i; i < decs.length; ++i) {
            assertEq(AmountCap.decode(AmountCap.encodeAmount(escrow * 10 ** decs[i])), escrow * 10 ** decs[i]);
        }
    }

    function test_rawBoundaries() public pure {
        assertEq(AmountCap.decode(0), type(uint256).max, "raw 0 is unlimited");
        assertEq(AmountCap.decode(1), 0, "raw 1 is closed");
    }

    function test_roundTrip() public pure {
        uint256[5] memory amts = [uint256(1), 123e6, 1e30, 1023e20, 100];
        for (uint256 i; i < amts.length; ++i) {
            assertEq(AmountCap.decode(AmountCap.encodeAmount(amts[i])), amts[i]);
        }
    }
}
