// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {Context} from "@openzeppelin/contracts/utils/Context.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {EVCUtil} from "./EVCUtil.sol";
import {BaseHookTarget} from "./BaseHookTarget.sol";

/// @title GuardAccessControl
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice Role-based access control for EVK hook targets, following evk-periphery's `SelectorAccessControl` and
///         `HookTargetAccessControl`: OpenZeppelin role-based access control, EVC-aware callers, and role
///         administration only by an EVC account owner (no sub-accounts, operators or calls during checks).
/// @dev Uses `AccessControl`, not `AccessControlEnumerable`: OpenZeppelin 5.6's `EnumerableSet` needs `mcopy`
///      (cancun), and this repo builds for shanghai. Under evk-periphery's cancun build, swap the base for
///      `AccessControlEnumerable` (no other change).
/// @dev `_msgSender` is the vault-authenticated account for calls from factory vaults (hooks), else the
///      EVC-authenticated account (admin calls, directly or through an EVC batch).
abstract contract GuardAccessControl is BaseHookTarget, EVCUtil, AccessControl {
    /// @notice Can pause (extend-only, bounded).
    bytes32 public constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");
    /// @notice Can add accounts to the denylist (removal is `DEFAULT_ADMIN_ROLE`).
    bytes32 public constant DENYLISTER_ROLE = keccak256("DENYLISTER_ROLE");

    error ZeroAddress();

    /// @param evc_ The address of the EVC.
    /// @param eVaultFactory_ The address of the EVault factory whose vaults may use this hook target.
    /// @param admin The address to be granted the DEFAULT_ADMIN_ROLE.
    constructor(address evc_, address eVaultFactory_, address admin) BaseHookTarget(eVaultFactory_) EVCUtil(evc_) {
        if (eVaultFactory_ == address(0) || admin == address(0)) revert ZeroAddress();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    /// @dev Grants `role` to `account`.
    function grantRole(bytes32 role, address account) public virtual override onlyEVCAccountOwner {
        super.grantRole(role, account);
    }

    /// @dev Revokes `role` from `account`.
    function revokeRole(bytes32 role, address account) public virtual override onlyEVCAccountOwner {
        super.revokeRole(role, account);
    }

    /// @dev Revokes `role` from the calling account.
    function renounceRole(bytes32 role, address callerConfirmation) public virtual override onlyEVCAccountOwner {
        super.renounceRole(role, callerConfirmation);
    }

    /// @notice Retrieves the message sender: the account appended by a factory vault (hook calls), else the
    ///         account authenticated by the EVC, else `msg.sender`.
    function _msgSender() internal view virtual override(BaseHookTarget, EVCUtil, Context) returns (address) {
        address msgSender = BaseHookTarget._msgSender();
        return msg.sender == msgSender ? EVCUtil._msgSender() : msgSender;
    }
}
