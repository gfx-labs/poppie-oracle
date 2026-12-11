// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IKeeperVerifier
/// @notice Decides whether `signature` authorises `digest` for a KeeperAccount (POP-110).
/// @dev The account's admin can swap the verifier, so the signature scheme can change
///      (ECDSA now; hybrid ECDSA + ML-DSA-44 once an audited PQ verifier exists on Arbitrum)
///      without changing the keeper address. Implementations must be view-only and must not
///      revert on a malformed signature: return false instead.
interface IKeeperVerifier {
    function verify(bytes32 digest, bytes calldata signature) external view returns (bool);
}

/// @title IPQVerifier
/// @notice A post-quantum signature check: ML-DSA-44 (FIPS 204), pure mode, empty context,
///         over a 32-byte message. Same inputs as BEP-736's MLDSA44VERIFY precompile.
/// @dev Backed by whatever audited verifier appears first on Arbitrum: an ArbOS precompile, a
///      Stylus contract or a Solidity library. None is deployed today (see POP-110).
interface IPQVerifier {
    function verify(bytes calldata publicKey, bytes32 message, bytes calldata signature) external view returns (bool);
}
