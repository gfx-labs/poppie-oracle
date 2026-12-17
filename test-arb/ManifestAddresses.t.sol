// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ArbAddresses} from "../script/arbitrum/ArbAddresses.sol";

/// @notice ArbAddresses constants match deployments/arbitrum-c.json (no RPC).
contract ManifestAddressesTest is Test {
    function test_arbAddressesMatchManifest() public view {
        string memory j = vm.readFile("deployments/arbitrum-c.json");
        assertEq(vm.parseJsonUint(j, ".chainId"), ArbAddresses.CHAIN_ID, "chainId");
        _eq(j, "evc", ArbAddresses.EVC);
        _eq(j, "eVaultFactory", ArbAddresses.EVAULT_FACTORY);
        _eq(j, "kinkIrmFactory", ArbAddresses.KINK_IRM_FACTORY);
        _eq(j, "usdc", ArbAddresses.USDC);
        _eq(j, "usd", ArbAddresses.USD);
        _eq(j, "chainalysisSanctions", ArbAddresses.CHAINALYSIS);
        _eq(j, "sequencerUptimeFeed", ArbAddresses.SEQUENCER_UPTIME_FEED);
        _eq(j, "aaplxToken", ArbAddresses.AAPLX_TOKEN);
        _eq(j, "aaplxWrapperV2", ArbAddresses.AAPLX_WRAPPER);
        _eq(j, "rAAPL", ArbAddresses.RAAPL);
        _eq(j, "rAAPLUsdcUniV3Pool", ArbAddresses.RAAPL_USDC_UNIV3_POOL);
        _eq(j, "backedEoa", ArbAddresses.BACKED_EOA);
    }

    function _eq(string memory j, string memory key, address want) internal pure {
        assertEq(vm.parseJsonAddress(j, string.concat(".external.", key)), want, key);
    }
}
