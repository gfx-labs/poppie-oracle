// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IEVCSubset} from "../../interfaces/IEVCSubset.sol";
import {ISanctionsList} from "../../interfaces/ISanctionsList.sol";

/// @title HubGuardStorage
/// @notice All of HubGuard's state, roles and shared helpers, in one place so the storage layout is fixed
///         by this file alone. The feature modules (`HubBorrowLimit`, `HubOriginationFee`, `HubScreening`,
///         `HubGuardianPause`, `HubDebtCap`) add logic only, never storage.
/// @dev Hook calls carry the authenticated caller in the last 20 bytes of calldata; `msg.sender` is the hub.
abstract contract HubGuardStorage {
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

    /// @dev Per-batch state in plain storage, cleared at the status check (shanghai: no TSTORE).
    struct Batch {
        bool borrowed;
        uint256 before;
        uint256 owed;
        uint256 paid;
    }

    IEVCSubset public immutable evc;
    ISanctionsList public immutable sanctions;
    uint256 public immutable MAX_FEE_BPS;
    uint256 public immutable maxPauseDuration;

    address public owner;
    address public guardian;
    address public denylister;

    mapping(address => bool) public denied;
    mapping(address => Cfg) public cfg;
    mapping(address => Batch) public batch;
    /// @dev Optional per-account debt cap (A19); 0 = off. Accounts that borrowed in the batch are
    ///      checked at the status check.
    mapping(address => uint256) public debtCap;
    mapping(address => address[]) internal _batchAccounts;

    error NotHub();
    error Unauthorized();
    error ZeroAddress();
    error InvalidConfig();

    event RoleSet(bytes32 indexed role, address indexed account);

    modifier only(address a) {
        if (msg.sender != a) revert Unauthorized();
        _;
    }

    constructor(IEVCSubset evc_, ISanctionsList sanctions_, uint256 maxFeeBps_, uint256 maxPauseDuration_, address owner_) {
        if (address(evc_) == address(0) || address(sanctions_) == address(0) || owner_ == address(0)) {
            revert ZeroAddress();
        }
        if (maxFeeBps_ > 10_000 || maxPauseDuration_ > type(uint32).max) revert InvalidConfig();
        evc = evc_;
        sanctions = sanctions_;
        MAX_FEE_BPS = maxFeeBps_;
        maxPauseDuration = maxPauseDuration_;
    }

    /// @dev EVC owner of the account's 19-byte prefix, or the account itself if unregistered (A21).
    function _ownerOf(address a) internal view returns (address) {
        address o = evc.getAccountOwner(a);
        return o == address(0) ? a : o;
    }

    function _caller() internal pure returns (address c) {
        if (msg.data.length < 24) revert NotHub();
        assembly {
            c := shr(96, calldataload(sub(calldatasize(), 20)))
        }
    }

    function _setRole(bytes32 role, address a) internal {
        if (role == "owner") owner = a;
        else if (role == "guardian") guardian = a;
        else denylister = a;
        emit RoleSet(role, a);
    }
}
