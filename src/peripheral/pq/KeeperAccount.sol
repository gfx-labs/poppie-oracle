// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IPoppieEulerOracle} from "../../interfaces/IPoppieEulerOracle.sol";
import {IKeeperVerifier} from "./IKeeperVerifier.sol";

/// @title KeeperAccount (POP-110), post-quantum readiness
/// @notice A minimal smart account that holds the oracle's `keeper` slot. Authority comes from a
///         signature checked by a swappable IKeeperVerifier, not from `msg.sender`, so the signing
///         scheme can move from ECDSA to hybrid ECDSA + ML-DSA-44 without changing the keeper
///         address. Any account may submit a signed call and pay its gas; the submitter has no
///         authority.
/// @dev Not deployed and not audited. Arbitrum launches with a plain KMS keeper EOA (D14); this
///      replaces it later with one `oracle.setKeeper(address(account))` from the Oracle Safe.
///      Its security is bounded by the admin: whoever can call `setVerifier` controls the keeper,
///      so the admin must be at least as strong as the verifier (see docs/pq/SafeOwners.md).
///
///      Digest: EIP-712, domain {name: "PoppieKeeperAccount", version: "1", chainId, this},
///      struct Execute(bytes32 callHash,uint256 nonce,uint256 deadline), callHash = keccak256(data).
///      Nonces are sequential: one authorised call in flight at a time, as the keeper runs today.
contract KeeperAccount {
    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant NAME_HASH = keccak256("PoppieKeeperAccount");
    bytes32 private constant VERSION_HASH = keccak256("1");
    bytes32 public constant EXECUTE_TYPEHASH = keccak256("Execute(bytes32 callHash,uint256 nonce,uint256 deadline)");

    IPoppieEulerOracle public immutable oracle;

    address public admin;
    address public pendingAdmin;
    IKeeperVerifier public verifier;
    uint256 public nonce;

    error Unauthorized();
    error ZeroAddress();
    error Expired();
    error BadNonce();
    error BadSignature();
    error CallNotAllowed(bytes4 selector);

    event Executed(uint256 indexed nonce, bytes4 indexed selector, address indexed submitter);
    event VerifierSet(address indexed verifier);
    event AdminTransferStarted(address indexed pendingAdmin);
    event AdminTransferred(address indexed admin);

    constructor(IPoppieEulerOracle oracle_, address admin_, IKeeperVerifier verifier_) {
        if (address(oracle_) == address(0) || admin_ == address(0) || address(verifier_) == address(0)) {
            revert ZeroAddress();
        }
        oracle = oracle_;
        admin = admin_;
        verifier = verifier_;
        emit AdminTransferred(admin_);
        emit VerifierSet(address(verifier_));
    }

    // ── Keeper calls ────────────────────────────────────────────────────

    /// @notice Runs `data` against the oracle if `signature` authorises it.
    /// @param data     calldata for `keeperPushPrices` or `pauseAssets`; nothing else is callable.
    /// @param nonce_   must equal `nonce`.
    /// @param deadline last valid block timestamp.
    function execute(bytes calldata data, uint256 nonce_, uint256 deadline, bytes calldata signature) external {
        if (block.timestamp > deadline) revert Expired();
        if (nonce_ != nonce) revert BadNonce();
        bytes4 sel = data.length >= 4 ? bytes4(data[:4]) : bytes4(0);
        if (sel != IPoppieEulerOracle.keeperPushPrices.selector && sel != IPoppieEulerOracle.pauseAssets.selector) {
            revert CallNotAllowed(sel);
        }
        if (!verifier.verify(hashExecute(data, nonce_, deadline), signature)) revert BadSignature();
        unchecked {
            nonce = nonce_ + 1;
        }
        (bool ok, bytes memory ret) = address(oracle).call(data);
        if (!ok) {
            // Bubble the oracle's revert so the keeper sees the real reason (and the nonce is
            // not consumed, since the whole call reverts).
            assembly ("memory-safe") {
                revert(add(ret, 0x20), mload(ret))
            }
        }
        emit Executed(nonce_, sel, msg.sender);
    }

    /// @notice The EIP-712 digest the authority key signs.
    function hashExecute(bytes calldata data, uint256 nonce_, uint256 deadline) public view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(EXECUTE_TYPEHASH, keccak256(data), nonce_, deadline));
        return keccak256(abi.encodePacked(hex"1901", domainSeparator(), structHash));
    }

    /// @notice EIP-712 domain separator for this chain and account. Computed per call, so a
    ///         chain fork cannot replay signatures across chain ids.
    function domainSeparator() public view returns (bytes32) {
        return keccak256(abi.encode(DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, block.chainid, address(this)));
    }

    // ── Admin (the Oracle Safe) ─────────────────────────────────────────

    modifier onlyAdmin() {
        if (msg.sender != admin) revert Unauthorized();
        _;
    }

    /// @notice Swap the signature scheme or rotate the key (deploy a new verifier, then call this).
    function setVerifier(IKeeperVerifier v) external onlyAdmin {
        if (address(v) == address(0)) revert ZeroAddress();
        verifier = v;
        emit VerifierSet(address(v));
    }

    function transferAdmin(address a) external onlyAdmin {
        if (a == address(0)) revert ZeroAddress();
        pendingAdmin = a;
        emit AdminTransferStarted(a);
    }

    function acceptAdmin() external {
        if (msg.sender != pendingAdmin) revert Unauthorized();
        admin = msg.sender;
        pendingAdmin = address(0);
        emit AdminTransferred(msg.sender);
    }
}
