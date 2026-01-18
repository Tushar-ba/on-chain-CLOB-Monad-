# On-Chain Spot CLOB

A fully on-chain Central Limit Order Book (CLOB) for spot trading, optimized for Monad.

## Features

- Price-level FIFO order matching
- Token escrow with deposit/withdraw
- Crossing limit orders (immediate matching)
- Market orders with bounded execution
- Configurable maker/taker fees
- Tick size and lot size enforcement
- Factory pattern for multi-pair deployment

## Architecture

```
contracts/
├── libraries/
│   └── OrderBookLib.sol     # Price-level FIFO data structures
├── SpotMarket.sol           # Per-pair trading contract
├── OrderBookFactory.sol     # Market deployment factory
└── mocks/
    └── MockERC20.sol        # Test token
```

## Installation

```bash
npm install
```

## Configuration

Create a `.env` file:

```
PRIVATE_KEY=your_private_key_here
ETHERSCAN_API_KEY=your_api_key_here
```

## Commands

### Compile

```bash
npx hardhat compile
```

### Test

```bash
npx hardhat test
```

### Deploy to Monad Testnet

```bash
npx hardhat run scripts/deploy.js --network monadTestnet
```

### Verify Contract

```bash
npx hardhat verify --network monadTestnet <CONTRACT_ADDRESS> <CONSTRUCTOR_ARGS>
```

## Contract Overview

### OrderBookFactory

- `createMarket(base, quote)` - Deploy a new trading pair
- `getMarket(base, quote)` - Get market address for a pair
- `getAllMarkets()` - List all deployed markets

### SpotMarket

- `depositBase(amount)` / `depositQuote(amount)` - Deposit tokens
- `withdrawBase(amount)` / `withdrawQuote(amount)` - Withdraw tokens
- `placeLimitOrder(isBuy, price, amount)` - Place limit order
- `placeMarketOrder(isBuy, amount, maxMatches)` - Place market order
- `cancelOrder(orderId)` - Cancel an open order
- `getBestBid()` / `getBestAsk()` - Get top of book
- `getSpread()` - Get bid/ask prices

## Gas Usage

| Operation | Gas |
|-----------|-----|
| Create Market | ~2.2M |
| Deposit | ~85K |
| Limit Order | 140-330K |
| Market Order | 140-170K |
| Cancel Order | ~74K |

## License

MIT
