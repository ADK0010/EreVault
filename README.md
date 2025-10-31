## EreVault

Non-custodial restaking protocol with an ERC4626-like vault and pluggable strategies.

### Contracts

- `src/RestakeVault.sol`: ERC20 share token vault for ETH or ERC20 assets. Supports deposits, withdrawals, redemptions, reward accounting (principal vs rewards), and role-based strategy management.
- `src/interfaces/IRestakeStrategy.sol`: Strategy interface (`stake`, `unstake`, `claimRewards`, `simulateSlash`, `asset`, `totalManagedAssets`).
- `src/RestakeStrategyBase.sol`: Abstract base with `AccessControl` and `ReentrancyGuard` for strategies.
- `src/MockStrategy.sol`: Simple in-memory strategy for testing; simulates accrual and slashing, notifies the vault.
- `src/ERC20Mock.sol`: Minimal ERC20 for local tests.

### Requirements & Design

- ERC4626-like conversions via `convertToShares` and `convertToAssets`.
- Deposits: supports native ETH (`asset == address(0)`) or ERC20.
- Roles: `STRATEGY_MANAGER` manages strategies and calls stake/unstake/harvest.
- Events: `Deposit`, `Withdraw`, `StrategyAdded`, `StrategyRemoved`, `RewardDistributed`, `Slashed`.
- Errors: explicit custom errors (e.g., `InsufficientShares()`, `ZeroAmount()`).
- Security: `ReentrancyGuard`, `AccessControl`.

### Getting Started

Prereqs: Foundry installed (`foundryup`), Git installed.

Install dependencies and build:

```shell
forge build
```

Run tests:

```shell
forge test -vv
```

Format:

```shell
forge fmt
```

### Configuration

- Solidity: 0.8.20 (see `foundry.toml`).
- Remappings: `@openzeppelin/` and `forge-std/` set in `foundry.toml`.

### Strategy Lifecycle (Mock)

1. Add strategy via `addStrategy(address)` by `STRATEGY_MANAGER`.
2. Fund strategy via `stakeIntoStrategy(address,uint256)`.
3. Accrue rewards in strategy (mock: `simulateAccrueRewards(uint256)`), then `harvest()` on vault.
4. Handle slashes (mock: `simulateAdminSlash(uint256)` or vault `reportSlashFromStrategy(uint256)`).

### Git: Initialize, Commit, Push

First-time setup (if this directory is not a git repo yet):

```bash
git init
git add .
git commit -m "feat: initialize EreVault with vault, strategy base, mock strategy"
git branch -M main
git remote add origin <YOUR_REMOTE_GIT_URL>
git push -u origin main
```

If already a git repo, just add/commit/push:

```bash
git add .
git commit -m "feat: add RestakeVault, strategies, configs"
git push
```

### Workflow for Adding More Changes

Create a new branch for your feature/fix:

```bash
git checkout -b feat/<short-description>
```

Make edits, then build and test:

```bash
forge build && forge test -vv
```

Commit and push the branch:

```bash
git add .
git commit -m "feat: <short-description>"
git push -u origin feat/<short-description>
```

Open a pull request on your remote to merge into `main`.

### Notes

- Do not commit secrets. Use `.env` locally; it is ignored by `.gitignore`.
- Build artifacts in `out/` and `cache/` are ignored by default.
