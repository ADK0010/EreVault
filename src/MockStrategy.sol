// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

import {RestakeStrategyBase} from "./RestakeStrategyBase.sol";
import {IRestakeStrategy} from "./interfaces/IRestakeStrategy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

interface ISlashReporter {
    function reportSlashFromStrategy(uint256 amount) external;
}

contract MockStrategy is RestakeStrategyBase {
    using SafeERC20 for IERC20;

    address public immutable vault;

    uint256 public managedPrincipal; // simulated staked balance
    uint256 public pendingRewards;   // simulated rewards to be claimed

    constructor(address _asset, address _vault, address admin) RestakeStrategyBase(_asset, admin) {
        vault = _vault;
        _grantRole(VAULT_ROLE, _vault);
    }

    // Vault-only entrypoints
    function stake(uint256 amount) external override onlyVault {
        if (amount == 0) revert ZeroAmount();
        // funds already transferred in by the vault before calling stake
        managedPrincipal += amount;
        emit Staked(amount);
    }

    function unstake(uint256 amount) external override onlyVault {
        if (amount == 0) revert ZeroAmount();
        if (amount > managedPrincipal) amount = managedPrincipal;
        managedPrincipal -= amount;
        // return funds to the vault
        if (asset == address(0)) {
            (bool s, ) = payable(vault).call{value: amount}("");
            require(s, "ETH return failed");
        } else {
            IERC20(asset).safeTransfer(vault, amount);
        }
        emit Unstaked(amount);
    }

    function claimRewards() external override onlyVault returns (uint256 claimed) {
        claimed = pendingRewards;
        if (claimed == 0) return 0;
        pendingRewards = 0;
        if (asset == address(0)) {
            (bool s, ) = payable(vault).call{value: claimed}("");
            require(s, "ETH reward send failed");
        } else {
            IERC20(asset).safeTransfer(vault, claimed);
        }
        emit RewardsClaimed(claimed);
    }

    function simulateSlash(uint256 amount) external override onlyVault {
        if (amount == 0) revert ZeroAmount();
        if (amount > managedPrincipal) amount = managedPrincipal;
        managedPrincipal -= amount;
        // notify vault so it updates accounting
        ISlashReporter(vault).reportSlashFromStrategy(amount);
        emit Slashed(amount);
    }

    // Admin helpers for tests
    function simulateAccrueRewards(uint256 amount) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (amount == 0) revert ZeroAmount();
        pendingRewards += amount;
    }

    function simulateAdminSlash(uint256 amount) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (amount == 0) revert ZeroAmount();
        if (amount > managedPrincipal) amount = managedPrincipal;
        managedPrincipal -= amount;
        ISlashReporter(vault).reportSlashFromStrategy(amount);
        emit Slashed(amount);
    }

    // Views
    function totalManagedAssets() external view override returns (uint256) {
        return managedPrincipal;
    }
}


