// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IEVCSubset} from "../interfaces/IEVCSubset.sol";
import {ISanctionsList} from "../interfaces/ISanctionsList.sol";
import {EscrowGuardStorage} from "./escrow/EscrowGuardStorage.sol";
import {EscrowWindows} from "./escrow/EscrowWindows.sol";
import {EscrowDepositPause} from "./escrow/EscrowDepositPause.sol";
import {EscrowScreening} from "./escrow/EscrowScreening.sol";
import {EscrowFreeze} from "./escrow/EscrowFreeze.sol";
import {EscrowSkimBlock} from "./escrow/EscrowSkimBlock.sol";

/// @title EscrowGuard (P2), capability tier
/// @notice EVK hook target for collateral escrows. Composes the escrow modules:
///         - EscrowScreening (capability): sanctions and denylist on direct deposits
///         - EscrowFreeze (optional capability): account freeze
///         - EscrowSkimBlock (stock EVK can do it without a hook; kept here because P2 holds the slot):
///           refuse `skim` per escrow (Reality dividend safety)
///         - EscrowWindows (marginal capability): issuer maintenance windows
///         - EscrowDepositPause (also covered by a supply-cap cut): renewable deposit pause
/// @dev EVK allows one hook target per vault, so the modules are composed here rather than deployed apart.
///      Unknown selectors hit an empty `fallback`, so a mis-set bit never blocks an operation.
///      Transfer hooks (OP_TRANSFER, only needed for the freeze) always pass during liquidation seizure.
contract EscrowGuard is EscrowWindows, EscrowDepositPause, EscrowScreening, EscrowFreeze, EscrowSkimBlock {
    constructor(
        IEVCSubset evc_,
        ISanctionsList sanctions_,
        uint256 maxWindowLen_,
        uint256 maxPerDay_,
        uint256 maxPauseDuration_,
        address owner_,
        address guardian_,
        address scheduler_,
        address denylister_
    ) EscrowGuardStorage(evc_, sanctions_, maxWindowLen_, maxPerDay_, maxPauseDuration_, owner_) {
        _setRole("owner", owner_);
        _setRole("guardian", guardian_);
        _setRole("scheduler", scheduler_);
        _setRole("denylister", denylister_);
    }

    // ── Hooks ───────────────────────────────────────────────────────────

    function isHookTarget() external pure returns (bytes4) {
        return this.isHookTarget.selector;
    }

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
        _notFrozen(_caller());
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

    // ── Owner (MS_OPS) ──────────────────────────────────────────────────

    function setOwner(address a) external only(owner) {
        if (a == address(0)) revert ZeroAddress();
        _setRole("owner", a);
    }

    function setGuardian(address a) external only(owner) {
        _setRole("guardian", a);
    }

    function setScheduler(address a) external only(owner) {
        _setRole("scheduler", a);
    }

    function setDenylister(address a) external only(owner) {
        _setRole("denylister", a);
    }

    // ── Internal ────────────────────────────────────────────────────────

    function _inflow(address receiver) internal view {
        address group = groupOf[msg.sender];
        if (group == address(0)) revert NotEscrow();
        if (block.timestamp < pausedUntil[msg.sender]) revert Paused();
        if (inWindow(group)) revert InWindow();
        _screen(_ownerOf(_caller()));
        _screen(receiver);
    }
}
