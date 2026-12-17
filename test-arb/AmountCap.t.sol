// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {AmountCap} from "../script-lending/EulerInterfaces.sol";

/// @notice AmountCap.encodeAmount gives the raw caps instance C was deployed with (no RPC).
contract AmountCapTest is Test {
    function test_hubCaps() public pure {
        assertEq(AmountCap.encodeAmount(1000e6), AmountCap.encode(100, 9)); // supply 1,000 USDC
        assertEq(AmountCap.encodeAmount(500e6), AmountCap.encode(500, 8)); // borrow 500 USDC
    }

    function test_escrowCap10Tokens() public pure {
        uint16[3] memory decs = [uint16(6), 8, 18];
        for (uint256 i; i < decs.length; ++i) {
            assertEq(AmountCap.encodeAmount(10 * 10 ** decs[i]), AmountCap.encode(100, decs[i] + 1));
        }
    }

    function test_roundTrip() public pure {
        uint256[5] memory amts = [uint256(1), 123e6, 1e30, 1023e20, 100];
        for (uint256 i; i < amts.length; ++i) {
            assertEq(AmountCap.decode(AmountCap.encodeAmount(amts[i])), amts[i]);
        }
    }
}
