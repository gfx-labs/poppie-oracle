// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {EscrowGuardStorage} from "./EscrowGuardStorage.sol";

/// @title EscrowWindows
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice Capability (marginal): issuer maintenance windows enforced on-chain per group of escrows,
///         for windows the issuer itself does not pause on-chain. The scheduler role can only add bounded
///         windows; `DEFAULT_ADMIN_ROLE` maps escrows to groups and clears windows.
abstract contract EscrowWindows is EscrowGuardStorage {
    error InWindow();
    error InvalidWindow();
    error TooManyWindows();

    event EscrowSet(address indexed escrow, address indexed group);
    event WindowAdded(address indexed group, uint256 indexed day, uint40 start, uint40 end);
    event WindowsCleared(address indexed group, uint256 indexed day);

    /// @notice Map an escrow to an issuer group; `group == 0` unconfigures it.
    function setEscrow(address escrow, address group) external onlyRole(DEFAULT_ADMIN_ROLE) {
        groupOf[escrow] = group;
        emit EscrowSet(escrow, group);
    }

    function clearWindows(address group, uint256 day) external onlyRole(DEFAULT_ADMIN_ROLE) {
        delete _windows[group][day];
        emit WindowsCleared(group, day);
    }

    /// @notice Add a future window `[start, end)` within one UTC day, at most `maxWindowLen` long.
    function addWindow(address group, uint40 start, uint40 end) external onlyRole(SCHEDULER_ROLE) {
        if (group == address(0) || start < block.timestamp || end <= start || end - start > maxWindowLen) {
            revert InvalidWindow();
        }
        uint256 day = start / 1 days;
        if ((end - 1) / 1 days != day) revert InvalidWindow(); // no midnight crossing
        Window[] storage w = _windows[group][day];
        if (w.length >= maxPerDay) revert TooManyWindows();
        w.push(Window(start, end));
        emit WindowAdded(group, day, start, end);
    }

    function windowsOf(address group, uint256 day) external view returns (Window[] memory) {
        return _windows[group][day];
    }

    function inWindow(address group) public view returns (bool) {
        Window[] storage w = _windows[group][block.timestamp / 1 days];
        for (uint256 i; i < w.length; ++i) {
            if (block.timestamp >= w[i].start && block.timestamp < w[i].end) return true;
        }
        return false;
    }

    /// @dev Unconfigured escrows never block exits.
    function _outflow() internal view {
        address group = groupOf[msg.sender];
        if (group != address(0) && inWindow(group)) revert InWindow();
    }
}
