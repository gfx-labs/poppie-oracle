// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {EscrowGuardStorage} from "./EscrowGuardStorage.sol";

/// @title EscrowFreeze
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice Optional capability: block withdrawals and, when `OP_TRANSFER` is hooked,
///         share transfers out of a frozen account and its EVC sub-accounts. Liquidation seizure still passes.
abstract contract EscrowFreeze is EscrowGuardStorage {
    error Frozen(address account);

    event FrozenSet(address indexed account, bool frozen);

    /// @notice Block withdrawals and transfers of an account (and of its EVC sub-accounts), e.g. under a
    ///         court order. Liquidation seizure still passes.
    function freeze(address[] calldata accounts) external onlyRole(DENYLISTER_ROLE) {
        for (uint256 i; i < accounts.length; ++i) {
            frozen[accounts[i]] = true;
            emit FrozenSet(accounts[i], true);
        }
    }

    function unfreeze(address a) external onlyRole(DEFAULT_ADMIN_ROLE) {
        frozen[a] = false;
        emit FrozenSet(a, false);
    }

    function _notFrozen(address a) internal view {
        if (frozen[a]) revert Frozen(a);
        address o = _ownerOf(a);
        if (frozen[o]) revert Frozen(o);
    }
}
