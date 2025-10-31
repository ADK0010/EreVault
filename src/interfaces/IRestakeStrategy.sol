// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

interface IRestakeStrategy {
    // Errors
    error Unauthorized();
    error ZeroAmount();

    // Events
    event Staked(uint256 amount);
    event Unstaked(uint256 amount);
    event RewardsClaimed(uint256 amount);
    event Slashed(uint256 amount);

    // Core methods to be implemented by strategies
    function stake(uint256 amount) external;
    function unstake(uint256 amount) external;
    function claimRewards() external returns (uint256 claimed);
    function simulateSlash(uint256 amount) external;

    // View helpers
    function asset() external view returns (address);
    function totalManagedAssets() external view returns (uint256);
}


