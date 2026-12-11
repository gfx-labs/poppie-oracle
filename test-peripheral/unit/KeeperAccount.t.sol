// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {PoppieEulerOracle} from "../../src/PoppieEulerOracle.sol";
import {IPoppieEulerOracle} from "../../src/interfaces/IPoppieEulerOracle.sol";
import {KeeperAccount} from "../../src/peripheral/pq/KeeperAccount.sol";
import {IKeeperVerifier, IPQVerifier} from "../../src/peripheral/pq/IKeeperVerifier.sol";
import {ECDSAVerifier} from "../../src/peripheral/pq/ECDSAVerifier.sol";
import {HybridVerifier} from "../../src/peripheral/pq/HybridVerifier.sol";
import {PrecompilePQVerifier} from "../../src/peripheral/pq/PrecompilePQVerifier.sol";

/// Stand-in for an audited ML-DSA-44 verifier. No such verifier exists on Arbitrum yet
/// (POP-110), so this one accepts exactly one (publicKey, message, signature) triple: the one in
/// the Go-generated vector, whose ML-DSA-44 signature Go verified with circl.
contract MockPQVerifier is IPQVerifier {
    bytes32 public immutable expected;
    bool public reverts;

    constructor(bytes memory pk, bytes32 msg_, bytes memory sig) {
        expected = keccak256(abi.encode(pk, msg_, sig));
    }

    function setReverts(bool r) external {
        reverts = r;
    }

    function verify(bytes calldata pk, bytes32 msg_, bytes calldata sig) external view returns (bool) {
        require(!reverts, "boom");
        return keccak256(abi.encode(pk, msg_, sig)) == expected;
    }
}

/// BEP-736-style precompile stand-in (raw input, 32-byte result).
contract MockPrecompile {
    bytes32 public immutable expected;

    constructor(bytes memory input) {
        expected = keccak256(input);
    }

    fallback(bytes calldata input) external returns (bytes memory) {
        return abi.encode(keccak256(input) == expected ? uint256(1) : uint256(0));
    }
}

abstract contract KeeperAccountBase is Test {
    struct Vector {
        uint256 chainId;
        address account;
        bytes data;
        uint256 nonce;
        uint256 deadline;
        bytes32 domainSeparator;
        bytes32 digest;
        address ecdsaSigner;
        bytes ecdsaSignature;
        bytes pqPublicKey;
        bytes pqSignature;
    }

    PoppieEulerOracle internal oracle;
    KeeperAccount internal acct;
    ECDSAVerifier internal ecdsa;
    Vector internal v;

    address internal admin = makeAddr("oracleSafe");
    uint256 internal keyPk = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80; // anvil #0, as in Go
    address internal keyAddr;
    address[] internal assets;

    function setUp() public virtual {
        _loadVector();
        vm.chainId(v.chainId);
        vm.warp(1_700_000_000);
        keyAddr = vm.addr(keyPk);
        assertEq(keyAddr, v.ecdsaSigner, "Go and Foundry agree on the test key");

        oracle = new PoppieEulerOracle(address(this), address(1), 3 days, 1 days);
        assets.push(address(0xA000));
        assets.push(address(0xA001));
        uint16[] memory cb = new uint16[](2);
        cb[0] = 1000;
        cb[1] = 1000;
        oracle.configureAssets(assets, cb, cb);
        oracle.adminSetPrice(assets[0], 1e18);
        oracle.adminSetPrice(assets[1], 2e18);

        ecdsa = new ECDSAVerifier(keyAddr);
        // Deploy at the vector's address so the Go digest applies unchanged.
        deployCodeTo(
            "KeeperAccount.sol:KeeperAccount",
            abi.encode(IPoppieEulerOracle(address(oracle)), admin, IKeeperVerifier(address(ecdsa))),
            v.account
        );
        acct = KeeperAccount(v.account);
        oracle.setKeeper(address(acct)); // the one on-chain step that moves the keeper slot
    }

    function _loadVector() internal {
        string memory j = vm.readFile("test-peripheral/fixtures/keeper_account_vector.json");
        v.chainId = vm.parseJsonUint(j, ".chainId");
        v.account = vm.parseJsonAddress(j, ".account");
        v.data = vm.parseJsonBytes(j, ".data");
        v.nonce = vm.parseJsonUint(j, ".nonce");
        v.deadline = vm.parseJsonUint(j, ".deadline");
        v.domainSeparator = vm.parseJsonBytes32(j, ".domainSeparator");
        v.digest = vm.parseJsonBytes32(j, ".digest");
        v.ecdsaSigner = vm.parseJsonAddress(j, ".ecdsaSigner");
        v.ecdsaSignature = vm.parseJsonBytes(j, ".ecdsaSignature");
        v.pqPublicKey = vm.parseJsonBytes(j, ".pqPublicKey");
        v.pqSignature = vm.parseJsonBytes(j, ".pqSignature");
    }

    function _setNonce(uint256 n) internal {
        vm.store(address(acct), bytes32(uint256(3)), bytes32(n)); // slot 3: nonce (admin, pending, verifier, nonce)
        assertEq(acct.nonce(), n);
    }

    function _push(uint128 p0, uint128 p1) internal view returns (bytes memory) {
        uint128[] memory prices = new uint128[](2);
        prices[0] = p0;
        prices[1] = p1;
        return abi.encodeCall(IPoppieEulerOracle.keeperPushPrices, (assets, prices));
    }

    function _sign(bytes memory data, uint256 n, uint256 deadline) internal view returns (bytes memory) {
        (uint8 sv, bytes32 r, bytes32 s) = vm.sign(keyPk, acct.hashExecute(data, n, deadline));
        return abi.encodePacked(r, s, sv);
    }
}

