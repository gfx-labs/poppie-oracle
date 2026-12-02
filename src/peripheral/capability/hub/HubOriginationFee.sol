// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {HubGuardStorage} from "./HubGuardStorage.sol";

/// @title HubOriginationFee
/// @notice Capability: every borrow in a batch must be matched by a fee borrow to the hub's fee receiver
///         (G9). EVK has no origination fee; without this, the fee is charged only through Poppie's SDK.
abstract contract HubOriginationFee is HubGuardStorage {
    error FeeShort();

    /// @dev Owed is rounded up per borrow; any borrow to the fee receiver counts as paid.
    function _accrueFee(Cfg storage c, Batch storage b, uint256 amount, address receiver) internal {
        if (c.feeBps != 0) {
            if (receiver == c.feeReceiver) b.paid += amount;
            else b.owed += (amount * c.feeBps + 9_999) / 10_000;
        }
    }

    function _checkFee(Batch storage b) internal view {
        if (b.paid < b.owed) revert FeeShort();
    }
}
