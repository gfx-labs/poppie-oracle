// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {EscrowGuardStorage} from "./EscrowGuardStorage.sol";

/// @title EscrowSkimBlock
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice Refuse `skim` on chosen escrows. EVK's `skim` hands any tokens held above the escrow's tracked cash
///         to whoever calls it first. For example, a stock dividend paid in the collateral token to the escrow
///         address raises the balance above cash, and anyone could skim it into escrow shares. The tokens stay
///         in the escrow; nothing here returns them.
/// @dev Not a capability on its own: without this hook, `setHookConfig(address(0), OP_SKIM)` disables
///      `skim` with stock EVK (a hooked op with a zero target reverts `E_OperationDisabled`). EVK allows one hook
///      target per vault, so once EscrowGuard holds the slot, this module keeps that option available.
abstract contract EscrowSkimBlock is EscrowGuardStorage {
    error SkimDisabled();

    event SkimDisabledSet(address indexed escrow, bool disabled);

    /// @notice Set at listing for collateral whose issuer may pay tokens to the escrow address.
    function setSkimDisabled(address escrow, bool disabled) external onlyRole(DEFAULT_ADMIN_ROLE) {
        skimDisabled[escrow] = disabled;
        emit SkimDisabledSet(escrow, disabled);
    }

    function _skimAllowed() internal view {
        if (skimDisabled[msg.sender]) revert SkimDisabled();
    }
}
