// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/Ownable.sol";
import "./SpotMarket.sol";

contract OrderBookFactory is Ownable {
    mapping(address => mapping(address => address)) public getMarket;
    address[] public allMarkets;

    uint256 public defaultTickSize = 1e12;
    uint256 public defaultLotSize = 1e15;
    uint256 public defaultMakerFeeBps = 5;
    uint256 public defaultTakerFeeBps = 10;
    address public defaultFeeRecipient;

    event MarketCreated(
        address indexed baseToken,
        address indexed quoteToken,
        address indexed market,
        uint256 marketId
    );

    event DefaultsUpdated(
        uint256 tickSize,
        uint256 lotSize,
        uint256 makerFeeBps,
        uint256 takerFeeBps
    );

    constructor(address _feeRecipient) Ownable(msg.sender) {
        require(_feeRecipient != address(0), "Invalid fee recipient");
        defaultFeeRecipient = _feeRecipient;
    }

    function createMarket(
        address baseToken,
        address quoteToken
    ) external returns (address market) {
        return
            createMarketWithConfig(
                baseToken,
                quoteToken,
                defaultTickSize,
                defaultLotSize,
                defaultMakerFeeBps,
                defaultTakerFeeBps,
                defaultFeeRecipient
            );
    }

    function createMarketWithConfig(
        address baseToken,
        address quoteToken,
        uint256 tickSize,
        uint256 lotSize,
        uint256 makerFeeBps,
        uint256 takerFeeBps,
        address feeRecipient
    ) public onlyOwner returns (address market) {
        require(baseToken != address(0), "Invalid base token");
        require(quoteToken != address(0), "Invalid quote token");
        require(baseToken != quoteToken, "Tokens must differ");
        require(
            getMarket[baseToken][quoteToken] == address(0),
            "Market exists"
        );

        SpotMarket newMarket = new SpotMarket(
            baseToken,
            quoteToken,
            tickSize,
            lotSize,
            makerFeeBps,
            takerFeeBps,
            feeRecipient,
            msg.sender
        );

        market = address(newMarket);
        getMarket[baseToken][quoteToken] = market;
        allMarkets.push(market);

        emit MarketCreated(
            baseToken,
            quoteToken,
            market,
            allMarkets.length - 1
        );
    }

    function allMarketsLength() external view returns (uint256) {
        return allMarkets.length;
    }

    function getAllMarkets() external view returns (address[] memory) {
        return allMarkets;
    }

    function marketExists(
        address baseToken,
        address quoteToken
    ) external view returns (bool) {
        return getMarket[baseToken][quoteToken] != address(0);
    }

    function setDefaults(
        uint256 tickSize,
        uint256 lotSize,
        uint256 makerFeeBps,
        uint256 takerFeeBps
    ) external onlyOwner {
        require(tickSize > 0, "Invalid tick size");
        require(lotSize > 0, "Invalid lot size");
        require(makerFeeBps <= 100, "Maker fee too high");
        require(takerFeeBps <= 100, "Taker fee too high");

        defaultTickSize = tickSize;
        defaultLotSize = lotSize;
        defaultMakerFeeBps = makerFeeBps;
        defaultTakerFeeBps = takerFeeBps;

        emit DefaultsUpdated(tickSize, lotSize, makerFeeBps, takerFeeBps);
    }

    function setDefaultFeeRecipient(address _feeRecipient) external onlyOwner {
        require(_feeRecipient != address(0), "Invalid fee recipient");
        defaultFeeRecipient = _feeRecipient;
    }
}
