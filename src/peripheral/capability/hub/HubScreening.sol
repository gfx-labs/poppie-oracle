// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {HubGuardStorage} from "./HubGuardStorage.sol";

/// @title HubScreening
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice Capability: sanctions and denylist screening of direct hub borrows, borrow receivers and lender
///         deposits. Front ends can screen too, but only an on-chain hook reaches direct
///         callers. The denylister role can only add; removal is `DEFAULT_ADMIN_ROLE`.
abstract contract HubScreening is HubGuardStorage {
    error Blocked(address account);

    event Denied(address indexed account);
    event Undenied(address indexed account);

    function deny(address[] calldata accounts) external onlyRole(DENYLISTER_ROLE) {
        for (uint256 i; i < accounts.length; ++i) {
            denied[accounts[i]] = true;
            emit Denied(accounts[i]);
        }
    }

    function removeDenied(address a) external onlyRole(DEFAULT_ADMIN_ROLE) {
        denied[a] = false;
        emit Undenied(a);
    }

    function isBlocked(address a) public view returns (bool) {
        return denied[a] || sanctions.isSanctioned(a);
    }

    function _screenInflow(address receiver) internal view {
        if (!cfg[msg.sender].configured) revert NotHub();
        _screen(_ownerOf(_msgSender()));
        _screen(receiver);
    }

    function _screen(address a) internal view {
        if (isBlocked(a)) revert Blocked(a);
    }
}
