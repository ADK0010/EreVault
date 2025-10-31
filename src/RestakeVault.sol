// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IRestakeStrategy} from "./interfaces/IRestakeStrategy.sol";

contract RestakeVault is ERC20, AccessControl, ReentrancyGuard {
    using SafeERC20 for IERC20;
    using Math for uint256;

    // Roles
    bytes32 public constant STRATEGY_MANAGER = keccak256("STRATEGY_MANAGER");

    // Errors
    error ZeroAddress();
    error ZeroAmount();
    error InsufficientShares();
    error UnsupportedOperation();
    error StrategyExists();
    error StrategyNotFound();

    // Events
    event Deposit(address indexed caller, address indexed owner, uint256 assets, uint256 shares);
    event Withdraw(address indexed caller, address indexed receiver, address indexed owner, uint256 assets, uint256 shares);
    event StrategyAdded(address indexed strategy);
    event StrategyRemoved(address indexed strategy);
    event RewardDistributed(uint256 amount);
    event Slashed(uint256 amount);

    // Asset can be native (address(0)) or ERC20
    address public immutable asset;

    // Strategies
    address[] public strategies;
    mapping(address => bool) public isStrategy;

    // Accounting
    uint256 public totalPrincipal; // strictly user deposits minus redeemed principal
    uint256 public totalRewards;   // accumulated rewards held by vault and not yet withdrawn as rewards

    // reward distribution via cumulative per share index
    uint256 public cumulativeRewardsPerShare; // scaled by 1e18
    mapping(address => uint256) public userRewardsPerSharePaid;
    mapping(address => uint256) public accruedRewards;

    uint256 private constant SCALAR = 1e18;

    constructor(address _asset, string memory name_, string memory symbol_, address admin) ERC20(name_, symbol_) {
        asset = _asset; // address(0) means native ETH
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(STRATEGY_MANAGER, admin);
    }

    // ----- Views -----
    function totalAssets() public view returns (uint256) {
        return _vaultHeldBalance() + _totalStrategyManaged();
    }

    function _vaultHeldBalance() internal view returns (uint256) {
        if (asset == address(0)) {
            return address(this).balance;
        }
        return IERC20(asset).balanceOf(address(this));
    }

    function _totalStrategyManaged() internal view returns (uint256 sum) {
        for (uint256 i = 0; i < strategies.length; i++) {
            sum += IRestakeStrategy(strategies[i]).totalManagedAssets();
        }
    }

    function convertToShares(uint256 assets) public view returns (uint256) {
        uint256 supply = totalSupply();
        return supply == 0 ? assets : assets.mulDiv(supply, totalAssets());
    }

    function convertToAssets(uint256 shares) public view returns (uint256) {
        uint256 supply = totalSupply();
        return supply == 0 ? shares : shares.mulDiv(totalAssets(), supply);
    }

    // ----- Internal reward hooks -----
    function _updateUserRewards(address account) internal {
        uint256 paid = userRewardsPerSharePaid[account];
        uint256 delta = cumulativeRewardsPerShare - paid;
        if (delta != 0) {
            uint256 additional = (balanceOf(account) * delta) / SCALAR;
            if (additional != 0) accruedRewards[account] += additional;
            userRewardsPerSharePaid[account] = cumulativeRewardsPerShare;
        }
    }

    function _onRewardsReceived(uint256 amount) internal {
        if (amount == 0) return;
        totalRewards += amount;
        uint256 supply = totalSupply();
        if (supply != 0) {
            cumulativeRewardsPerShare += (amount * SCALAR) / supply;
        }
        emit RewardDistributed(amount);
    }

    // ----- Deposit / Withdraw -----
    function deposit(uint256 assets, address receiver) external payable nonReentrant returns (uint256 shares) {
        if (assets == 0 && msg.value == 0) revert ZeroAmount();
        if (receiver == address(0)) revert ZeroAddress();

        uint256 actualAssets;
        if (asset == address(0)) {
            // native ETH path: ignore assets param, use msg.value
            actualAssets = msg.value;
            if (actualAssets == 0) revert ZeroAmount();
        } else {
            if (assets == 0) revert ZeroAmount();
            IERC20(asset).safeTransferFrom(msg.sender, address(this), assets);
            actualAssets = assets;
        }

        shares = convertToShares(actualAssets);
        if (shares == 0) revert InsufficientShares();

        _updateUserRewards(receiver);
        _mint(receiver, shares);

        totalPrincipal += actualAssets;
        emit Deposit(msg.sender, receiver, actualAssets, shares);
    }

    function withdraw(uint256 assets, address receiver, address owner) external nonReentrant returns (uint256 shares) {
        if (receiver == address(0) || owner == address(0)) revert ZeroAddress();
        if (assets == 0) revert ZeroAmount();

        shares = convertToShares(assets);
        if (shares == 0) revert InsufficientShares();

        if (msg.sender != owner) {
            uint256 allowed = allowance(owner, msg.sender);
            if (allowed < shares) revert InsufficientShares();
            _approve(owner, msg.sender, allowed - shares);
        }

        _updateUserRewards(owner);
        _burn(owner, shares);

        // Ensure liquidity: pull from strategies if vault balance is not enough
        _ensureLiquidity(assets);

        totalPrincipal = totalPrincipal > assets ? totalPrincipal - assets : 0;
        _transferAsset(receiver, assets);

        emit Withdraw(msg.sender, receiver, owner, assets, shares);
    }

    function redeem(uint256 shares, address receiver, address owner) external nonReentrant returns (uint256 assets) {
        if (receiver == address(0) || owner == address(0)) revert ZeroAddress();
        if (shares == 0) revert ZeroAmount();

        if (msg.sender != owner) {
            uint256 allowed = allowance(owner, msg.sender);
            if (allowed < shares) revert InsufficientShares();
            _approve(owner, msg.sender, allowed - shares);
        }

        _updateUserRewards(owner);
        _burn(owner, shares);

        assets = convertToAssets(shares);
        _ensureLiquidity(assets);
        totalPrincipal = totalPrincipal > assets ? totalPrincipal - assets : 0;
        _transferAsset(receiver, assets);

        emit Withdraw(msg.sender, receiver, owner, assets, shares);
    }

    // Claim only rewards (does not affect principal or shares)
    function claimRewards(address receiver) external nonReentrant returns (uint256 amount) {
        if (receiver == address(0)) revert ZeroAddress();
        _updateUserRewards(msg.sender);
        amount = accruedRewards[msg.sender];
        if (amount == 0) return 0;
        accruedRewards[msg.sender] = 0;
        if (amount > totalRewards) amount = totalRewards;
        totalRewards -= amount;
        _ensureLiquidity(amount);
        _transferAsset(receiver, amount);
    }

    // ----- Strategy management -----
    function addStrategy(address strategy) external onlyRole(STRATEGY_MANAGER) {
        if (strategy == address(0)) revert ZeroAddress();
        if (isStrategy[strategy]) revert StrategyExists();
        isStrategy[strategy] = true;
        strategies.push(strategy);
        // give vault role on strategy if supported
        try IRestakeStrategy(strategy).asset() returns (address) {
            // best-effort; role granting handled in strategy deployment typically
        } catch {}
        emit StrategyAdded(strategy);
    }

    function removeStrategy(address strategy) external onlyRole(STRATEGY_MANAGER) {
        if (!isStrategy[strategy]) revert StrategyNotFound();
        // swap and pop
        uint256 len = strategies.length;
        for (uint256 i = 0; i < len; i++) {
            if (strategies[i] == strategy) {
                strategies[i] = strategies[len - 1];
                strategies.pop();
                break;
            }
        }
        isStrategy[strategy] = false;
        emit StrategyRemoved(strategy);
    }

    // Invest funds into a strategy
    function stakeIntoStrategy(address strategy, uint256 amount) external onlyRole(STRATEGY_MANAGER) nonReentrant {
        if (!isStrategy[strategy]) revert StrategyNotFound();
        if (amount == 0) revert ZeroAmount();
        _ensureLiquidity(amount); // pull from vault balance only
        if (asset == address(0)) {
            (bool s, ) = payable(strategy).call{value: amount}("");
            require(s, "ETH send failed");
        } else {
            IERC20(asset).safeTransfer(strategy, amount);
        }
        IRestakeStrategy(strategy).stake(amount);
    }

    // Request withdrawal from a strategy back to the vault
    function unstakeFromStrategy(address strategy, uint256 amount) external onlyRole(STRATEGY_MANAGER) nonReentrant {
        if (!isStrategy[strategy]) revert StrategyNotFound();
        IRestakeStrategy(strategy).unstake(amount);
    }

    // Harvest rewards from strategies into the vault and update accounting
    function harvest() external nonReentrant {
        uint256 beforeBal = _vaultHeldBalance();
        for (uint256 i = 0; i < strategies.length; i++) {
            uint256 claimed = IRestakeStrategy(strategies[i]).claimRewards();
            // claimed is best-effort; vault balance check is authoritative
            claimed;
        }
        uint256 afterBal = _vaultHeldBalance();
        uint256 gained = afterBal > beforeBal ? afterBal - beforeBal : 0;
        _onRewardsReceived(gained);
    }

    // Simulate a slash at the strategy level and reflect in principal if loss
    function reportSlash(uint256 amount) external nonReentrant onlyRole(STRATEGY_MANAGER) {
        // amount is loss taken at strategies; reflect against principal first, then rewards
        if (amount == 0) return;
        uint256 loss = amount;
        if (loss <= totalRewards) {
            totalRewards -= loss;
        } else {
            loss -= totalRewards;
            totalRewards = 0;
            if (loss >= totalPrincipal) {
                totalPrincipal = 0;
            } else {
                totalPrincipal -= loss;
            }
        }
        emit Slashed(amount);
    }

    // Callback for strategies to report slashes directly
    function reportSlashFromStrategy(uint256 amount) external nonReentrant {
        if (!isStrategy[msg.sender]) revert StrategyNotFound();
        if (amount == 0) return;
        uint256 loss = amount;
        if (loss <= totalRewards) {
            totalRewards -= loss;
        } else {
            loss -= totalRewards;
            totalRewards = 0;
            if (loss >= totalPrincipal) {
                totalPrincipal = 0;
            } else {
                totalPrincipal -= loss;
            }
        }
        emit Slashed(amount);
    }

    // ----- Internals -----
    function _ensureLiquidity(uint256 amount) internal {
        uint256 bal = _vaultHeldBalance();
        if (bal >= amount) return;
        uint256 shortfall = amount - bal;
        // recall from strategies proportionally best-effort
        uint256 len = strategies.length;
        for (uint256 i = 0; i < len && shortfall > 0; i++) {
            address strat = strategies[i];
            uint256 managed = IRestakeStrategy(strat).totalManagedAssets();
            uint256 toUnstake = managed < shortfall ? managed : shortfall;
            if (toUnstake > 0) {
                IRestakeStrategy(strat).unstake(toUnstake);
                shortfall -= toUnstake;
            }
        }
        // note: assumes strategies transfer back synchronously
    }

    function _transferAsset(address to, uint256 amount) internal {
        if (asset == address(0)) {
            (bool s, ) = payable(to).call{value: amount}("");
            require(s, "ETH transfer failed");
        } else {
            IERC20(asset).safeTransfer(to, amount);
        }
    }

    // Override ERC20 hooks to maintain reward indices on transfers
    function _update(address from, address to, uint256 amount) internal override {
        if (from != address(0)) _updateUserRewards(from);
        if (to != address(0)) _updateUserRewards(to);
        super._update(from, to, amount);
    }

    receive() external payable {}
}


