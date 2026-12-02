// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IEVCSubset} from "../../interfaces/IEVCSubset.sol";
import {ISanctionsList} from "../../interfaces/ISanctionsList.sol";

/// @title EscrowGuardStorage
/// @notice All of EscrowGuard's state, roles and shared helpers, in one place so the storage layout is fixed
///         by this file alone. The feature modules (`EscrowWindows`, `EscrowDepositPause`, `EscrowScreening`,
///         `EscrowFreeze`, `EscrowSkimBlock`) add logic only, never storage. New state is appended at the end.
/// @dev Hook calls carry the authenticated caller in the last 20 bytes of calldata; `msg.sender` is the escrow.
abstract contract EscrowGuardStorage {
    struct Window {
        uint40 start;
        uint40 end; // exclusive
    }

    IEVCSubset public immutable evc;
    ISanctionsList public immutable sanctions;
    uint256 public immutable maxWindowLen;
    uint256 public immutable maxPerDay;
    uint256 public immutable maxPauseDuration;

    address public owner;
    address public guardian;
    address public scheduler;
    address public denylister;

    mapping(address => address) public groupOf;
    mapping(address => uint40) public pausedUntil;
    mapping(address => mapping(uint256 => Window[])) internal _windows;
    mapping(address => bool) public denied;
    mapping(address => bool) public frozen;
    /// @dev Escrows whose `skim` is refused outright (Reality: a stock dividend paid to the escrow address
    ///      would otherwise be claimable by anyone through `skim`).
    mapping(address => bool) public skimDisabled;

    error NotEscrow();
    error Unauthorized();
    error ZeroAddress();
    error InvalidConfig();

    event RoleSet(bytes32 indexed role, address indexed account);

    modifier only(address a) {
        if (msg.sender != a) revert Unauthorized();
        _;
    }

    constructor(
        IEVCSubset evc_,
        ISanctionsList sanctions_,
        uint256 maxWindowLen_,
        uint256 maxPerDay_,
        uint256 maxPauseDuration_,
        address owner_
    ) {
        if (address(evc_) == address(0) || address(sanctions_) == address(0) || owner_ == address(0)) {
            revert ZeroAddress();
        }
        if (maxWindowLen_ == 0 || maxWindowLen_ > 1 days || maxPerDay_ == 0 || maxPauseDuration_ > type(uint32).max) {
            revert InvalidConfig();
        }
        evc = evc_;
        sanctions = sanctions_;
        maxWindowLen = maxWindowLen_;
        maxPerDay = maxPerDay_;
        maxPauseDuration = maxPauseDuration_;
    }

    function _ownerOf(address a) internal view returns (address) {
        address o = evc.getAccountOwner(a);
        return o == address(0) ? a : o;
    }

    function _caller() internal pure returns (address c) {
        if (msg.data.length < 24) revert NotEscrow();
        assembly {
            c := shr(96, calldataload(sub(calldatasize(), 20)))
        }
    }

    function _setRole(bytes32 role, address a) internal {
        if (role == "owner") owner = a;
        else if (role == "guardian") guardian = a;
        else if (role == "scheduler") scheduler = a;
        else denylister = a;
        emit RoleSet(role, a);
    }
}
