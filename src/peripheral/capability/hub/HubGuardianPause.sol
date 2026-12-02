// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {HubGuardStorage} from "./HubGuardStorage.sol";

/// @title HubGuardianPause
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice Renewable, extend-only pause of a hub's borrows and flash loans, plus the flash-loan switch.
///         Not a capability on its own: Euler's `HookTargetGuardian` gives fixed-time pauses and the
///         governor's emergency role can cut caps. It lives here because EVK allows one hook target per
///         vault, so a hub that uses HubGuard cannot also use `HookTargetGuardian`.
abstract contract HubGuardianPause is HubGuardStorage {
    error Paused();
    error FlashDisabled();

    event HubPaused(address indexed hub, uint40 until);
    event HubUnpaused(address indexed hub);

    /// @notice Pause borrows and flash loans; can only extend an existing pause.
    function pause(address hub, uint256 duration) external onlyRole(GUARDIAN_ROLE) {
        if (duration > maxPauseDuration) revert InvalidConfig();
        // forge-lint: disable-next-line(unsafe-typecast) duration <= type(uint32).max (constructor): fits uint40
        uint40 until = uint40(block.timestamp + duration);
        Cfg storage c = cfg[hub];
        if (until > c.pausedUntil) {
            c.pausedUntil = until;
            emit HubPaused(hub, until);
        }
    }

    function unpause(address hub) external onlyRole(DEFAULT_ADMIN_ROLE) {
        cfg[hub].pausedUntil = 0;
        emit HubUnpaused(hub);
    }

    /// @dev The hub must be configured and not paused.
    function _active() internal view returns (Cfg storage c) {
        c = cfg[msg.sender];
        if (!c.configured) revert NotHub();
        if (block.timestamp < c.pausedUntil) revert Paused();
    }
}
