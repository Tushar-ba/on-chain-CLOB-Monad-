// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

library OrderBookLib {
    enum OrderStatus {
        NONE,
        OPEN,
        PARTIAL,
        FILLED,
        CANCELLED
    }

    struct Order {
        uint256 id;
        address owner;
        uint256 price;
        uint256 originalAmount;
        uint256 remainingAmount;
        uint256 next;
        uint256 prev;
        uint64 createdAt;
        OrderStatus status;
    }

    struct PriceLevel {
        uint256 price;
        uint256 head;
        uint256 tail;
        uint256 totalQty;
        uint256 nextPrice;
        uint256 prevPrice;
    }

    struct OrderBook {
        mapping(uint256 => Order) orders;
        uint256 nextOrderId;
        mapping(uint256 => PriceLevel) bidLevels;
        mapping(uint256 => PriceLevel) askLevels;
        uint256 bestBidPrice;
        uint256 bestAskPrice;
        uint256 lowestAskPrice;
    }

    uint256 internal constant MAX_PRICE_LEVELS = 100;
    uint256 internal constant MAX_ORDERS_PER_MATCH = 50;

    function insertOrder(
        OrderBook storage book,
        address owner,
        uint256 price,
        uint256 amount,
        bool isBuy
    ) internal returns (uint256 orderId) {
        orderId = ++book.nextOrderId;

        Order storage order = book.orders[orderId];
        order.id = orderId;
        order.owner = owner;
        order.price = price;
        order.originalAmount = amount;
        order.remainingAmount = amount;
        order.createdAt = uint64(block.timestamp);
        order.status = OrderStatus.OPEN;

        if (isBuy) {
            _insertIntoBidLevel(book, orderId, price, amount);
        } else {
            _insertIntoAskLevel(book, orderId, price, amount);
        }
    }

    function removeOrder(
        OrderBook storage book,
        uint256 orderId,
        bool isBuy
    ) internal {
        Order storage order = book.orders[orderId];
        require(order.id != 0, "Order not found");

        uint256 price = order.price;
        uint256 remaining = order.remainingAmount;

        if (isBuy) {
            _removeFromBidLevel(book, orderId, price, remaining);
        } else {
            _removeFromAskLevel(book, orderId, price, remaining);
        }

        order.status = OrderStatus.CANCELLED;
        order.remainingAmount = 0;
    }

    function fillOrder(
        OrderBook storage book,
        uint256 orderId,
        uint256 filledAmount,
        bool isBuy
    ) internal returns (uint256 remaining) {
        Order storage order = book.orders[orderId];
        require(
            order.remainingAmount >= filledAmount,
            "Fill exceeds remaining"
        );

        order.remainingAmount -= filledAmount;
        remaining = order.remainingAmount;

        uint256 price = order.price;
        if (isBuy) {
            book.bidLevels[price].totalQty -= filledAmount;
        } else {
            book.askLevels[price].totalQty -= filledAmount;
        }

        if (remaining == 0) {
            order.status = OrderStatus.FILLED;
            if (isBuy) {
                _unlinkOrderFromBidLevel(book, orderId, price);
            } else {
                _unlinkOrderFromAskLevel(book, orderId, price);
            }
        } else {
            order.status = OrderStatus.PARTIAL;
        }
    }

    function _insertIntoBidLevel(
        OrderBook storage book,
        uint256 orderId,
        uint256 price,
        uint256 amount
    ) private {
        PriceLevel storage level = book.bidLevels[price];

        if (level.price == 0) {
            level.price = price;
            level.head = orderId;
            level.tail = orderId;
            level.totalQty = amount;

            _insertBidPriceLevel(book, price);
        } else {
            uint256 tailId = level.tail;
            book.orders[tailId].next = orderId;
            book.orders[orderId].prev = tailId;
            level.tail = orderId;
            level.totalQty += amount;
        }
    }

    function _insertBidPriceLevel(
        OrderBook storage book,
        uint256 price
    ) private {
        if (book.bestBidPrice == 0) {
            book.bestBidPrice = price;
            return;
        }

        if (price > book.bestBidPrice) {
            book.bidLevels[price].nextPrice = book.bestBidPrice;
            book.bidLevels[book.bestBidPrice].prevPrice = price;
            book.bestBidPrice = price;
            return;
        }

        uint256 currentPrice = book.bestBidPrice;
        for (uint256 i = 0; i < MAX_PRICE_LEVELS; i++) {
            uint256 nextPrice = book.bidLevels[currentPrice].nextPrice;

            if (nextPrice == 0 || price > nextPrice) {
                book.bidLevels[price].prevPrice = currentPrice;
                book.bidLevels[price].nextPrice = nextPrice;
                book.bidLevels[currentPrice].nextPrice = price;
                if (nextPrice != 0) {
                    book.bidLevels[nextPrice].prevPrice = price;
                }
                return;
            }
            currentPrice = nextPrice;
        }
    }

    function _removeFromBidLevel(
        OrderBook storage book,
        uint256 orderId,
        uint256 price,
        uint256 amount
    ) private {
        PriceLevel storage level = book.bidLevels[price];
        level.totalQty -= amount;

        _unlinkOrderFromBidLevel(book, orderId, price);
    }

    function _unlinkOrderFromBidLevel(
        OrderBook storage book,
        uint256 orderId,
        uint256 price
    ) private {
        Order storage order = book.orders[orderId];
        PriceLevel storage level = book.bidLevels[price];

        uint256 prevId = order.prev;
        uint256 nextId = order.next;

        if (prevId != 0) {
            book.orders[prevId].next = nextId;
        } else {
            level.head = nextId;
        }

        if (nextId != 0) {
            book.orders[nextId].prev = prevId;
        } else {
            level.tail = prevId;
        }

        order.prev = 0;
        order.next = 0;

        if (level.head == 0) {
            _removeBidPriceLevel(book, price);
        }
    }

    function _removeBidPriceLevel(
        OrderBook storage book,
        uint256 price
    ) private {
        PriceLevel storage level = book.bidLevels[price];
        uint256 prevPrice = level.prevPrice;
        uint256 nextPrice = level.nextPrice;

        if (prevPrice != 0) {
            book.bidLevels[prevPrice].nextPrice = nextPrice;
        } else {
            book.bestBidPrice = nextPrice;
        }

        if (nextPrice != 0) {
            book.bidLevels[nextPrice].prevPrice = prevPrice;
        }

        delete book.bidLevels[price];
    }

    function _insertIntoAskLevel(
        OrderBook storage book,
        uint256 orderId,
        uint256 price,
        uint256 amount
    ) private {
        PriceLevel storage level = book.askLevels[price];

        if (level.price == 0) {
            level.price = price;
            level.head = orderId;
            level.tail = orderId;
            level.totalQty = amount;

            _insertAskPriceLevel(book, price);
        } else {
            uint256 tailId = level.tail;
            book.orders[tailId].next = orderId;
            book.orders[orderId].prev = tailId;
            level.tail = orderId;
            level.totalQty += amount;
        }
    }

    function _insertAskPriceLevel(
        OrderBook storage book,
        uint256 price
    ) private {
        if (book.bestAskPrice == 0) {
            book.bestAskPrice = price;
            return;
        }

        if (price < book.bestAskPrice) {
            book.askLevels[price].nextPrice = book.bestAskPrice;
            book.askLevels[book.bestAskPrice].prevPrice = price;
            book.bestAskPrice = price;
            return;
        }

        uint256 currentPrice = book.bestAskPrice;
        for (uint256 i = 0; i < MAX_PRICE_LEVELS; i++) {
            uint256 nextPrice = book.askLevels[currentPrice].nextPrice;

            if (nextPrice == 0 || price < nextPrice) {
                book.askLevels[price].prevPrice = currentPrice;
                book.askLevels[price].nextPrice = nextPrice;
                book.askLevels[currentPrice].nextPrice = price;
                if (nextPrice != 0) {
                    book.askLevels[nextPrice].prevPrice = price;
                }
                return;
            }
            currentPrice = nextPrice;
        }
    }

    function _removeFromAskLevel(
        OrderBook storage book,
        uint256 orderId,
        uint256 price,
        uint256 amount
    ) private {
        PriceLevel storage level = book.askLevels[price];
        level.totalQty -= amount;

        _unlinkOrderFromAskLevel(book, orderId, price);
    }

    function _unlinkOrderFromAskLevel(
        OrderBook storage book,
        uint256 orderId,
        uint256 price
    ) private {
        Order storage order = book.orders[orderId];
        PriceLevel storage level = book.askLevels[price];

        uint256 prevId = order.prev;
        uint256 nextId = order.next;

        if (prevId != 0) {
            book.orders[prevId].next = nextId;
        } else {
            level.head = nextId;
        }

        if (nextId != 0) {
            book.orders[nextId].prev = prevId;
        } else {
            level.tail = prevId;
        }

        order.prev = 0;
        order.next = 0;

        if (level.head == 0) {
            _removeAskPriceLevel(book, price);
        }
    }

    function _removeAskPriceLevel(
        OrderBook storage book,
        uint256 price
    ) private {
        PriceLevel storage level = book.askLevels[price];
        uint256 prevPrice = level.prevPrice;
        uint256 nextPrice = level.nextPrice;

        if (prevPrice != 0) {
            book.askLevels[prevPrice].nextPrice = nextPrice;
        } else {
            book.bestAskPrice = nextPrice;
        }

        if (nextPrice != 0) {
            book.askLevels[nextPrice].prevPrice = prevPrice;
        }

        delete book.askLevels[price];
    }

    function getOrder(
        OrderBook storage book,
        uint256 orderId
    ) internal view returns (Order storage) {
        return book.orders[orderId];
    }

    function getBidLevel(
        OrderBook storage book,
        uint256 price
    ) internal view returns (PriceLevel storage) {
        return book.bidLevels[price];
    }

    function getAskLevel(
        OrderBook storage book,
        uint256 price
    ) internal view returns (PriceLevel storage) {
        return book.askLevels[price];
    }

    function getBestBid(
        OrderBook storage book
    ) internal view returns (uint256 price, uint256 orderId) {
        price = book.bestBidPrice;
        if (price != 0) {
            orderId = book.bidLevels[price].head;
        }
    }

    function getBestAsk(
        OrderBook storage book
    ) internal view returns (uint256 price, uint256 orderId) {
        price = book.bestAskPrice;
        if (price != 0) {
            orderId = book.askLevels[price].head;
        }
    }
}
