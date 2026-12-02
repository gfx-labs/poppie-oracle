// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {EscrowGuardStorage} from "./escrow/EscrowGuardStorage.sol";
import {EscrowWindows} from "./escrow/EscrowWindows.sol";
import {EscrowDepositPause} from "./escrow/EscrowDepositPause.sol";
import {EscrowScreening} from "./escrow/EscrowScreening.sol";
import {EscrowFreeze} from "./escrow/EscrowFreeze.sol";
import {EscrowSkimBlock} from "./escrow/EscrowSkimBlock.sol";

/// @title EscrowGuard
/// @custom:security-contact security@euler.xyz
/// @author GFX Labs (Poppie)
/// @notice EVK hook target for collateral escrows. Composes the escrow modules:
///         - EscrowScreening (capability): sanctions and denylist on direct deposits
///         - EscrowFreeze (optional capability): account freeze
///         - EscrowSkimBlock (stock EVK can do it without a hook; kept here because P2 holds the slot):
///           refuse `skim` per escrow (tokens paid to the escrow address)
///         - EscrowWindows (marginal capability): issuer maintenance windows
///         - EscrowDepositPause (also covered by a supply-cap cut): renewable deposit pause
/// @dev EVK allows one hook target per vault, so the modules are composed here rather than deployed apart.
///      Unknown selectors hit an empty `fallback`, so a mis-set bit never blocks an operation.
///      Transfer hooks (OP_TRANSFER, only needed for the freeze) always pass during liquidation seizure.
contract EscrowGuard is EscrowWindows, EscrowDepositPause, EscrowScreening, EscrowFreeze, EscrowSkimBlock {
    /// @param evc_ The address of the EVC.
    /// @param eVaultFactory_ The address of the EVault factory whose vaults may use this hook target.
    /// @param sanctions_ The sanctions oracle (Chainalysis interface).
    /// @param maxWindowLen_ Longest maintenance window (seconds, <= 1 day).
    /// @param maxPerDay_ Most windows per group per UTC day.
    /// @param maxPauseDuration_ Upper bound on a single guardian deposit pause (seconds).
    /// @param admin The address to be granted the DEFAULT_ADMIN_ROLE. Grant GUARDIAN_ROLE, SCHEDULER_ROLE and
    ///        DENYLISTER_ROLE after.
    constructor(
        address evc_,
        address eVaultFactory_,
        address sanctions_,
        uint256 maxWindowLen_,
        uint256 maxPerDay_,
        uint256 maxPauseDuration_,
        address admin
    ) EscrowGuardStorage(evc_, eVaultFactory_, sanctions_, maxWindowLen_, maxPerDay_, maxPauseDuration_, admin) {}

    // ── Hooks ───────────────────────────────────────────────────────────

    function deposit(uint256, address receiver) external view {
        _inflow(receiver);
    }

    function mint(uint256, address receiver) external view {
        _inflow(receiver);
    }

    function skim(uint256, address receiver) external view {
        _skimAllowed();
        _inflow(receiver);
    }

    function withdraw(uint256, address, address shareOwner) external view {
        _outflow();
        _notFrozen(shareOwner);
    }

    function redeem(uint256, address, address shareOwner) external view {
        _outflow();
        _notFrozen(shareOwner);
    }

    function transfer(address, uint256) external view {
        if (evc.isControlCollateralInProgress()) return; // seizure always passes
        _notFrozen(_msgSender());
    }

    function transferFrom(address from, address, uint256) external view {
        if (evc.isControlCollateralInProgress()) return;
        _notFrozen(from);
    }

    function transferFromMax(address from, address) external view {
        if (evc.isControlCollateralInProgress()) return;
        _notFrozen(from);
    }

    fallback() external {}

    // ── Internal ────────────────────────────────────────────────────────

    function _inflow(address receiver) internal view {
        address group = groupOf[msg.sender];
        if (group == address(0)) revert NotEscrow();
        if (block.timestamp < pausedUntil[msg.sender]) revert Paused();
        if (inWindow(group)) revert InWindow();
        _screen(_ownerOf(_msgSender()));
        _screen(receiver);
    }
}
