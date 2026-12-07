// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {EulerRouter} from "euler-price-oracle/EulerRouter.sol";
import {ArbAddresses} from "../script/arbitrum/ArbAddresses.sol";
import {IGenericFactory, IEVault, AmountCap} from "./EulerInterfaces.sol";
import {IPoppieEulerOracle} from "../src/interfaces/IPoppieEulerOracle.sol";
import {PoppieEulerAdapter} from "../src/PoppieEulerAdapter.sol";
import {EscrowGuard} from "../src/peripheral/capability/EscrowGuard.sol";
import {RealityIssuer} from "./issuers/RealityIssuer.sol";

/// @notice List Reality rTokens on an existing Arbitrum test instance (C, POP-98), idempotently:
///   - not configured on the oracle: configure (breaker 20%, cumulative 30%), register the base on the adapter,
///     route rToken/USD to the adapter, create the escrow (P2 hook, group Reality, skim disabled, resolved vault,
///     hub LTV 50/60). Escrow supply cap: 10 tokens when seeded, 0 otherwise.
///   - configured but unseeded, with a price: adminSetPrice (equity x uiMultiplier) and open the escrow cap.
/// Names nobody can price yet (feeds not entitled, POP-84) are listed unseeded with a zero cap; rerun with a
/// price later to seed them. The keeper skips them as `unseeded` until then.
/// Env (aligned lists, from script/arbitrum/c-reality-only.sh):
///   ASSETS    rTokens
///   ESCROWS   existing escrow per rToken, or the zero address
///   PRICES18  equity price, 18 dp, or 0 (no readable feed: stays unseeded)
///   ORACLE, ADAPTER, ROUTER, HUB, P2
contract ListRealityArb is Script {
    uint32 internal constant ESCROW_OPS = 63; // DEPOSIT|MINT|WITHDRAW|REDEEM|TRANSFER|SKIM
    uint16 internal constant BREAKER_BPS = 2000;
    uint16 internal constant CUM_CAP_BPS = 3000;
    uint16 internal constant LTV_BORROW = 5000;
    uint16 internal constant LTV_LIQ = 6000;
    uint16 internal constant ZERO_CAP = 1; // AmountCap raw 1 decodes to 0 (raw 0 means "no cap")

    IPoppieEulerOracle internal oracle;
    PoppieEulerAdapter internal adapter;
    EulerRouter internal router;
    IEVault internal hub;
    EscrowGuard internal p2;
    address[] internal assets;
    address[] internal escrows;
    uint256[] internal prices;

    function run() external {
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One");
        oracle = IPoppieEulerOracle(vm.envAddress("ORACLE"));
        adapter = PoppieEulerAdapter(vm.envAddress("ADAPTER"));
        router = EulerRouter(vm.envAddress("ROUTER"));
        hub = IEVault(vm.envAddress("HUB"));
        p2 = EscrowGuard(vm.envAddress("P2"));
        assets = vm.envAddress("ASSETS", ",");
        escrows = vm.envAddress("ESCROWS", ",");
        prices = vm.envUint("PRICES18", ",");
        require(assets.length == escrows.length && assets.length == prices.length, "list lengths");

        vm.startBroadcast();
        (, address w,) = vm.readCallers();
        require(oracle.admin() == w && router.governor() == w, "broadcaster must hold the oracle admin and router governor");
        for (uint256 i; i < assets.length; ++i) {
            // a listed name without its escrow means a stale instance file (fork runs: pass C_JSON)
            require(escrows[i] != address(0) || !oracle.getAssetConfig(assets[i]).configured, "listed asset without its escrow");
        }
        _configureNew();
        for (uint256 i; i < assets.length; ++i) {
            if (escrows[i] == address(0)) escrows[i] = _list(assets[i]);
            if (prices[i] != 0) _seed(i);
        }
        vm.stopBroadcast();
        check();
        for (uint256 i; i < assets.length; ++i) {
            console.log("ESCROW", assets[i], escrows[i], oracle.getAssetConfig(assets[i]).lastPrice != 0);
        }
    }

    function _configureNew() internal {
        uint256 n;
        for (uint256 i; i < assets.length; ++i) {
            if (!oracle.getAssetConfig(assets[i]).configured) ++n;
        }
        if (n == 0) return;
        address[] memory a = new address[](n);
        uint16[] memory cb = new uint16[](n);
        uint16[] memory cc = new uint16[](n);
        uint256 j;
        for (uint256 i; i < assets.length; ++i) {
            if (!oracle.getAssetConfig(assets[i]).configured) (a[j], cb[j], cc[j++]) = (assets[i], BREAKER_BPS, CUM_CAP_BPS);
        }
        oracle.configureAssets(a, cb, cc);
    }

    function _list(address a) internal returns (address e) {
        uint8 dec = RealityIssuer.decimals(a);
        adapter.registerBase(a, dec);
        router.govSetConfig(a, ArbAddresses.USD, address(adapter));
        e = IGenericFactory(ArbAddresses.EVAULT_FACTORY).createProxy(address(0), true, abi.encodePacked(a, address(0), address(0)));
        IEVault(e).setCaps(ZERO_CAP, 0); // opened by _seed
        p2.setEscrow(e, RealityIssuer.P2_GROUP);
        p2.setSkimDisabled(e, true);
        IEVault(e).setHookConfig(address(p2), ESCROW_OPS); // configure first, then hook
        router.govSetResolvedVault(e, true);
        hub.setLTV(e, LTV_BORROW, LTV_LIQ, 0);
    }

    function _seed(uint256 i) internal {
        IPoppieEulerOracle.AssetConfig memory c = oracle.getAssetConfig(assets[i]);
        if (c.lastPrice != 0 || c.paused) return; // seeded already, or paused (re-seed by hand)
        oracle.adminSetPrice(assets[i], RealityIssuer.price(assets[i], prices[i]));
        IEVault(escrows[i]).setCaps(AmountCap.encode(100, uint16(RealityIssuer.decimals(assets[i])) + 1), 0); // 10 tokens
    }

    function check() public view {
        for (uint256 i; i < assets.length; ++i) {
            address a = assets[i];
            IEVault e = IEVault(escrows[i]);
            require(oracle.getAssetConfig(a).configured, "configured");
            require(e.asset() == a && e.oracle() == address(0), "escrow");
            (address ht, uint32 ops) = e.hookConfig();
            require(ht == address(p2) && ops == ESCROW_OPS, "escrow hook");
            require(p2.skimDisabled(address(e)), "skim");
            require(router.getConfiguredOracle(a, ArbAddresses.USD) == address(adapter), "route");
            require(router.resolvedVaults(a) == address(0), "asset resolved (PATH-2)");
            require(router.resolvedVaults(address(e)) == a, "escrow resolved");
            require(hub.LTVBorrow(address(e)) == LTV_BORROW && hub.LTVLiquidation(address(e)) == LTV_LIQ, "LTV");
            (uint16 supplyCap,) = e.caps();
            if (oracle.getAssetConfig(a).lastPrice != 0) {
                require(supplyCap != ZERO_CAP, "seeded escrow must be open"); // price freshness: the keeper's job
            } else {
                require(supplyCap == ZERO_CAP, "unseeded escrow must stay closed");
            }
        }
    }
}
