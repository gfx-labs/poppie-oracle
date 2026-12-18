// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {EulerRouter} from "euler-price-oracle/EulerRouter.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IGenericFactory, IEVault, IKinkIRM, AmountCap} from "./EulerInterfaces.sol";
import {IPoppieEulerOracle} from "../src/interfaces/IPoppieEulerOracle.sol";
import {PoppieEulerAdapter} from "../src/PoppieEulerAdapter.sol";
import {HubGuard} from "../src/peripheral/capability/HubGuard.sol";
import {EscrowGuard} from "../src/peripheral/capability/EscrowGuard.sol";

/// @notice Diff a deployment manifest against the chain: view calls only, never broadcasts.
///   FOUNDRY_PROFILE=arb-lending [MANIFEST=deployments/arbitrum-c.json] [STRICT=1] forge script script-lending/CheckConfig.s.sol --rpc-url $RPC
/// Prints `DIFF name expected=x actual=y` and `UNSET name` (null in the manifest), then `CHECKED n DIFF d UNSET u`;
/// reverts if d > 0, or if STRICT and u > 0. A collateral `capTokens` overrides the hub's `escrowCapTokens` for that name.
/// P2 is checked only if the manifest has a `p2` block. A manifest whose deployed addresses are still null (status planned)
/// reports them UNSET and stops after the chain id.
contract CheckConfig is Script {
    uint256 internal constant ZERO_CAP = 1; // AmountCap raw 1 decodes to 0 (raw 0 means "no cap")
    uint32 internal constant OP_REPAY_OR_LIQUIDATE = 128 | 2048;

    string internal j;
    uint256 internal n;
    uint256 internal d;
    uint256 internal u;
    IPoppieEulerOracle internal o;
    PoppieEulerAdapter internal ad;
    EulerRouter internal r;
    HubGuard internal g1;
    EscrowGuard internal g2;
    bool internal hasP2;
    IGenericFactory internal factory;
    address internal usd;
    string internal hk; // "hubs[i]"
    IEVault internal hub;
    address internal escrowTarget;

    function run() external {
        j = vm.readFile(vm.envOr("MANIFEST", string("deployments/arbitrum-c.json")));
        hasP2 = vm.keyExistsJson(j, _k("p2"));
        _u("chainId", "chainId", 1, block.chainid);
        if (!_deployed()) {
            _end();
            return;
        }
        o = IPoppieEulerOracle(_addr("oracle.address"));
        ad = PoppieEulerAdapter(_addr("oracle.adapter"));
        r = EulerRouter(_addr("router"));
        g1 = HubGuard(_addr("p1.address"));
        if (hasP2) g2 = EscrowGuard(_addr("p2.address"));
        factory = IGenericFactory(_addr("external.eVaultFactory"));
        usd = _addr("external.usd");

        _codes();
        if (d > 0) _end();
        _core();
        for (uint256 i; vm.keyExistsJson(j, _k(string.concat("hubs[", vm.toString(i), "]"))); ++i) _hub(i);
        _end();
    }

    function _keys() internal pure returns (string[6] memory) {
        return ["oracle.address", "oracle.adapter", "router", "usdcUsdOracle", "irm.address", "p1.address"];
    }

    function _deployed() internal returns (bool ok) {
        string[6] memory ks = _keys();
        ok = true;
        for (uint256 i; i < ks.length; ++i) ok = _set(ks[i]) && ok;
        if (hasP2) ok = _set("p2.address") && ok;
        for (uint256 i; vm.keyExistsJson(j, _k(string.concat("hubs[", vm.toString(i), "]"))); ++i) {
            ok = _set(string.concat("hubs[", vm.toString(i), "].address")) && ok;
        }
    }

    function _codes() internal {
        string[6] memory ks = _keys();
        for (uint256 i; i < ks.length; ++i) _eqB(string.concat(ks[i], " has code"), true, _addr(ks[i]).code.length != 0);
        if (hasP2) _eqB("p2.address has code", true, _addr("p2.address").code.length != 0);
        for (uint256 i; vm.keyExistsJson(j, _k(string.concat("hubs[", vm.toString(i), "]"))); ++i) {
            string memory h = string.concat("hubs[", vm.toString(i), "]");
            _eqB(string.concat(h, " has code"), true, _addr(string.concat(h, ".address")).code.length != 0);
            for (uint256 c; vm.keyExistsJson(j, _k(string.concat(h, ".collateral[", vm.toString(c), "]"))); ++c) {
                string memory ck = string.concat(h, ".collateral[", vm.toString(c), "]");
                _eqB(string.concat(_sym(ck), " escrow has code"), true, _addr(string.concat(ck, ".escrow")).code.length != 0);
            }
        }
    }

    function _core() internal {
        address usdc = _addr("external.usdc");
        _a("oracle.admin", "roles.oracleAdmin", o.admin());
        _eqA("oracle.pendingAdmin", address(0), o.pendingAdmin());
        _a("oracle.keeper", "roles.oracleKeeper", o.keeper());
        _u("oracle.maxPriceAge", "oracle.maxPriceAge", 1, o.maxPriceAge());
        _u("oracle.anchorWindow", "oracle.anchorWindow", 1, o.anchorWindow());
        _a("adapter.admin", "roles.adapterAdmin", ad.admin());
        _eqA("adapter.pendingAdmin", address(0), ad.pendingAdmin());
        _a("adapter.master", "oracle.address", address(ad.master()));
        _a("adapter.unitOfAccount", "external.usd", ad.unitOfAccount());
        _a("router.governor", "roles.routerGovernor", r.governor());
        _eqA("router.fallbackOracle", address(0), r.fallbackOracle());
        _a("router usdc route", "usdcUsdOracle", r.getConfiguredOracle(usdc, usd));
        IKinkIRM irm = IKinkIRM(_addr("irm.address"));
        _u("irm.baseRate", "irm.baseRate", 1, irm.baseRate());
        _u("irm.slope1", "irm.slope1", 1, irm.slope1());
        _u("irm.slope2", "irm.slope2", 1, irm.slope2());
        _u("irm.kink", "irm.kink", 1, irm.kink());

        _u("p1.MAX_FEE_BPS", "p1.maxFeeBps", 1, g1.MAX_FEE_BPS());
        _u("p1.maxPauseDuration", "p1.maxPauseSec", 1, g1.maxPauseDuration());
        _a("p1.sanctions", "p1.sanctions", address(g1.sanctions()));
        _role("P1", IAccessControl(address(g1)), "DEFAULT_ADMIN_ROLE", g1.DEFAULT_ADMIN_ROLE());
        _role("P1", IAccessControl(address(g1)), "GUARDIAN_ROLE", g1.GUARDIAN_ROLE());
        _role("P1", IAccessControl(address(g1)), "DENYLISTER_ROLE", g1.DENYLISTER_ROLE());
        if (hasP2) _p2();
    }

    function _p2() internal {
        _u("p2.maxWindowLen", "p2.maxWindowSec", 1, g2.maxWindowLen());
        _u("p2.maxPerDay", "p2.maxWindowsPerDay", 1, g2.maxPerDay());
        _u("p2.maxPauseDuration", "p2.maxPauseSec", 1, g2.maxPauseDuration());
        _a("p2.sanctions", "external.chainalysisSanctions", address(g2.sanctions()));
        _role("P2", IAccessControl(address(g2)), "DEFAULT_ADMIN_ROLE", g2.DEFAULT_ADMIN_ROLE());
        _role("P2", IAccessControl(address(g2)), "GUARDIAN_ROLE", g2.GUARDIAN_ROLE());
        _role("P2", IAccessControl(address(g2)), "SCHEDULER_ROLE", g2.SCHEDULER_ROLE());
        _role("P2", IAccessControl(address(g2)), "DENYLISTER_ROLE", g2.DENYLISTER_ROLE());
    }

    function _hub(uint256 i) internal {
        hk = string.concat("hubs[", vm.toString(i), "]");
        hub = IEVault(_addr(string.concat(hk, ".address")));
        escrowTarget = _addrOr0(string.concat(hk, ".escrowHook.target"));
        _eqB(string.concat(hk, " isProxy"), true, factory.isProxy(address(hub)));
        _a(string.concat(hk, ".asset"), "external.usdc", hub.asset());
        _eqA(string.concat(hk, ".oracle"), address(r), hub.oracle());
        _a(string.concat(hk, ".unitOfAccount"), "external.usd", hub.unitOfAccount());
        _a(string.concat(hk, ".governorAdmin"), "roles.vaultGovernor", hub.governorAdmin());
        _hubA("feeReceiver", hub.feeReceiver());
        (address ht, uint32 ops) = hub.hookConfig();
        _a(string.concat(hk, ".hook target"), "p1.address", ht);
        _hubU("hookOps", 1, ops);
        _eqU(string.concat(hk, ".hookOps & (REPAY|LIQUIDATE)"), 0, ops & OP_REPAY_OR_LIQUIDATE);
        (uint16 sc, uint16 bc) = hub.caps();
        _eqB(string.concat(hk, " caps finite"), true, sc != 0 && bc != 0);
        _hubU("supplyCapUsdc", 1e6, AmountCap.decode(sc));
        _hubU("borrowCapUsdc", 1e6, AmountCap.decode(bc));
        _hubU("interestFeeBps", 1, hub.interestFee());
        _hubU("maxLiqDiscountBps", 1, hub.maxLiquidationDiscount());
        _hubU("liqCoolOffSec", 1, hub.liquidationCoolOffTime());
        _a(string.concat(hk, ".interestRateModel"), "irm.address", hub.interestRateModel());
        _p1Hub();
        for (uint256 c; vm.keyExistsJson(j, _k(string.concat(hk, ".collateral[", vm.toString(c), "]"))); ++c) {
            _collateral(string.concat(hk, ".collateral[", vm.toString(c), "]"));
        }
    }

    function _p1Hub() internal {
        (bool configured, uint8 flash, uint16 fee, uint32 window, uint40 pausedUntil,, uint128 limit, address receiver,) = g1.cfg(address(hub));
        _eqB(string.concat(hk, ".p1 configured"), true, configured);
        _hubU("p1.feeBps", 1, fee);
        _hubU("p1.windowSec", 1, window);
        _hubU("p1.limitUsdc6", 1, limit);
        _hubU("p1.flash", 1, flash);
        _eqA(string.concat(hk, ".p1.feeReceiver"), _addrOr0(string.concat(hk, ".p1.feeReceiver")), receiver); // null = none
        _eqB(string.concat(hk, ".p1 not paused"), true, pausedUntil <= block.timestamp);
    }

    function _collateral(string memory ck) internal {
        string memory nm = string.concat(_sym(ck), ".");
        address asset = _addr(string.concat(ck, ".asset"));
        IEVault e = IEVault(_addr(string.concat(ck, ".escrow")));
        _eqB(string.concat(nm, "escrow isProxy"), true, factory.isProxy(address(e)));
        _eqA(string.concat(nm, "escrow asset"), asset, e.asset());
        _eqA(string.concat(nm, "escrow oracle"), address(0), e.oracle());
        (address ht, uint32 ops) = e.hookConfig();
        _eqA(string.concat(nm, "escrow hook target"), escrowTarget, ht);
        _hubU("escrowHook.ops", 1, ops, string.concat(nm, "escrow hook ops"));
        _eqA(string.concat(nm, "resolvedVaults(escrow)"), asset, r.resolvedVaults(address(e)));
        if (_has(string.concat(ck, ".retired"))) _retired(nm, asset, e);
        else _live(nm, ck, asset, e);
    }

    // Retired (scripts c-reality-only.sh, sunset): oracle asset paused, both escrow caps closed (raw 1).
    function _retired(string memory nm, address asset, IEVault e) internal {
        _eqB(string.concat(nm, "retired: oracle paused"), true, o.getAssetConfig(asset).paused);
        (uint16 sc, uint16 bc) = e.caps();
        _eqU(string.concat(nm, "retired: escrow supply cap raw"), ZERO_CAP, sc);
        _eqU(string.concat(nm, "retired: escrow borrow cap raw"), ZERO_CAP, bc);
    }

    function _live(string memory nm, string memory ck, address asset, IEVault e) internal {
        string memory bk = string.concat("bands.", vm.parseJsonString(j, _k(string.concat(ck, ".band"))));
        IPoppieEulerOracle.AssetConfig memory c = o.getAssetConfig(asset);
        _eqB(string.concat(nm, "oracle configured"), true, c.configured);
        _eqB(string.concat(nm, "oracle paused"), false, c.paused);
        _u(string.concat(nm, "breakerBps"), string.concat(bk, ".breakerBps"), 1, c.circuitBreakerThreshold);
        _u(string.concat(nm, "cumCapBps"), string.concat(bk, ".cumCapBps"), 1, c.cumulativeDeviationCap);
        _eqU(string.concat(nm, "oracle asset maxPriceAge override"), 0, c.maxPriceAge);
        _eqA(string.concat(nm, "route to adapter"), address(ad), r.getConfiguredOracle(asset, usd));
        _eqA(string.concat(nm, "resolvedVaults(asset)"), address(0), r.resolvedVaults(asset));
        _u(string.concat(nm, "ltvBorrow"), string.concat(bk, ".borrowLtv"), 1, hub.LTVBorrow(address(e)));
        _u(string.concat(nm, "ltvLiq"), string.concat(bk, ".liqLtv"), 1, hub.LTVLiquidation(address(e)));
        (bool registered, uint8 dec) = ad.getBaseInfo(asset); // decimals were cross-checked against the token at registerBase
        _eqB(string.concat(nm, "adapter base registered"), true, registered);
        bool seeded = vm.parseJsonBool(j, _k(string.concat(ck, ".seeded")));
        _eqB(string.concat(nm, "seeded (oracle has a price)"), seeded, c.lastPrice != 0);
        (uint16 sc,) = e.caps();
        string memory capKey = vm.keyExistsJson(j, _k(string.concat(ck, ".capTokens"))) ? string.concat(ck, ".capTokens") : string.concat(hk, ".escrowCapTokens");
        if (seeded) _u(string.concat(nm, "escrow supply cap"), capKey, 10 ** dec, AmountCap.decode(sc));
        else _eqU(string.concat(nm, "unseeded: escrow supply cap raw"), ZERO_CAP, sc);
    }

    // -- helpers --

    function _k(string memory key) internal pure returns (string memory) {
        return string.concat(".", key);
    }

    function _addr(string memory key) internal view returns (address) {
        return vm.parseJsonAddress(j, _k(key));
    }

    function _addrOr0(string memory key) internal view returns (address) {
        return _has(key) ? _addr(key) : address(0);
    }

    function _sym(string memory ck) internal view returns (string memory) {
        return string.concat("collateral[", vm.parseJsonString(j, _k(string.concat(ck, ".symbol"))), "]");
    }

    function _has(string memory key) internal view returns (bool) {
        return vm.keyExistsJson(j, _k(key)) && keccak256(bytes(vm.parseJsonString(j, _k(key)))) != keccak256("null");
    }

    function _eq(string memory name, string memory want, string memory got) internal {
        ++n;
        if (keccak256(bytes(want)) == keccak256(bytes(got))) return;
        ++d;
        console.log(string.concat("DIFF ", name, " expected=", want, " actual=", got));
    }

    function _eqU(string memory name, uint256 want, uint256 got) internal {
        _eq(name, vm.toString(want), vm.toString(got));
    }

    function _eqA(string memory name, address want, address got) internal {
        _eq(name, vm.toString(want), vm.toString(got));
    }

    function _eqB(string memory name, bool want, bool got) internal {
        _eq(name, vm.toString(want), vm.toString(got));
    }

    function _set(string memory key) internal returns (bool ok) {
        ok = _has(key);
        if (!ok) _unset(key);
    }

    function _unset(string memory name) internal {
        ++n;
        ++u;
        console.log(string.concat("UNSET ", name));
    }

    /// @dev Expected value read from manifest `key` (times `mul`); null/missing is UNSET.
    function _u(string memory name, string memory key, uint256 mul, uint256 got) internal {
        if (_has(key)) _eqU(name, vm.parseJsonUint(j, _k(key)) * mul, got);
        else _unset(name);
    }

    function _a(string memory name, string memory key, address got) internal {
        if (_has(key)) _eqA(name, _addr(key), got);
        else _unset(name);
    }

    function _hubU(string memory field, uint256 mul, uint256 got) internal {
        _u(string.concat(hk, ".", field), string.concat(hk, ".", field), mul, got);
    }

    function _hubU(string memory field, uint256 mul, uint256 got, string memory name) internal {
        _u(name, string.concat(hk, ".", field), mul, got);
    }

    function _hubA(string memory field, address got) internal {
        _a(string.concat(hk, ".", field), string.concat(hk, ".", field), got);
    }

    /// @dev A null holder is skipped: "granted to nobody listed" is not checkable.
    function _role(string memory p, IAccessControl c, string memory role, bytes32 id) internal {
        string memory key = string.concat("roles.", p, ".", role);
        if (_has(key)) _eqB(string.concat(p, " ", role, " held by manifest holder"), true, c.hasRole(id, _addr(key)));
    }

    function _end() internal view {
        string memory s = string.concat("CHECKED ", vm.toString(n), " DIFF ", vm.toString(d), " UNSET ", vm.toString(u));
        console.log(s);
        if (d > 0 || (vm.envOr("STRICT", false) && u > 0)) revert(s);
    }
}
