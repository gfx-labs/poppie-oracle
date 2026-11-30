// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

interface IERC20Min {
    function transfer(address, uint256) external returns (bool);
}

interface IFlashVault {
    function asset() external view returns (address);
    function flashLoan(uint256 amount, bytes calldata data) external;
}

/// @notice Test helper (fork only): takes an EVK flash loan and returns it in the callback. Shows whether a hub
/// allows flash loans at all (zero-contract instance: yes; P1 instance: FlashDisabled).
contract FlashProbe {
    function go(address vault, uint256 amount) external {
        IFlashVault(vault).flashLoan(amount, abi.encode(vault, amount));
    }

    function onFlashLoan(bytes calldata data) external {
        (address vault, uint256 amount) = abi.decode(data, (address, uint256));
        require(msg.sender == vault, "not vault");
        IERC20Min(IFlashVault(vault).asset()).transfer(vault, amount);
    }
}
