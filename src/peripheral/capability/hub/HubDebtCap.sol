// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {IEVaultHook} from "../../interfaces/IEVaultHook.sol";
import {HubGuardStorage} from "./HubGuardStorage.sol";

/// @title HubDebtCap
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice Optional capability: a debt cap per borrowing account (sub-account, via `debtOf`), checked at
///         the status check for accounts that borrowed in the batch. Easy to dodge across addresses.
abstract contract HubDebtCap is HubGuardStorage {
    error DebtCapExceeded(address account);

    event DebtCapSet(address indexed hub, uint256 cap);

    function setDebtCap(address hub, uint256 cap) external onlyRole(DEFAULT_ADMIN_ROLE) {
        debtCap[hub] = cap;
        emit DebtCapSet(hub, cap);
    }

    function _trackAccount(address account) internal {
        if (debtCap[msg.sender] != 0) _batchAccounts[msg.sender].push(account);
    }

    function _checkDebtCaps() internal {
        address[] storage accts = _batchAccounts[msg.sender];
        uint256 cap = debtCap[msg.sender];
        for (uint256 i; i < accts.length; ++i) {
            if (cap != 0 && IEVaultHook(msg.sender).debtOf(accts[i]) > cap) revert DebtCapExceeded(accts[i]);
        }
        delete _batchAccounts[msg.sender];
    }
}
