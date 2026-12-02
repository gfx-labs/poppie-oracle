// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity >=0.8.0;

/// @dev `evk/interfaces/IHookTarget.sol`.
interface IHookTarget {
    function isHookTarget() external returns (bytes4);
}

/// @dev `evk/GenericFactory/GenericFactory.sol` subset.
interface IGenericFactoryLite {
    function isProxy(address proxy) external view returns (bool);
}

/// @title BaseHookTarget
/// @custom:security-contact security@euler.xyz
/// @author Euler Labs (https://www.eulerlabs.com/)
/// @notice Local copy of `evk-periphery/src/HookTarget/BaseHookTarget.sol`, with local interfaces instead of the
///         `evk/` imports. Replace with the upstream import when EVK is added to this repo (POP-33).
abstract contract BaseHookTarget is IHookTarget {
    /// @notice The EVault factory contract.
    IGenericFactoryLite public immutable eVaultFactory;

    /// @param _eVaultFactory The address of the EVault factory contract which deployed the vaults associated with
    /// this hook target.
    constructor(address _eVaultFactory) {
        eVaultFactory = IGenericFactoryLite(_eVaultFactory);
    }

    /// @inheritdoc IHookTarget
    /// @dev Returns the expected magic value only if the caller is a proxy deployed by the recognized factory.
    function isHookTarget() external view override returns (bytes4) {
        if (eVaultFactory.isProxy(msg.sender)) return this.isHookTarget.selector;
        else return 0;
    }

    /// @notice Retrieves the message sender in the context of the calling vault.
    /// @dev If the caller is a vault deployed by the recognized EVault factory, this function extracts the target
    /// contract address from the calldata. Otherwise, it returns the original caller.
    function _msgSender() internal view virtual returns (address msgSender) {
        if (!eVaultFactory.isProxy(msg.sender)) return msg.sender;

        assembly {
            msgSender := shr(96, calldataload(sub(calldatasize(), 20)))
        }
    }
}
