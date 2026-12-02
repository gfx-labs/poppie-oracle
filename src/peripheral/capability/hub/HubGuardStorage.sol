// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {ISanctionsList} from "../../interfaces/ISanctionsList.sol";
import {GuardAccessControl} from "../euler/GuardAccessControl.sol";

/// @title HubGuardStorage
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice All of HubGuard's state and shared helpers, in one place so the storage layout is fixed by this file
///         (and the access-control bases) alone. The feature modules (`HubBorrowLimit`, `HubOriginationFee`,
///         `HubScreening`, `HubGuardianPause`, `HubDebtCap`) add logic only, never storage.
/// @dev On hook calls `msg.sender` is the hub and `_msgSender()` is the account the hub appended to calldata.
abstract contract HubGuardStorage is GuardAccessControl {
    uint8 public constant FLASH_OFF = 0;
    uint8 public constant FLASH_ON = 1;

    struct Cfg {
        bool configured;
        uint8 flashMode;
        uint16 feeBps;
        uint32 window;
        uint40 pausedUntil;
        uint40 windowStart;
        uint128 limit;
        address feeReceiver;
        uint256 used;
    }

    /// @dev Per-batch state in plain storage, cleared at the status check (no transient storage).
    struct Batch {
        bool borrowed;
        uint256 before;
        uint256 owed;
        uint256 paid;
    }

    /// @notice Sanctions oracle (Chainalysis interface).
    ISanctionsList public immutable sanctions;
    /// @notice Upper bound on any hub's origination fee, in bps.
    uint256 public immutable MAX_FEE_BPS;
    /// @notice Upper bound on a single guardian pause.
    uint256 public immutable maxPauseDuration;

    mapping(address => bool) public denied;
    mapping(address => Cfg) public cfg;
    mapping(address => Batch) public batch;
    /// @dev Optional per-account debt cap; 0 = off. Accounts that borrowed in the batch are checked at the
    ///      status check.
    mapping(address => uint256) public debtCap;
    mapping(address => address[]) internal _batchAccounts;

    error NotHub();
    error InvalidConfig();

    /// @param evc_ The address of the EVC.
    /// @param eVaultFactory_ The address of the EVault factory whose vaults may use this hook target.
    /// @param sanctions_ The sanctions oracle.
    /// @param maxFeeBps_ Upper bound on any hub's origination fee (bps, <= 10_000).
    /// @param maxPauseDuration_ Upper bound on a single guardian pause (seconds).
    /// @param admin The address to be granted the DEFAULT_ADMIN_ROLE.
    constructor(
        address evc_,
        address eVaultFactory_,
        address sanctions_,
        uint256 maxFeeBps_,
        uint256 maxPauseDuration_,
        address admin
    ) GuardAccessControl(evc_, eVaultFactory_, admin) {
        if (sanctions_ == address(0)) revert ZeroAddress();
        if (maxFeeBps_ > 10_000 || maxPauseDuration_ > type(uint32).max) revert InvalidConfig();
        sanctions = ISanctionsList(sanctions_);
        MAX_FEE_BPS = maxFeeBps_;
        maxPauseDuration = maxPauseDuration_;
    }

    /// @dev EVC owner of the account's 19-byte prefix, or the account itself if unregistered.
    function _ownerOf(address a) internal view returns (address) {
        address o = evc.getAccountOwner(a);
        return o == address(0) ? a : o;
    }
}
