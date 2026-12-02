// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {EscrowGuardStorage} from "./EscrowGuardStorage.sol";

/// @title EscrowScreening
/// @notice Capability: sanctions and denylist screening of direct collateral deposits (G7). Mostly redundant
///         for xStocks, whose token already screens. The denylist key can only add; removal is `MS_OPS`.
abstract contract EscrowScreening is EscrowGuardStorage {
    error Blocked(address account);

    event Denied(address indexed account);
    event Undenied(address indexed account);

    function deny(address[] calldata accounts) external only(denylister) {
        for (uint256 i; i < accounts.length; ++i) {
            denied[accounts[i]] = true;
            emit Denied(accounts[i]);
        }
    }

    function removeDenied(address a) external only(owner) {
        denied[a] = false;
        emit Undenied(a);
    }

    function isBlocked(address a) public view returns (bool) {
        return denied[a] || sanctions.isSanctioned(a);
    }

    function _screen(address a) internal view {
        if (isBlocked(a)) revert Blocked(a);
    }
}
