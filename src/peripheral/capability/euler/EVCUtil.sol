// SPDX-License-Identifier: MIT

pragma solidity ^0.8.0;

/// @dev The EVC functions the guards use.
interface IEVCLite {
    function getAccountOwner(address account) external view returns (address);
    function isControlCollateralInProgress() external view returns (bool);
    function getCurrentOnBehalfOfAccount(address controllerToCheck)
        external
        view
        returns (address onBehalfOfAccount, bool controllerEnabled);
    function getRawExecutionContext() external view returns (uint256 context);
}

/// @title EVCUtil
/// @custom:security-contact security@euler.xyz
/// @author Euler Labs (https://www.eulerlabs.com/)
/// @notice Trimmed local copy of `ethereum-vault-connector/utils/EVCUtil.sol` (MIT): only `_msgSender` and
///         `onlyEVCAccountOwner`, with the execution-context masks inlined. Replace with the upstream import when
///         EVK is added to this repo (POP-33).
abstract contract EVCUtil {
    uint256 internal constant CHECKS_IN_PROGRESS_MASK =
        0x00000000000000000000FF000000000000000000000000000000000000000000;
    uint256 internal constant CONTROL_COLLATERAL_IN_PROGRESS_LOCK_MASK =
        0x000000000000000000FF00000000000000000000000000000000000000000000;
    uint256 internal constant OPERATOR_AUTHENTICATED_MASK =
        0x0000000000000000FF0000000000000000000000000000000000000000000000;
    uint256 internal constant ON_BEHALF_OF_ACCOUNT_MASK =
        0x000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF;

    IEVCLite internal immutable evc;

    error EVC_InvalidAddress();
    error NotAuthorized();

    constructor(address _evc) {
        if (_evc == address(0)) revert EVC_InvalidAddress();
        evc = IEVCLite(_evc);
    }

    /// @notice Returns the address of the Ethereum Vault Connector (EVC) used by this contract.
    function EVC() external view returns (address) {
        return address(evc);
    }

    /// @notice Ensures that the caller is the EVC account owner (not a sub-account, operator, or a call made
    ///         during checks or control collateral).
    modifier onlyEVCAccountOwner() virtual {
        _onlyEVCAccountOwner();
        _;
    }

    /// @notice Returns the account on behalf of which the current operation is being performed: either
    ///         `msg.sender` or the account authenticated by the EVC.
    function _msgSender() internal view virtual returns (address) {
        address sender = msg.sender;
        if (sender == address(evc)) {
            (sender,) = evc.getCurrentOnBehalfOfAccount(address(0));
        }
        return sender;
    }

    function _onlyEVCAccountOwner() internal view {
        if (msg.sender == address(evc)) {
            uint256 ec = evc.getRawExecutionContext();
            if (
                ec & OPERATOR_AUTHENTICATED_MASK != 0 || ec & CONTROL_COLLATERAL_IN_PROGRESS_LOCK_MASK != 0
                    || ec & CHECKS_IN_PROGRESS_MASK != 0
            ) revert NotAuthorized();

            address onBehalfOfAccount = address(uint160(ec & ON_BEHALF_OF_ACCOUNT_MASK));
            address owner = evc.getAccountOwner(onBehalfOfAccount);
            if (owner != address(0) && owner != onBehalfOfAccount) revert NotAuthorized();
        }
    }
}