contract KeeperAccountTest is KeeperAccountBase {
    // ── Go <-> Solidity agreement ──────────────────────────────────────

    function test_goVector_digestMatches() public view {
        assertEq(acct.domainSeparator(), v.domainSeparator, "domain separator");
        assertEq(acct.hashExecute(v.data, v.nonce, v.deadline), v.digest, "digest");
    }

    function test_goVector_kmsStyleSignatureExecutes() public {
        _setNonce(v.nonce);
        address submitter = makeAddr("anySubmitter");
        vm.prank(submitter);
        acct.execute(v.data, v.nonce, v.deadline, v.ecdsaSignature);
        assertEq(acct.nonce(), v.nonce + 1);
        assertEq(oracle.getAssetConfig(assets[0]).lastPrice, 1e18);
        assertEq(oracle.getAssetConfig(assets[1]).lastPrice, 2e18);
    }

    // ── Authorisation ──────────────────────────────────────────────────

    function test_pushAndPause() public {
        bytes memory data = _push(101e16, 199e16);
        acct.execute(data, 0, block.timestamp, _sign(data, 0, block.timestamp));
        assertEq(oracle.getAssetConfig(assets[0]).lastPrice, 101e16);

        address[] memory one = new address[](1);
        one[0] = assets[1];
        bytes memory pause = abi.encodeCall(IPoppieEulerOracle.pauseAssets, (one));
        acct.execute(pause, 1, block.timestamp, _sign(pause, 1, block.timestamp));
        assertEq(acct.nonce(), 2);
    }

    function test_replay_reverts() public {
        bytes memory data = _push(1e18, 2e18);
        bytes memory sig = _sign(data, 0, block.timestamp);
        acct.execute(data, 0, block.timestamp, sig);
        vm.expectRevert(KeeperAccount.BadNonce.selector);
        acct.execute(data, 0, block.timestamp, sig);
        vm.expectRevert(KeeperAccount.BadSignature.selector); // right nonce, signature is for nonce 0
        acct.execute(data, 1, block.timestamp, sig);
    }

    function test_deadline() public {
        bytes memory data = _push(1e18, 2e18);
        uint256 d = block.timestamp + 60;
        bytes memory sig = _sign(data, 0, d);
        vm.warp(d + 1);
        vm.expectRevert(KeeperAccount.Expired.selector);
        acct.execute(data, 0, d, sig);
    }

    function test_tamperedCallOrDeadline_reverts() public {
        bytes memory data = _push(1e18, 2e18);
        bytes memory sig = _sign(data, 0, block.timestamp);
        vm.expectRevert(KeeperAccount.BadSignature.selector);
        acct.execute(_push(1e18, 21e17), 0, block.timestamp, sig);
        vm.expectRevert(KeeperAccount.BadSignature.selector);
        acct.execute(data, 0, block.timestamp + 1, sig);
    }

    function test_wrongSigner_reverts() public {
        bytes memory data = _push(1e18, 2e18);
        (uint8 sv, bytes32 r, bytes32 s) = vm.sign(0xBEEF, acct.hashExecute(data, 0, block.timestamp));
        vm.expectRevert(KeeperAccount.BadSignature.selector);
        acct.execute(data, 0, block.timestamp, abi.encodePacked(r, s, sv));
    }

    function test_highS_rejected() public {
        bytes memory data = _push(1e18, 2e18);
        (uint8 sv, bytes32 r, bytes32 s) = vm.sign(keyPk, acct.hashExecute(data, 0, block.timestamp));
        uint256 n = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;
        bytes memory malleated = abi.encodePacked(r, bytes32(n - uint256(s)), sv == 27 ? uint8(28) : uint8(27));
        vm.expectRevert(KeeperAccount.BadSignature.selector);
        acct.execute(data, 0, block.timestamp, malleated);
    }

    function test_malformedSignature_reverts() public {
        bytes memory data = _push(1e18, 2e18);
        vm.expectRevert(KeeperAccount.BadSignature.selector);
        acct.execute(data, 0, block.timestamp, hex"1234");
    }

    function test_onlyKeeperFunctions() public {
        bytes[] memory bad = new bytes[](4);
        bad[0] = abi.encodeCall(IPoppieEulerOracle.setKeeper, (address(0xdead)));
        bad[1] = abi.encodeCall(IPoppieEulerOracle.adminSetPrice, (assets[0], uint128(5e18)));
        bad[2] = abi.encodeCall(IPoppieEulerOracle.transferAdmin, (address(0xdead)));
        bad[3] = hex"00";
        for (uint256 i; i < bad.length; ++i) {
            bytes4 sel = bad[i].length >= 4 ? bytes4(bad[i]) : bytes4(0);
            bytes memory sig = _sign(bad[i], 0, block.timestamp);
            vm.expectRevert(abi.encodeWithSelector(KeeperAccount.CallNotAllowed.selector, sel));
            acct.execute(bad[i], 0, block.timestamp, sig);
        }
    }

    function test_oracleRevertBubbles_nonceKept() public {
        bytes memory data = _push(15e17, 2e18); // +50%: trips the 10% breaker
        bytes memory sig = _sign(data, 0, block.timestamp);
        vm.expectRevert(
            abi.encodeWithSelector(IPoppieEulerOracle.CircuitBreakerTriggered.selector, assets[0], 5000, 1000)
        );
        acct.execute(data, 0, block.timestamp, sig);
        assertEq(acct.nonce(), 0);
    }

    function test_crossChainReplay_rejected() public {
        bytes memory data = _push(1e18, 2e18);
        bytes memory sig = _sign(data, 0, block.timestamp);
        vm.chainId(56);
        vm.expectRevert(KeeperAccount.BadSignature.selector);
        acct.execute(data, 0, block.timestamp, sig);
    }

    // ── Admin and rotation ─────────────────────────────────────────────

    function test_rotateKey_viaSetVerifier() public {
        uint256 newPk = 0xC0FFEE;
        ECDSAVerifier next = new ECDSAVerifier(vm.addr(newPk));
        vm.expectRevert(KeeperAccount.Unauthorized.selector);
        acct.setVerifier(next);
        vm.prank(admin);
        acct.setVerifier(next);

        bytes memory data = _push(1e18, 2e18);
        bytes memory oldSig = _sign(data, 0, block.timestamp);
        vm.expectRevert(KeeperAccount.BadSignature.selector);
        acct.execute(data, 0, block.timestamp, oldSig);

        (uint8 sv, bytes32 r, bytes32 s) = vm.sign(newPk, acct.hashExecute(data, 0, block.timestamp));
        acct.execute(data, 0, block.timestamp, abi.encodePacked(r, s, sv));
        assertEq(oracle.keeper(), address(acct), "keeper address unchanged by rotation");
    }

    function test_adminTwoStep() public {
        address next = makeAddr("next");
        vm.prank(admin);
        acct.transferAdmin(next);
        assertEq(acct.admin(), admin);
        vm.expectRevert(KeeperAccount.Unauthorized.selector);
        acct.acceptAdmin();
        vm.prank(next);
        acct.acceptAdmin();
        assertEq(acct.admin(), next);
        assertEq(acct.pendingAdmin(), address(0));
    }

    function test_oracleCanRevokeAccount() public {
        oracle.setKeeper(makeAddr("plainKeeper"));
        bytes memory data = _push(1e18, 2e18);
        bytes memory sig = _sign(data, 0, block.timestamp);
        vm.expectRevert(IPoppieEulerOracle.OnlyKeeper.selector);
        acct.execute(data, 0, block.timestamp, sig);
    }

    function test_constructorZeroAddress() public {
        vm.expectRevert(KeeperAccount.ZeroAddress.selector);
        new KeeperAccount(IPoppieEulerOracle(address(oracle)), address(0), ecdsa);
        vm.expectRevert(ECDSAVerifier.ZeroAddress.selector);
        new ECDSAVerifier(address(0));
    }

    // ── Hybrid (ECDSA + ML-DSA-44) ─────────────────────────────────────

    function _hybrid(IPQVerifier pq) internal returns (HybridVerifier h) {
        h = new HybridVerifier(keyAddr, pq, v.pqPublicKey);
        vm.prank(admin);
        acct.setVerifier(h);
        _setNonce(v.nonce);
    }

    function test_hybrid_goVector_executes() public {
        HybridVerifier h = _hybrid(new MockPQVerifier(v.pqPublicKey, v.digest, v.pqSignature));
        assertEq(h.pqPublicKey(), v.pqPublicKey, "public key round-trips through code storage");
        acct.execute(v.data, v.nonce, v.deadline, abi.encode(v.ecdsaSignature, v.pqSignature));
        assertEq(acct.nonce(), v.nonce + 1);
    }

    function test_hybrid_needsBothHalves() public {
        MockPQVerifier pq = new MockPQVerifier(v.pqPublicKey, v.digest, v.pqSignature);
        _hybrid(pq);
        bytes memory badPq = bytes.concat(v.pqSignature);
        badPq[100] ^= 0x01;
        bytes memory badEc = bytes.concat(v.ecdsaSignature);
        badEc[10] ^= 0x01;

        vm.expectRevert(KeeperAccount.BadSignature.selector); // ECDSA alone
        acct.execute(v.data, v.nonce, v.deadline, v.ecdsaSignature);
        vm.expectRevert(KeeperAccount.BadSignature.selector); // bad PQ half
        acct.execute(v.data, v.nonce, v.deadline, abi.encode(v.ecdsaSignature, badPq));
        vm.expectRevert(KeeperAccount.BadSignature.selector); // bad ECDSA half
        acct.execute(v.data, v.nonce, v.deadline, abi.encode(badEc, v.pqSignature));
        vm.expectRevert(KeeperAccount.BadSignature.selector); // wrong PQ length
        acct.execute(v.data, v.nonce, v.deadline, abi.encode(v.ecdsaSignature, hex"00"));
        vm.expectRevert(KeeperAccount.BadSignature.selector); // garbage encoding
        acct.execute(
            v.data, v.nonce, v.deadline, abi.encodePacked(bytes32(uint256(1e9)), bytes32(0), bytes32(0), bytes32(0))
        );

        pq.setReverts(true); // a reverting PQ verifier is a failed check, not a bypass
        vm.expectRevert(KeeperAccount.BadSignature.selector);
        acct.execute(v.data, v.nonce, v.deadline, abi.encode(v.ecdsaSignature, v.pqSignature));
    }

    function test_hybrid_viaPrecompileAdapter() public {
        address pre = address(0x101); // BEP-736's MLDSA44VERIFY address, as a stand-in
        bytes memory input = abi.encodePacked(v.pqPublicKey, v.digest, v.pqSignature);
        vm.etch(pre, address(new MockPrecompile(input)).code);
        _hybrid(new PrecompilePQVerifier(pre));
        acct.execute(v.data, v.nonce, v.deadline, abi.encode(v.ecdsaSignature, v.pqSignature));
        assertEq(acct.nonce(), v.nonce + 1);
    }

    function test_precompileAdapter_missingPrecompile_isFalse() public {
        PrecompilePQVerifier p = new PrecompilePQVerifier(address(0x102));
        assertFalse(p.verify(v.pqPublicKey, v.digest, v.pqSignature));
    }

    function test_hybrid_rejectsBadKeyLength() public {
        vm.expectRevert(HybridVerifier.BadPublicKeyLength.selector);
        new HybridVerifier(keyAddr, IPQVerifier(address(1)), hex"01");
    }

    // ── Fuzz ───────────────────────────────────────────────────────────

    function testFuzz_randomSignature_neverAuthorises(bytes calldata sig) public {
        bytes memory data = _push(1e18, 2e18);
        vm.expectRevert(KeeperAccount.BadSignature.selector);
        acct.execute(data, 0, block.timestamp, sig);
    }
}
