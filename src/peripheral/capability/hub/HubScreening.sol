// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {HubGuardStorage} from "./HubGuardStorage.sol";

/// @title HubScreening
/// @notice Capability: sanctions and denylist screening of direct hub borrows, borrow receivers and lender
///         deposits (G7). Poppie's app and SDK screen too, but only an on-chain hook reaches callers who
///         skip them. The denylist key can only add; removal is `MS_OPS`.
abstract contract HubScreening is HubGuardStorage {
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

    function _screenInflow(address receiver) internal view {
        if (!cfg[msg.sender].configured) revert NotHub();
        _screen(_ownerOf(_caller()));
        _screen(receiver);
    }

    function _screen(address a) internal view {
        if (isBlocked(a)) revert Blocked(a);
    }
}
