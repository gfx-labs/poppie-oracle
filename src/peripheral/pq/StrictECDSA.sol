// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title StrictECDSA
/// @notice Recovers a 65-byte secp256k1 signature (R || S || V) with the same rules as
///         OpenZeppelin's ECDSA.tryRecover: low S (EIP-2), V in {27, 28}, non-zero result.
///         Never reverts; returns address(0) on any malformed input.
/// @dev Hand-written because OpenZeppelin 5.6's ECDSA needs cancun (MCOPY) and the peripheral
///      contracts stay on the audited shanghai settings.
library StrictECDSA {
    uint256 internal constant HALF_N = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    function recover(bytes32 digest, bytes memory sig) internal pure returns (address) {
        if (sig.length != 65) return address(0);
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly ("memory-safe") {
            r := mload(add(sig, 0x20))
            s := mload(add(sig, 0x40))
            v := byte(0, mload(add(sig, 0x60)))
        }
        if (uint256(s) > HALF_N || (v != 27 && v != 28)) return address(0);
        return ecrecover(digest, v, r, s);
    }
}
