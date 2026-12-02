// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {EscrowGuardStorage} from "./EscrowGuardStorage.sol";

/// @title EscrowSkimBlock
/// @notice Refuse `skim` on chosen escrows. EVK's `skim` hands any tokens held above the escrow's tracked cash
///         to whoever calls it first. For Reality rTokens, a stock dividend paid in the same rToken to the escrow
///         address (if Merkl names the escrow instead of tracing through it, RE-9) would raise the balance above
///         cash, and anyone could skim it into escrow shares. The tokens stay in the escrow; nothing here
///         returns them.
/// @dev Not a capability on its own: without a Poppie hook, `setHookConfig(address(0), OP_SKIM)` disables
///      `skim` with stock EVK (a hooked op with a zero target reverts `E_OperationDisabled`). EVK allows one hook
///      target per vault, so once EscrowGuard holds the slot, this module keeps that option available.
abstract contract EscrowSkimBlock is EscrowGuardStorage {
    error SkimDisabled();

    event SkimDisabledSet(address indexed escrow, bool disabled);

    /// @notice `MS_OPS` sets it at listing for issuers that may pay to the escrow address.
    function setSkimDisabled(address escrow, bool disabled) external only(owner) {
        skimDisabled[escrow] = disabled;
        emit SkimDisabledSet(escrow, disabled);
    }

    function _skimAllowed() internal view {
        if (skimDisabled[msg.sender]) revert SkimDisabled();
    }
}
