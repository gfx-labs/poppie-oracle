// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {ISanctionsList} from "../../interfaces/ISanctionsList.sol";
import {GuardAccessControl} from "../euler/GuardAccessControl.sol";

/// @title EscrowGuardStorage
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice All of EscrowGuard's state and shared helpers, in one place so the storage layout is fixed by this
///         file (and the access-control bases) alone. The feature modules (`EscrowWindows`, `EscrowDepositPause`,
///         `EscrowScreening`, `EscrowFreeze`, `EscrowSkimBlock`) add logic only, never storage.
/// @dev On hook calls `msg.sender` is the escrow and `_msgSender()` is the account the escrow appended.
abstract contract EscrowGuardStorage is GuardAccessControl {
    /// @notice Can add issuer maintenance windows (bounded; clearing is `DEFAULT_ADMIN_ROLE`).
    bytes32 public constant SCHEDULER_ROLE = keccak256("SCHEDULER_ROLE");

    struct Window {
        uint40 start;
        uint40 end; // exclusive
    }

    /// @notice Sanctions oracle (Chainalysis interface).
    ISanctionsList public immutable sanctions;
    /// @notice Longest maintenance window (<= 1 day).
    uint256 public immutable maxWindowLen;
    /// @notice Most windows per group per UTC day.
    uint256 public immutable maxPerDay;
    /// @notice Upper bound on a single guardian deposit pause.
    uint256 public immutable maxPauseDuration;

    mapping(address => address) public groupOf;
    mapping(address => uint40) public pausedUntil;
    mapping(address => mapping(uint256 => Window[])) internal _windows;
    mapping(address => bool) public denied;
    mapping(address => bool) public frozen;
    /// @dev Escrows whose `skim` is refused outright (a token paid to the escrow address, e.g. a stock dividend,
    ///      would otherwise be claimable by anyone through `skim`).
    mapping(address => bool) public skimDisabled;

    error NotEscrow();
    error InvalidConfig();

    /// @param evc_ The address of the EVC.
    /// @param eVaultFactory_ The address of the EVault factory whose vaults may use this hook target.
    /// @param sanctions_ The sanctions oracle.
    /// @param maxWindowLen_ Longest maintenance window (seconds, <= 1 day).
    /// @param maxPerDay_ Most windows per group per UTC day.
    /// @param maxPauseDuration_ Upper bound on a single guardian deposit pause (seconds).
    /// @param admin The address to be granted the DEFAULT_ADMIN_ROLE.
    constructor(
        address evc_,
        address eVaultFactory_,
        address sanctions_,
        uint256 maxWindowLen_,
        uint256 maxPerDay_,
        uint256 maxPauseDuration_,
        address admin
    ) GuardAccessControl(evc_, eVaultFactory_, admin) {
        if (sanctions_ == address(0)) revert ZeroAddress();
        if (maxWindowLen_ == 0 || maxWindowLen_ > 1 days || maxPerDay_ == 0 || maxPauseDuration_ > type(uint32).max) {
            revert InvalidConfig();
        }
        sanctions = ISanctionsList(sanctions_);
        maxWindowLen = maxWindowLen_;
        maxPerDay = maxPerDay_;
        maxPauseDuration = maxPauseDuration_;
    }

    /// @dev EVC owner of the account's 19-byte prefix, or the account itself if unregistered.
    function _ownerOf(address a) internal view returns (address) {
        address o = evc.getAccountOwner(a);
        return o == address(0) ? a : o;
    }
}
