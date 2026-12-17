// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {EulerRouter} from "euler-price-oracle/EulerRouter.sol";
import {ArbAddresses} from "../script/arbitrum/ArbAddresses.sol";
import {IGenericFactory, IEVault, AmountCap} from "./EulerInterfaces.sol";
import {IPoppieEulerOracle} from "../src/interfaces/IPoppieEulerOracle.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {PoppieEulerAdapter} from "../src/PoppieEulerAdapter.sol";
import {EscrowGuard} from "../src/peripheral/capability/EscrowGuard.sol";
import {RealityIssuer} from "./issuers/RealityIssuer.sol";

/// @notice List Reality rTokens on an existing Arbitrum test instance (C, POP-98), idempotently:
///   - not configured on the oracle: configure (breaker and cumulative cap from the name's band), register the base on
///     the adapter, route rToken/USD to the adapter, create the escrow (resolved vault, hub LTVs from the band).
///     Skim block per hubs[0].escrowHook in the manifest: target null = stock hook config (address(0), ops, stage S1,
///     the launch configuration); target set = P2 (group Reality, setSkimDisabled, hook (P2, ops), stage S0).
///     Escrow supply cap: hubs[0].escrowCapTokens when seeded, 0 otherwise.
///   - configured but unseeded, with a price: adminSetPrice (equity x uiMultiplier) and open the escrow cap.
/// A name's band is its manifest collateral entry's (any hub), else hubs[0].defaultBand.
/// Names nobody can price yet (feeds not entitled, POP-84) are listed unseeded with a zero cap; rerun with a
/// price later to seed them. The keeper skips them as `unseeded` until then.
/// Env (aligned lists, from script/arbitrum/c-reality-only.sh):
///   ASSETS    rTokens
///   ESCROWS   existing escrow per rToken, or the zero address
///   PRICES18  equity price, 18 dp, or 0 (no readable feed: stays unseeded)
///   ORACLE, ADAPTER, ROUTER, HUB, P2
///   MANIFEST  default deployments/arbitrum-c.json
contract ListRealityArb is Script {
    using SafeCast for uint256;

    uint16 internal constant ZERO_CAP = 1; // AmountCap raw 1 decodes to 0 (raw 0 means "no cap")

    string internal j;
    IPoppieEulerOracle internal oracle;
    PoppieEulerAdapter internal adapter;
    EulerRouter internal router;
    IEVault internal hub;
    EscrowGuard internal p2;
    address[] internal assets;
    address[] internal escrows;
    uint256[] internal prices;
    address[] internal bandTokens; // the manifest's collateral tokens (every hub) and their bands, aligned
    string[] internal bandNames;
    address internal hookTarget; // address(0) = stock hook config, P2 not used
    uint32 internal hookOps;

    function run() external {
        require(block.chainid == ArbAddresses.CHAIN_ID, "not Arbitrum One");
        j = vm.readFile(vm.envOr("MANIFEST", string("deployments/arbitrum-c.json")));
        oracle = IPoppieEulerOracle(vm.envAddress("ORACLE"));
        adapter = PoppieEulerAdapter(vm.envAddress("ADAPTER"));
        router = EulerRouter(vm.envAddress("ROUTER"));
        hub = IEVault(vm.envAddress("HUB"));
        p2 = EscrowGuard(vm.envAddress("P2"));
        assets = vm.envAddress("ASSETS", ",");
        escrows = vm.envAddress("ESCROWS", ",");
        prices = vm.envUint("PRICES18", ",");
        require(assets.length == escrows.length && assets.length == prices.length, "list lengths");
        bandTokens = abi.decode(vm.parseJson(j, ".hubs[*].collateral[*].token"), (address[]));
        bandNames = abi.decode(vm.parseJson(j, ".hubs[*].collateral[*].band"), (string[]));
        hookTarget = _isNull(".hubs[0].escrowHook.target") ? address(0) : address(p2);
        hookOps = _u(".hubs[0].escrowHook.ops").toUint32();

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
        uint256 k;
        for (uint256 i; i < assets.length; ++i) {
            if (oracle.getAssetConfig(assets[i]).configured) continue;
            string memory b = _band(assets[i]);
            (a[k], cb[k], cc[k++]) = (assets[i], _u(string.concat(b, ".breakerBps")).toUint16(), _u(string.concat(b, ".cumCapBps")).toUint16());
        }
        oracle.configureAssets(a, cb, cc);
    }

    function _list(address a) internal returns (address e) {
        uint8 dec = RealityIssuer.decimals(a);
        adapter.registerBase(a, dec);
        router.govSetConfig(a, ArbAddresses.USD, address(adapter));
        e = IGenericFactory(ArbAddresses.EVAULT_FACTORY).createProxy(address(0), true, abi.encodePacked(a, address(0), address(0)));
        IEVault(e).setCaps(ZERO_CAP, 0); // opened by _seed
        if (hookTarget != address(0)) {
            address group = vm.parseJsonAddress(j, ".p2.groups.reality");
            p2.setEscrow(e, group);
            p2.setSkimDisabled(e, true);
        }
        IEVault(e).setHookConfig(hookTarget, hookOps); // configure first, then hook
        router.govSetResolvedVault(e, true);
        string memory b = _band(a);
        hub.setLTV(e, _u(string.concat(b, ".borrowLtv")).toUint16(), _u(string.concat(b, ".liqLtv")).toUint16(), 0);
    }

    function _seed(uint256 i) internal {
        IPoppieEulerOracle.AssetConfig memory c = oracle.getAssetConfig(assets[i]);
        if (c.lastPrice != 0 || c.paused) return; // seeded already, or paused (re-seed by hand)
        oracle.adminSetPrice(assets[i], RealityIssuer.price(assets[i], prices[i]));
        IEVault(escrows[i]).setCaps(AmountCap.encodeAmount(_u(".hubs[0].escrowCapTokens") * 10 ** RealityIssuer.decimals(assets[i])), 0);
    }

    /// @dev Manifest key of the asset's band: its collateral entry's (any hub), else hubs[0].defaultBand.
    function _band(address token) internal view returns (string memory) {
        for (uint256 i; i < bandTokens.length; ++i) {
            if (bandTokens[i] == token) return string.concat(".bands.", bandNames[i]);
        }
        return string.concat(".bands.", vm.parseJsonString(j, ".hubs[0].defaultBand"));
    }

    function _u(string memory key) internal view returns (uint256) {
        return vm.parseJsonUint(j, key);
    }

    function _isNull(string memory key) internal view returns (bool) {
        return !vm.keyExistsJson(j, key) || keccak256(bytes(vm.parseJsonString(j, key))) == keccak256("null");
    }
}
