// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

import {IRestakeStrategy} from "./interfaces/IRestakeStrategy.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

abstract contract RestakeStrategyBase is IRestakeStrategy, AccessControl, ReentrancyGuard {
    using SafeERC20 for IERC20;

    bytes32 public constant VAULT_ROLE = keccak256("VAULT_ROLE");

    address public immutable override asset;

    constructor(address _asset, address admin) {
        asset = _asset; // asset can be address(0) for native ETH
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    modifier onlyVault() {
        if (!hasRole(VAULT_ROLE, msg.sender)) revert Unauthorized();
        _;
    }

    // Default helpers for ERC20 transfers to and from strategy when asset is ERC20
    function _pullFromVault(uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        if (asset != address(0)) {
            IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        } else {
            // for native ETH strategies, value should be forwarded in payable functions
        }
    }

    function _pushToVault(address recipient, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        if (asset != address(0)) {
            IERC20(asset).safeTransfer(recipient, amount);
        } else {
            (bool s, ) = payable(recipient).call{value: amount}("");
            require(s, "ETH transfer failed");
        }
    }

    // Implementations must define how to handle funds on stake/unstake/claimRewards/simulateSlash
    function stake(uint256 amount) external virtual override;
    function unstake(uint256 amount) external virtual override;
    function claimRewards() external virtual override returns (uint256);
    function simulateSlash(uint256 amount) external virtual override;

    // track total managed assets for accounting by vault
    function totalManagedAssets() external view virtual override returns (uint256);

    receive() external payable {}
}


