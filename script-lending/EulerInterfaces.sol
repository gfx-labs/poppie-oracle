// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

// Minimal interfaces to Euler's canonical Arbitrum deployment (EVK `IEVault`, EVC, kink IRM factory).
// Interface-only: EVK is not vendored in this repo (POP-33). Signatures mirror euler-vault-kit
// `src/EVault/IEVault.sol` and evk-periphery `IRMFactory/EulerKinkIRMFactory.sol`.

interface IGenericFactory {
    function createProxy(address desiredImplementation, bool upgradeable, bytes memory trailingData)
        external
        returns (address);
    function isProxy(address) external view returns (bool);
}

interface IKinkIRMFactory {
    function deploy(uint256 baseRate, uint256 slope1, uint256 slope2, uint32 kink) external returns (address);
}

interface IEVC {
    struct BatchItem {
        address targetContract;
        address onBehalfOfAccount;
        uint256 value;
        bytes data;
    }

    function batch(BatchItem[] calldata items) external payable;
    function enableCollateral(address account, address vault) external payable;
    function enableController(address account, address vault) external payable;
}

interface IEVault {
    // ERC-4626
    function asset() external view returns (address);
    function decimals() external view returns (uint8);
    function balanceOf(address) external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function convertToAssets(uint256) external view returns (uint256);
    function deposit(uint256 amount, address receiver) external returns (uint256);
    function withdraw(uint256 amount, address receiver, address owner) external returns (uint256);
    function redeem(uint256 amount, address receiver, address owner) external returns (uint256);
    function approve(address, uint256) external returns (bool);

    // Borrowing
    function borrow(uint256 amount, address receiver) external returns (uint256);
    function repay(uint256 amount, address receiver) external returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function totalBorrows() external view returns (uint256);
    function cash() external view returns (uint256);

    // Liquidation
    function checkLiquidation(address liquidator, address violator, address collateral)
        external
        view
        returns (uint256 maxRepay, uint256 maxYield);
    function liquidate(address violator, address collateral, uint256 repayAssets, uint256 minYieldBalance) external;

    // Risk
    function accountLiquidity(address account, bool liquidation)
        external
        view
        returns (uint256 collateralValue, uint256 liabilityValue);

    // Governance
    function governorAdmin() external view returns (address);
    function setGovernorAdmin(address) external;
    function setFeeReceiver(address) external;
    function feeReceiver() external view returns (address);
    function setLTV(address collateral, uint16 borrowLTV, uint16 liquidationLTV, uint32 rampDuration) external;
    function LTVBorrow(address collateral) external view returns (uint16);
    function LTVLiquidation(address collateral) external view returns (uint16);
    function setMaxLiquidationDiscount(uint16) external;
    function setLiquidationCoolOffTime(uint16) external;
    function setInterestRateModel(address) external;
    function setInterestFee(uint16) external;
    function setCaps(uint16 supplyCap, uint16 borrowCap) external;
    /// @dev New EVK vaults start with every operation hooked and no target, i.e. disabled.
    function setHookConfig(address target, uint32 ops) external;
    function hookConfig() external view returns (address, uint32);
    function caps() external view returns (uint16 supplyCap, uint16 borrowCap);
    function oracle() external view returns (address);
    function unitOfAccount() external view returns (address);
    function interestFee() external view returns (uint16);
    function interestRateModel() external view returns (address);
    function maxLiquidationDiscount() external view returns (uint16);
    function liquidationCoolOffTime() external view returns (uint16);
}

interface IKinkIRM {
    function baseRate() external view returns (uint256);
    function slope1() external view returns (uint256);
    function slope2() external view returns (uint256);
    function kink() external view returns (uint32);
}

/// @dev EVK AmountCap: 16 bits = mantissa (10 bits) << 6 | exponent (6 bits);
///      amount = 10^exponent * mantissa / 100. Raw 0 means "no cap".
library AmountCap {
    /// @notice Encodes `mantissa * 10^exponent / 100`. Keep mantissa in [100, 1023] for clarity.
    function encode(uint16 mantissa, uint16 exponent) internal pure returns (uint16) {
        require(mantissa < 1024 && exponent < 64, "cap encoding");
        return (mantissa << 6) | exponent;
    }

    /// @notice Raw cap for an exact `amount`: the smallest mantissa in [100, 1023] (largest exponent) that represents it.
    function encodeAmount(uint256 amount) internal pure returns (uint16) {
        uint256 x = amount * 100;
        for (uint256 e = 64; e > 0; --e) {
            uint256 p = 10 ** (e - 1);
            // forge-lint: disable-next-line(unsafe-typecast) bounded by the check
            if (x % p == 0 && x / p >= 100 && x / p < 1024) return encode(uint16(x / p), uint16(e - 1));
        }
        revert("cap not encodable");
    }

    function decode(uint16 cap) internal pure returns (uint256) {
        if (cap == 0) return type(uint256).max;
        return 10 ** (cap & 63) * (cap >> 6) / 100;
    }
}
