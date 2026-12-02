// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {EscrowGuardStorage} from "./EscrowGuardStorage.sol";

/// @title EscrowDepositPause
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice Renewable, extend-only pause of collateral inflows to one escrow. Not a capability on its
///         own: the emergency key can set the escrow's supply cap to current supply. It lives here because EVK
///         allows one hook target per vault.
abstract contract EscrowDepositPause is EscrowGuardStorage {
    error Paused();

    event DepositsPaused(address indexed escrow, uint40 until);
    event DepositsUnpaused(address indexed escrow);

    function pauseDeposits(address escrow, uint256 duration) external onlyRole(GUARDIAN_ROLE) {
        if (duration > maxPauseDuration) revert InvalidConfig();
        // forge-lint: disable-next-line(unsafe-typecast) duration <= type(uint32).max (constructor): fits uint40
        uint40 until = uint40(block.timestamp + duration);
        if (until > pausedUntil[escrow]) {
            pausedUntil[escrow] = until;
            emit DepositsPaused(escrow, until);
        }
    }

    function unpause(address escrow) external onlyRole(DEFAULT_ADMIN_ROLE) {
        pausedUntil[escrow] = 0;
        emit DepositsUnpaused(escrow);
    }
}
