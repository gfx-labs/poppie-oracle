// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {IEVaultHook} from "../../interfaces/IEVaultHook.sol";
import {HubGuardStorage} from "./HubGuardStorage.sol";

/// @title HubBorrowLimit
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice Capability: net new borrowing per hub per fixed window. No stock Euler contract
///         rate-limits borrows; caps bound the stock, not the flow.
abstract contract HubBorrowLimit is HubGuardStorage {
    error LimitExceeded();

    event BorrowsCounted(address indexed hub, uint256 net, uint256 used);

    /// @dev Called on each borrow; snapshots `totalBorrows` before the batch's first borrow.
    function _startBatch() internal returns (Batch storage b) {
        b = batch[msg.sender];
        if (!b.borrowed) {
            b.borrowed = true;
            b.before = IEVaultHook(msg.sender).totalBorrows();
        }
    }

    /// @dev Called at the status check of a batch that borrowed. Repays in the same batch net off.
    ///      Returns the new window total; the caller commits it once every check has passed.
    function _countBorrows(Cfg storage c, Batch storage b) internal returns (uint256 net, uint256 used) {
        uint256 tb = IEVaultHook(msg.sender).totalBorrows();
        net = tb > b.before ? tb - b.before : 0;
        if (block.timestamp >= uint256(c.windowStart) + c.window) {
            c.windowStart = uint40(block.timestamp);
            c.used = 0;
        }
        used = c.used + net;
        if (used > c.limit) revert LimitExceeded();
    }
}
