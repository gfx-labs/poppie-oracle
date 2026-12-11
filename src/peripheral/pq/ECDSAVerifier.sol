// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {StrictECDSA} from "./StrictECDSA.sol";
import {IKeeperVerifier} from "./IKeeperVerifier.sol";

/// @title ECDSAVerifier
/// @notice Accepts 65-byte secp256k1 signatures (R || S || V, low S, V in {27, 28}) from one
///         fixed signer: the existing GCP KMS keeper key (signer.AuthoritySigner, secp256k1).
/// @dev Not quantum-safe. It exists so the keeper account and its signing path can ship and be
///      exercised now; the account swaps it for HybridVerifier later. To rotate the key, deploy
///      a new verifier and call `KeeperAccount.setVerifier`.
contract ECDSAVerifier is IKeeperVerifier {
    address public immutable signer;

    error ZeroAddress();

    constructor(address signer_) {
        if (signer_ == address(0)) revert ZeroAddress();
        signer = signer_;
    }

    function verify(bytes32 digest, bytes calldata signature) external view returns (bool) {
        // StrictECDSA rejects high-S and malformed signatures without reverting.
        return StrictECDSA.recover(digest, signature) == signer;
    }
}
