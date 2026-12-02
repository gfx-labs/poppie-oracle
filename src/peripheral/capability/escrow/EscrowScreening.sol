// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {EscrowGuardStorage} from "./EscrowGuardStorage.sol";

/// @title EscrowScreening
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice Capability: sanctions and denylist screening of direct collateral deposits. Redundant for
///         collateral tokens that screen transfers themselves. The denylister role can only add; removal is
///         `DEFAULT_ADMIN_ROLE`.
abstract contract EscrowScreening is EscrowGuardStorage {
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

    function _screen(address a) internal view {
        if (isBlocked(a)) revert Blocked(a);
    }
}
