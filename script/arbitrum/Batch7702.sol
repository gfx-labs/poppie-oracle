// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Fork-only stand-in for an EIP-7702 delegated EOA (the kind Reality's app wallets use): code placed at an
/// EOA with anvil_setCode so one transaction from that EOA can run several calls with msg.sender == the EOA.
/// Used by script/arbitrum/rfq-liquidation-fork.py (POP-70). Never deployed.
/// @notice Fork-only stub for Arbitrum's ArbSys precompile (0x...64), which anvil does not implement. Reality's mint/redeem
/// manager calls arbBlockNumber(); on an anvil fork of Arbitrum, block.number is the L2 block number.
contract ArbSysStub {
    function arbBlockNumber() external view returns (uint256) {
        return block.number;
    }

    function arbChainID() external view returns (uint256) {
        return block.chainid;
    }
}

contract Batch7702 {
    function exec(address[] calldata targets, bytes[] calldata data) external {
        require(msg.sender == address(this), "self only");
        for (uint256 i = 0; i < targets.length; i++) {
            (bool ok, bytes memory ret) = targets[i].call(data[i]);
            if (!ok) {
                assembly {
                    revert(add(ret, 32), mload(ret))
                }
            }
        }
    }
}
