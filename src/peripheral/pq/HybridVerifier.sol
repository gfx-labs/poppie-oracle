// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {StrictECDSA} from "./StrictECDSA.sol";
import {IKeeperVerifier, IPQVerifier} from "./IKeeperVerifier.sol";

/// @title HybridVerifier
/// @notice Requires BOTH a secp256k1 signature from `ecdsaSigner` AND an ML-DSA-44 signature
///         under `pqPublicKey`, over the same digest. A forgery must break both schemes.
/// @dev `signature` is `abi.encode(bytes ecdsaSig, bytes pqSig)`. Both keys live in GCP KMS
///      (secp256k1 at HSM level, ML-DSA-44 at SOFTWARE level: KMS has no hybrid algorithm).
///      The 1,312-byte public key is stored as contract code (read with EXTCODECOPY), which is
///      far cheaper per call than 41 storage slots and keeps it out of calldata.
///      NOT for production until `pq` points at an audited verifier (POP-110).
contract HybridVerifier is IKeeperVerifier {
    uint256 public constant ML_DSA_44_PUBLIC_KEY_SIZE = 1312;
    uint256 public constant ML_DSA_44_SIGNATURE_SIZE = 2420;

    address public immutable ecdsaSigner;
    IPQVerifier public immutable pq;
    /// @dev Code = 0x00 (STOP) || public key, so the pointer can never be executed.
    address public immutable pqKeyPointer;

    error ZeroAddress();
    error BadPublicKeyLength();
    error PointerDeployFailed();

    constructor(address ecdsaSigner_, IPQVerifier pq_, bytes memory pqPublicKey_) {
        if (ecdsaSigner_ == address(0) || address(pq_) == address(0)) revert ZeroAddress();
        if (pqPublicKey_.length != ML_DSA_44_PUBLIC_KEY_SIZE) revert BadPublicKeyLength();
        ecdsaSigner = ecdsaSigner_;
        pq = pq_;
        pqKeyPointer = _storeCode(pqPublicKey_);
    }

    /// @notice The ML-DSA-44 public key (FIPS 204 encoding).
    function pqPublicKey() public view returns (bytes memory key) {
        address p = pqKeyPointer;
        key = new bytes(ML_DSA_44_PUBLIC_KEY_SIZE);
        assembly ("memory-safe") {
            extcodecopy(p, add(key, 0x20), 1, mload(key))
        }
    }

    function verify(bytes32 digest, bytes calldata signature) external view returns (bool) {
        (bool ok, bytes memory ecdsaSig, bytes memory pqSig) = _split(signature);
        if (!ok || pqSig.length != ML_DSA_44_SIGNATURE_SIZE) return false;
        if (StrictECDSA.recover(digest, ecdsaSig) != ecdsaSigner) return false;
        // A reverting or misbehaving PQ verifier counts as a failed check.
        try pq.verify(pqPublicKey(), digest, pqSig) returns (bool valid) {
            return valid;
        } catch {
            return false;
        }
    }

    /// @dev Decodes abi.encode(bytes, bytes) without reverting on malformed input.
    function _split(bytes calldata s) private pure returns (bool, bytes memory a, bytes memory b) {
        if (s.length < 128) return (false, a, b);
        uint256 offA = uint256(bytes32(s[0:32]));
        uint256 offB = uint256(bytes32(s[32:64]));
        if (offA > s.length - 32 || offB > s.length - 32) return (false, a, b);
        uint256 lenA = uint256(bytes32(s[offA:offA + 32]));
        uint256 lenB = uint256(bytes32(s[offB:offB + 32]));
        if (lenA > s.length - offA - 32 || lenB > s.length - offB - 32) return (false, a, b);
        a = s[offA + 32:offA + 32 + lenA];
        b = s[offB + 32:offB + 32 + lenB];
        return (true, a, b);
    }

    function _storeCode(bytes memory data) private returns (address p) {
        // initcode: copy (0x00 || data) from after the 12-byte header into memory and return it.
        bytes memory runtime = abi.encodePacked(hex"00", data);
        bytes memory init = abi.encodePacked(
            hex"61",
            uint16(runtime.length), // PUSH2 len
            hex"80600c6000396000f3", // DUP1 PUSH1 0x0c PUSH1 0 CODECOPY PUSH1 0 RETURN
            runtime
        );
        assembly ("memory-safe") {
            p := create(0, add(init, 0x20), mload(init))
        }
        if (p == address(0)) revert PointerDeployFailed();
    }
}
