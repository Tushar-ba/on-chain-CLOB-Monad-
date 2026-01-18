// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "@openzeppelin/contracts/utils/math/Math.sol";
import "./libraries/OrderBookLib.sol";

contract SpotMarket is ReentrancyGuard, Ownable, Pausable {
    using SafeERC20 for IERC20;
    using OrderBookLib for OrderBookLib.OrderBook;

    IERC20 public immutable baseToken;
    IERC20 public immutable quoteToken;

    OrderBookLib.OrderBook internal orderBook;

    mapping(address => uint256) public baseFree;
    mapping(address => uint256) public quoteFree;
    mapping(address => uint256) public baseReserved;
    mapping(address => uint256) public quoteReserved;

    uint256 public makerFeeBps;
    uint256 public takerFeeBps;
    address public feeRecipient;

    uint256 public tickSize;
    uint256 public lotSize;

    uint256 public constant PRICE_PRECISION = 1e18;
    uint256 public constant BPS_DENOMINATOR = 10000;
    uint256 public constant MAX_MATCHES_PER_ORDER = 50;

    event Deposit(address indexed user, address indexed token, uint256 amount);
    event Withdraw(address indexed user, address indexed token, uint256 amount);

    event OrderPlaced(
        uint256 indexed orderId,
        address indexed owner,
        bool isBuy,
        uint256 price,
        uint256 amount
    );

    event OrderCancelled(
        uint256 indexed orderId,
        address indexed owner,
        uint256 remainingAmount
    );

    event Trade(
        uint256 indexed makerOrderId,
        address indexed maker,
        address indexed taker,
        bool takerIsBuy,
        uint256 price,
        uint256 amount,
        uint256 makerFee,
        uint256 takerFee
    );

    event FeesUpdated(uint256 makerFeeBps, uint256 takerFeeBps);
    event FeeRecipientUpdated(address feeRecipient);

    constructor(
        address _baseToken,
        address _quoteToken,
        uint256 _tickSize,
        uint256 _lotSize,
        uint256 _makerFeeBps,
        uint256 _takerFeeBps,
        address _feeRecipient,
        address _owner
    ) Ownable(_owner) {
        require(_baseToken != address(0), "Invalid base token");
        require(_quoteToken != address(0), "Invalid quote token");
        require(_baseToken != _quoteToken, "Tokens must differ");
        require(_tickSize > 0, "Invalid tick size");
        require(_lotSize > 0, "Invalid lot size");
        require(_makerFeeBps <= 100, "Maker fee too high");
        require(_takerFeeBps <= 100, "Taker fee too high");
        require(_feeRecipient != address(0), "Invalid fee recipient");

        baseToken = IERC20(_baseToken);
        quoteToken = IERC20(_quoteToken);
        tickSize = _tickSize;
        lotSize = _lotSize;
        makerFeeBps = _makerFeeBps;
        takerFeeBps = _takerFeeBps;
        feeRecipient = _feeRecipient;
    }

    function depositBase(uint256 amount) external nonReentrant whenNotPaused {
        require(amount > 0, "Amount must be > 0");
        baseToken.safeTransferFrom(msg.sender, address(this), amount);
        baseFree[msg.sender] += amount;
        emit Deposit(msg.sender, address(baseToken), amount);
    }

    function depositQuote(uint256 amount) external nonReentrant whenNotPaused {
        require(amount > 0, "Amount must be > 0");
        quoteToken.safeTransferFrom(msg.sender, address(this), amount);
        quoteFree[msg.sender] += amount;
        emit Deposit(msg.sender, address(quoteToken), amount);
    }

    function withdrawBase(uint256 amount) external nonReentrant {
        require(baseFree[msg.sender] >= amount, "Insufficient free base");
        baseFree[msg.sender] -= amount;
        baseToken.safeTransfer(msg.sender, amount);
        emit Withdraw(msg.sender, address(baseToken), amount);
    }

    function withdrawQuote(uint256 amount) external nonReentrant {
        require(quoteFree[msg.sender] >= amount, "Insufficient free quote");
        quoteFree[msg.sender] -= amount;
        quoteToken.safeTransfer(msg.sender, amount);
        emit Withdraw(msg.sender, address(quoteToken), amount);
    }

    function placeLimitOrder(
        bool isBuy,
        uint256 price,
        uint256 amount
    )
        external
        nonReentrant
        whenNotPaused
        returns (uint256 orderId, uint256 filledAmount)
    {
        _validateOrder(price, amount);

        uint256 remaining = amount;

        if (isBuy) {
            remaining = _matchBuy(msg.sender, price, remaining);
        } else {
            remaining = _matchSell(msg.sender, price, remaining);
        }

        filledAmount = amount - remaining;

        if (remaining > 0) {
            orderId = _placeRestingOrder(isBuy, price, remaining);
        }
    }

    function placeMarketOrder(
        bool isBuy,
        uint256 amount,
        uint256 maxMatches
    ) external nonReentrant whenNotPaused returns (uint256 filledAmount) {
        require(amount > 0, "Amount must be > 0");
        require(amount % lotSize == 0, "Amount must be multiple of lot size");
        require(
            maxMatches > 0 && maxMatches <= MAX_MATCHES_PER_ORDER,
            "Invalid maxMatches"
        );

        uint256 remaining = amount;

        if (isBuy) {
            remaining = _matchBuyUnlimited(msg.sender, remaining, maxMatches);
        } else {
            remaining = _matchSellUnlimited(msg.sender, remaining, maxMatches);
        }

        filledAmount = amount - remaining;
        require(filledAmount > 0, "No liquidity");
    }

    function cancelOrder(uint256 orderId) external nonReentrant {
        OrderBookLib.Order storage order = orderBook.getOrder(orderId);
        require(order.owner == msg.sender, "Not order owner");
        require(
            order.status == OrderBookLib.OrderStatus.OPEN ||
                order.status == OrderBookLib.OrderStatus.PARTIAL,
            "Order not active"
        );

        uint256 remaining = order.remainingAmount;
        uint256 price = order.price;
        bool isBuy = _isBuyOrder(orderId);

        if (isBuy) {
            uint256 quoteCost = _quoteCost(remaining, price);
            quoteReserved[msg.sender] -= quoteCost;
            quoteFree[msg.sender] += quoteCost;
            orderBook.removeOrder(orderId, true);
        } else {
            baseReserved[msg.sender] -= remaining;
            baseFree[msg.sender] += remaining;
            orderBook.removeOrder(orderId, false);
        }

        emit OrderCancelled(orderId, msg.sender, remaining);
    }

    function _matchBuy(
        address taker,
        uint256 maxPrice,
        uint256 amount
    ) internal returns (uint256 remaining) {
        remaining = amount;

        for (uint256 i = 0; i < MAX_MATCHES_PER_ORDER; i++) {
            (uint256 bestAskPrice, uint256 bestAskOrderId) = orderBook
                .getBestAsk();

            if (bestAskPrice == 0 || bestAskPrice > maxPrice) break;
            if (remaining == 0) break;

            remaining = _matchAgainstOrder(
                taker,
                bestAskOrderId,
                remaining,
                true
            );
        }

        return remaining;
    }

    function _matchSell(
        address taker,
        uint256 minPrice,
        uint256 amount
    ) internal returns (uint256 remaining) {
        remaining = amount;

        for (uint256 i = 0; i < MAX_MATCHES_PER_ORDER; i++) {
            (uint256 bestBidPrice, uint256 bestBidOrderId) = orderBook
                .getBestBid();

            if (bestBidPrice == 0 || bestBidPrice < minPrice) break;
            if (remaining == 0) break;

            remaining = _matchAgainstOrder(
                taker,
                bestBidOrderId,
                remaining,
                false
            );
        }

        return remaining;
    }

    function _matchBuyUnlimited(
        address taker,
        uint256 amount,
        uint256 maxMatches
    ) internal returns (uint256 remaining) {
        remaining = amount;

        for (uint256 i = 0; i < maxMatches; i++) {
            (uint256 bestAskPrice, uint256 bestAskOrderId) = orderBook
                .getBestAsk();

            if (bestAskPrice == 0) break;
            if (remaining == 0) break;

            remaining = _matchAgainstOrder(
                taker,
                bestAskOrderId,
                remaining,
                true
            );
        }

        return remaining;
    }

    function _matchSellUnlimited(
        address taker,
        uint256 amount,
        uint256 maxMatches
    ) internal returns (uint256 remaining) {
        remaining = amount;

        for (uint256 i = 0; i < maxMatches; i++) {
            (uint256 bestBidPrice, uint256 bestBidOrderId) = orderBook
                .getBestBid();

            if (bestBidPrice == 0) break;
            if (remaining == 0) break;

            remaining = _matchAgainstOrder(
                taker,
                bestBidOrderId,
                remaining,
                false
            );
        }

        return remaining;
    }

    function _matchAgainstOrder(
        address taker,
        uint256 makerOrderId,
        uint256 takerAmount,
        bool takerIsBuy
    ) internal returns (uint256 remaining) {
        OrderBookLib.Order storage makerOrder = orderBook.getOrder(
            makerOrderId
        );
        address maker = makerOrder.owner;
        uint256 price = makerOrder.price;
        uint256 makerRemaining = makerOrder.remainingAmount;

        uint256 fillAmount = takerAmount < makerRemaining
            ? takerAmount
            : makerRemaining;
        uint256 quoteCost = _quoteCost(fillAmount, price);

        uint256 makerFee = (quoteCost * makerFeeBps) / BPS_DENOMINATOR;
        uint256 takerFee = (quoteCost * takerFeeBps) / BPS_DENOMINATOR;

        if (takerIsBuy) {
            require(
                quoteFree[taker] >= quoteCost + takerFee,
                "Insufficient quote"
            );

            quoteFree[taker] -= (quoteCost + takerFee);
            baseFree[taker] += fillAmount;

            baseReserved[maker] -= fillAmount;
            quoteFree[maker] += (quoteCost - makerFee);

            orderBook.fillOrder(makerOrderId, fillAmount, false);
        } else {
            require(baseFree[taker] >= fillAmount, "Insufficient base");

            baseFree[taker] -= fillAmount;
            quoteFree[taker] += (quoteCost - takerFee);

            quoteReserved[maker] -= quoteCost;
            baseFree[maker] += fillAmount;
            quoteFree[maker] -= makerFee;

            orderBook.fillOrder(makerOrderId, fillAmount, true);
        }

        quoteFree[feeRecipient] += (makerFee + takerFee);

        emit Trade(
            makerOrderId,
            maker,
            taker,
            takerIsBuy,
            price,
            fillAmount,
            makerFee,
            takerFee
        );

        return takerAmount - fillAmount;
    }

    function _placeRestingOrder(
        bool isBuy,
        uint256 price,
        uint256 amount
    ) internal returns (uint256 orderId) {
        if (isBuy) {
            uint256 quoteCost = _quoteCost(amount, price);
            require(quoteFree[msg.sender] >= quoteCost, "Insufficient quote");
            quoteFree[msg.sender] -= quoteCost;
            quoteReserved[msg.sender] += quoteCost;
        } else {
            require(baseFree[msg.sender] >= amount, "Insufficient base");
            baseFree[msg.sender] -= amount;
            baseReserved[msg.sender] += amount;
        }

        orderId = orderBook.insertOrder(msg.sender, price, amount, isBuy);

        emit OrderPlaced(orderId, msg.sender, isBuy, price, amount);
    }

    function _validateOrder(uint256 price, uint256 amount) internal view {
        require(price > 0, "Price must be > 0");
        require(amount > 0, "Amount must be > 0");
        require(price % tickSize == 0, "Price must be multiple of tick size");
        require(amount % lotSize == 0, "Amount must be multiple of lot size");
    }

    function _quoteCost(
        uint256 baseAmount,
        uint256 priceX18
    ) internal pure returns (uint256) {
        return Math.mulDiv(baseAmount, priceX18, PRICE_PRECISION);
    }

    function _isBuyOrder(uint256 orderId) internal view returns (bool) {
        uint256 price = orderBook.getOrder(orderId).price;
        return orderBook.getBidLevel(price).head != 0;
    }

    function getOrder(
        uint256 orderId
    )
        external
        view
        returns (
            uint256 id,
            address owner,
            uint256 price,
            uint256 originalAmount,
            uint256 remainingAmount,
            OrderBookLib.OrderStatus status
        )
    {
        OrderBookLib.Order storage order = orderBook.getOrder(orderId);
        return (
            order.id,
            order.owner,
            order.price,
            order.originalAmount,
            order.remainingAmount,
            order.status
        );
    }

    function getBestBid()
        external
        view
        returns (uint256 price, uint256 totalQty)
    {
        (price, ) = orderBook.getBestBid();
        if (price != 0) {
            totalQty = orderBook.getBidLevel(price).totalQty;
        }
    }

    function getBestAsk()
        external
        view
        returns (uint256 price, uint256 totalQty)
    {
        (price, ) = orderBook.getBestAsk();
        if (price != 0) {
            totalQty = orderBook.getAskLevel(price).totalQty;
        }
    }

    function getSpread()
        external
        view
        returns (uint256 bidPrice, uint256 askPrice)
    {
        (bidPrice, ) = orderBook.getBestBid();
        (askPrice, ) = orderBook.getBestAsk();
    }

    function getUserBalances(
        address user
    )
        external
        view
        returns (
            uint256 _baseFree,
            uint256 _baseReserved,
            uint256 _quoteFree,
            uint256 _quoteReserved
        )
    {
        return (
            baseFree[user],
            baseReserved[user],
            quoteFree[user],
            quoteReserved[user]
        );
    }

    function setFees(
        uint256 _makerFeeBps,
        uint256 _takerFeeBps
    ) external onlyOwner {
        require(_makerFeeBps <= 100, "Maker fee too high");
        require(_takerFeeBps <= 100, "Taker fee too high");
        makerFeeBps = _makerFeeBps;
        takerFeeBps = _takerFeeBps;
        emit FeesUpdated(_makerFeeBps, _takerFeeBps);
    }

    function setFeeRecipient(address _feeRecipient) external onlyOwner {
        require(_feeRecipient != address(0), "Invalid fee recipient");
        feeRecipient = _feeRecipient;
        emit FeeRecipientUpdated(_feeRecipient);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }
}
