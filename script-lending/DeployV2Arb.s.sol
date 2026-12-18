// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {EulerRouter} from "euler-price-oracle/EulerRouter.sol";
import {FixedRateOracle} from "euler-price-oracle/adapter/fixed/FixedRateOracle.sol";
import {ArbAddresses} from "../script/arbitrum/ArbAddresses.sol";
import {IGenericFactory, IKinkIRMFactory, IEVault, AmountCap} from "./EulerInterfaces.sol";
import {IPoppieEulerOracle} from "../src/interfaces/IPoppieEulerOracle.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {HubGuard} from "../src/peripheral/capability/HubGuard.sol";
import {EscrowGuard} from "../src/peripheral/capability/EscrowGuard.sol";

/// @notice Arbitrum TEST instance C (POP-101): the v2 design around a freshly deployed audited oracle + adapter
/// (deploy those first with script/arbitrum/DeployOracleArb.s.sol: admin = broadcaster, KEEPER = the keeper key).
///
/// Design: stock Euler; P1 HubGuard on the USDC hub; P2 EscrowGuard is deployed only if the manifest has a `p2` block
/// (parked: never hooked). No P3-P5 (D19), so the broadcaster keeps the oracle admin and router governor roles and the keeper
/// key holds the oracle keeper slot directly. Skim is blocked on every escrow by the stock hook config (RE-9).
///
/// This script deploys the lending stack and the guards only. Collateral is listed per issuer afterwards
/// (Reality only, POP-98: script-lending/ListRealityArb.s.sol, run by script/arbitrum/deploy-c.sh).
/// Every parameter comes from the manifest (irm, p1, p2, hubs[0]); script-lending/CheckConfig.s.sol diffs the result.
/// Env: ORACLE, ADAPTER, MANIFEST (default deployments/arbitrum-c.json)
contract DeployV2Arb is Script {
    using SafeCast for uint256;

    string internal j;
    address public oracle;
    address public adapter;
    address public usdcUsdOracle;
    address public router;
    address public irm;
    address public hub;
    address public p1;
    address public p2;
    address internal w;

    function run() external {
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One");
        j = vm.readFile(vm.envOr("MANIFEST", string("deployments/arbitrum-c.json")));
        oracle = vm.envAddress("ORACLE");
        adapter = vm.envAddress("ADAPTER");

        vm.startBroadcast();
        (, w,) = vm.readCallers();
        require(IPoppieEulerOracle(oracle).admin() == w, "oracle admin must be the broadcaster");
        require(IPoppieEulerOracle(oracle).keeper() != w, "keeper must be its own key (nonce clashes)");
        require(_addr0("hubs[0].p1.feeReceiver") != w, "fee receiver must differ from the borrower's receiver");
        _lending();
        _guards();
        vm.stopBroadcast();
        _log();
    }

    function _lending() internal {
        usdcUsdOracle = address(new FixedRateOracle(ArbAddresses.USDC, ArbAddresses.USD, 1e18));
        EulerRouter r = new EulerRouter(ArbAddresses.EVC, w);
        router = address(r);
        r.govSetConfig(ArbAddresses.USDC, ArbAddresses.USD, usdcUsdOracle);
        irm = IKinkIRMFactory(ArbAddresses.KINK_IRM_FACTORY).deploy(
            _u("irm.baseRate"), _u("irm.slope1"), _u("irm.slope2"), _u("irm.kink").toUint32()
        );

        IEVault h = IEVault(_proxy(ArbAddresses.USDC, router, ArbAddresses.USD));
        hub = address(h);
        h.setInterestRateModel(irm);
        h.setMaxLiquidationDiscount(_u("hubs[0].maxLiqDiscountBps").toUint16());
        h.setLiquidationCoolOffTime(_u("hubs[0].liqCoolOffSec").toUint16());
        h.setInterestFee(_u("hubs[0].interestFeeBps").toUint16());
        address fr = _addr0("hubs[0].feeReceiver"); // EVK interest-fee share; the P1 origination fee goes to hubs[0].p1.feeReceiver
        h.setFeeReceiver(fr == address(0) ? w : fr);
        h.setCaps(AmountCap.encodeAmount(_u("hubs[0].supplyCapUsdc") * 1e6), AmountCap.encodeAmount(_u("hubs[0].borrowCapUsdc") * 1e6));
    }

    function _guards() internal {
        p1 = address(
            new HubGuard(
                ArbAddresses.EVC, ArbAddresses.EVAULT_FACTORY, ArbAddresses.CHAINALYSIS, _u("p1.maxFeeBps"), _u("p1.maxPauseSec"), w
            )
        );
        bool withP2 = vm.keyExistsJson(j, ".p2");
        if (withP2) {
            p2 = address(
                new EscrowGuard(
                    ArbAddresses.EVC,
                    ArbAddresses.EVAULT_FACTORY,
                    ArbAddresses.CHAINALYSIS,
                    _u("p2.maxWindowSec"),
                    _u("p2.maxWindowsPerDay"),
                    _u("p2.maxPauseSec"),
                    w
                )
            );
        }
        HubGuard g1 = HubGuard(p1);
        g1.grantRole(g1.GUARDIAN_ROLE(), w);
        g1.grantRole(g1.DENYLISTER_ROLE(), w);
        if (withP2) {
            EscrowGuard g2 = EscrowGuard(p2);
            g2.grantRole(g2.GUARDIAN_ROLE(), w);
            g2.grantRole(g2.SCHEDULER_ROLE(), w);
            g2.grantRole(g2.DENYLISTER_ROLE(), w);
        }
        // configure first, then hook (setting the hook also enables every un-hooked operation)
        g1.setHub(
            hub,
            _u("hubs[0].p1.limitUsdc6").toUint128(),
            _u("hubs[0].p1.windowSec").toUint32(),
            _u("hubs[0].p1.feeBps").toUint16(),
            _addr0("hubs[0].p1.feeReceiver"),
            _u("hubs[0].p1.flash").toUint8()
        );
        IEVault(hub).setHookConfig(p1, _u("hubs[0].hookOps").toUint32());
    }

    function _proxy(address asset, address o, address unit) internal returns (address) {
        return IGenericFactory(ArbAddresses.EVAULT_FACTORY).createProxy(address(0), true, abi.encodePacked(asset, o, unit));
    }

    function _u(string memory key) internal view returns (uint256) {
        return vm.parseJsonUint(j, string.concat(".", key));
    }

    /// @dev A null (or missing) address is the zero address.
    function _addr0(string memory key) internal view returns (address) {
        string memory k = string.concat(".", key);
        if (!vm.keyExistsJson(j, k) || keccak256(bytes(vm.parseJsonString(j, k))) == keccak256("null")) return address(0);
        return vm.parseJsonAddress(j, k);
    }

    function _log() internal view {
        console.log("ADDR oracle", oracle);
        console.log("ADDR adapter", adapter);
        console.log("ADDR usdcUsdOracle", usdcUsdOracle);
        console.log("ADDR router", router);
        console.log("ADDR irm", irm);
        console.log("ADDR hub", hub);
        console.log("ADDR P1_HubGuard", p1);
        if (p2 != address(0)) console.log("ADDR P2_EscrowGuard", p2);
    }
}
