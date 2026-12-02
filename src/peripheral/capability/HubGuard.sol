// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IEVaultHook, EVKOps} from "../interfaces/IEVaultHook.sol";
import {IEVCSubset} from "../interfaces/IEVCSubset.sol";
import {ISanctionsList} from "../interfaces/ISanctionsList.sol";
import {HubGuardStorage} from "./hub/HubGuardStorage.sol";
import {HubBorrowLimit} from "./hub/HubBorrowLimit.sol";
import {HubOriginationFee} from "./hub/HubOriginationFee.sol";
import {HubScreening} from "./hub/HubScreening.sol";
import {HubGuardianPause} from "./hub/HubGuardianPause.sol";
import {HubDebtCap} from "./hub/HubDebtCap.sol";

/// @title HubGuard (P1), capability tier
/// @notice EVK hook target for hubs. Composes the hub modules:
///         - HubBorrowLimit (capability): borrow rate limit per window
///         - HubOriginationFee (capability): enforced origination fee
///         - HubScreening (capability): sanctions and denylist on direct callers
///         - HubDebtCap (optional capability): per-account debt cap
///         - HubGuardianPause (also covered by Euler's HookTargetGuardian): renewable pause, flash-loan switch
/// @dev EVK allows one hook target per vault, so the modules are composed here rather than deployed apart.
///      Repay and liquidation must never be blocked: those ops are never hooked, unknown selectors hit an
///      empty `fallback`, and `checkVaultStatus` returns first thing when the batch did not borrow.
contract HubGuard is HubBorrowLimit, HubOriginationFee, HubScreening, HubGuardianPause, HubDebtCap {
    error AllCash();
    error StatusCheckNotHooked();

    event HubSet(address indexed hub, uint128 limit, uint32 window, uint16 feeBps, address feeReceiver, uint8 flashMode);

    constructor(
        IEVCSubset evc_,
        ISanctionsList sanctions_,
        uint256 maxFeeBps_,
        uint256 maxPauseDuration_,
        address owner_,
        address guardian_,
        address denylister_
    ) HubGuardStorage(evc_, sanctions_, maxFeeBps_, maxPauseDuration_, owner_) {
        _setRole("owner", owner_);
        _setRole("guardian", guardian_);
        _setRole("denylister", denylister_);
    }

    // ── Hooks ───────────────────────────────────────────────────────────

    function isHookTarget() external pure returns (bytes4) {
        return this.isHookTarget.selector;
    }

    function borrow(uint256 amount, address receiver) external {
        Cfg storage c = _active();
        if (amount == type(uint256).max) revert AllCash();
        (, uint32 ops) = IEVaultHook(msg.sender).hookConfig();
        if (ops & EVKOps.OP_VAULT_STATUS_CHECK == 0) revert StatusCheckNotHooked();
        address account = _caller();
        _screen(_ownerOf(account));
        _screen(receiver);
        _trackAccount(account);
        Batch storage b = _startBatch();
        _accrueFee(c, b, amount, receiver);
    }

    function flashLoan(uint256, bytes calldata) external view {
        Cfg storage c = _active();
        if (c.flashMode != FLASH_ON) revert FlashDisabled();
    }

    function deposit(uint256, address receiver) external view {
        _screenInflow(receiver);
    }

    function mint(uint256, address receiver) external view {
        _screenInflow(receiver);
    }

    function skim(uint256, address receiver) external view {
        _screenInflow(receiver);
    }

    function checkVaultStatus() external {
        Batch storage b = batch[msg.sender];
        if (!b.borrowed) return; // must stay first: runs on repay/liquidation batches too

        Cfg storage c = cfg[msg.sender];
        (uint256 net, uint256 used) = _countBorrows(c, b);
        _checkFee(b);
        c.used = used;
        delete batch[msg.sender];
        _checkDebtCaps();
        emit BorrowsCounted(msg.sender, net, used);
    }

    /// @dev A mis-set hook bit must never block an operation (Rule 1).
    fallback() external {}

    // ── Owner (MS_OPS) ──────────────────────────────────────────────────

    function setHub(address hub, uint128 limit, uint32 window, uint16 feeBps, address feeReceiver, uint8 flashMode)
        external
        only(owner)
    {
        if (hub == address(0)) revert ZeroAddress();
        // window == 0 would reset `used` on every batch, silently making the limit per batch.
        if (window == 0 || feeBps > MAX_FEE_BPS || flashMode > FLASH_ON || (feeBps != 0 && feeReceiver == address(0))) {
            revert InvalidConfig();
        }
        Cfg storage c = cfg[hub];
        c.configured = true;
        c.limit = limit;
        c.window = window;
        c.feeBps = feeBps;
        c.feeReceiver = feeReceiver;
        c.flashMode = flashMode;
        emit HubSet(hub, limit, window, feeBps, feeReceiver, flashMode);
    }

    function setOwner(address a) external only(owner) {
        if (a == address(0)) revert ZeroAddress();
        _setRole("owner", a);
    }

    function setGuardian(address a) external only(owner) {
        _setRole("guardian", a);
    }

    function setDenylister(address a) external only(owner) {
        _setRole("denylister", a);
    }
}
