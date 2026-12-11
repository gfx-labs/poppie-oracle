// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IPQVerifier} from "./IKeeperVerifier.sol";

/// @title PrecompilePQVerifier
/// @notice IPQVerifier adapter for a BEP-736-style ML-DSA-44 verification precompile:
///         input `publicKey || message || signature` (no selector, no padding), output one
///         32-byte word equal to 1 on success. Arbitrum has no such precompile today; this lets
///         HybridVerifier use one if ArbOS adopts the same calling convention (POP-110).
contract PrecompilePQVerifier is IPQVerifier {
    address public immutable precompile;

    error ZeroAddress();

    constructor(address precompile_) {
        if (precompile_ == address(0)) revert ZeroAddress();
        precompile = precompile_;
    }

    function verify(bytes calldata publicKey, bytes32 message, bytes calldata signature) external view returns (bool) {
        (bool ok, bytes memory out) = precompile.staticcall(abi.encodePacked(publicKey, message, signature));
        return ok && out.length == 32 && abi.decode(out, (uint256)) == 1;
    }
}
