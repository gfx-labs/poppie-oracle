// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {PoppieEulerOracle} from "../../src/PoppieEulerOracle.sol";
import {PoppieEulerAdapter} from "../../src/PoppieEulerAdapter.sol";
import {ArbAddresses} from "./ArbAddresses.sol";

/// @notice Arbitrum TEST instance: deploys the audited v1 oracle and adapter unchanged.
///
/// Compiled under the default (audited) profile, so the bytecode is the `v1-bsc` build. Contains no
/// chain-specific values besides the unit of account.
///
/// Env:
///   ADMIN           oracle + adapter admin (default: the broadcaster). Test only; production is a Safe (D13).
///   KEEPER          keeper address (required): the kms-emu address, see oracleSystem `cmd/keeper-address`.
///   MAX_PRICE_AGE   seconds (default 3600)
///   ANCHOR_WINDOW   seconds (default 86400)
///
/// Signer: pass `--account <keystore>` / `--ledger` / `--private-key` on the command line (audit L-03).
///
/// Local fork rehearsal:
///   anvil --fork-url $ARB_RPC &
///   KEEPER=0x... forge script script/arbitrum/DeployOracleArb.s.sol --rpc-url http://127.0.0.1:8545 \
///     --private-key <anvil key> --broadcast
contract DeployOracleArb is Script {
    struct Params {
        address admin;
        address keeper;
        uint256 maxPriceAge;
        uint256 anchorWindow;
    }

    function run() external returns (PoppieEulerOracle oracle, PoppieEulerAdapter adapter) {
        vm.startBroadcast();
        (, address sender,) = vm.readCallers();
        Params memory p = Params({
            admin: vm.envOr("ADMIN", sender),
            keeper: vm.envAddress("KEEPER"),
            maxPriceAge: vm.envOr("MAX_PRICE_AGE", uint256(3600)),
            anchorWindow: vm.envOr("ANCHOR_WINDOW", uint256(86400))
        });
        (oracle, adapter) = _deploy(p);
        vm.stopBroadcast();
        _log(p, oracle, adapter);
    }

    /// @dev For fork tests: broadcast (i.e. prank) as `sender`.
    function runAs(address sender, Params memory p) external returns (PoppieEulerOracle oracle, PoppieEulerAdapter adapter) {
        vm.startBroadcast(sender);
        (oracle, adapter) = _deploy(p);
        vm.stopBroadcast();
    }

    function _deploy(Params memory p) internal returns (PoppieEulerOracle oracle, PoppieEulerAdapter adapter) {
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One (or a fork of it)");
        oracle = new PoppieEulerOracle(p.admin, p.keeper, p.maxPriceAge, p.anchorWindow);
        adapter = new PoppieEulerAdapter(address(oracle), p.admin, ArbAddresses.USD, 18);
    }

    function _log(Params memory p, PoppieEulerOracle oracle, PoppieEulerAdapter adapter) internal pure {
        console.log("admin:             ", p.admin);
        console.log("keeper:            ", p.keeper);
        console.log("PoppieEulerOracle: ", address(oracle));
        console.log("PoppieEulerAdapter:", address(adapter));
    }
}
