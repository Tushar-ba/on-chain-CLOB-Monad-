const { expect } = require("chai");
const { ethers } = require("hardhat");

describe("SpotMarket", function () {
    let factory, market;
    let baseToken, quoteToken;
    let owner, alice, bob, feeRecipient;

    const TICK_SIZE = ethers.parseEther("0.01");
    const LOT_SIZE = ethers.parseEther("0.001");

    beforeEach(async function () {
        [owner, alice, bob, feeRecipient] = await ethers.getSigners();

        const MockERC20 = await ethers.getContractFactory("MockERC20");
        baseToken = await MockERC20.deploy("Wrapped ETH", "WETH", 18);
        quoteToken = await MockERC20.deploy("USD Coin", "USDC", 18);

        const OrderBookFactory = await ethers.getContractFactory("OrderBookFactory");
        factory = await OrderBookFactory.deploy(feeRecipient.address);

        await factory.createMarketWithConfig(
            await baseToken.getAddress(),
            await quoteToken.getAddress(),
            TICK_SIZE,
            LOT_SIZE,
            5,
            10,
            feeRecipient.address
        );

        const marketAddress = await factory.getMarket(
            await baseToken.getAddress(),
            await quoteToken.getAddress()
        );
        market = await ethers.getContractAt("SpotMarket", marketAddress);

        await baseToken.mint(alice.address, ethers.parseEther("100"));
        await quoteToken.mint(alice.address, ethers.parseEther("1000000"));
        await baseToken.mint(bob.address, ethers.parseEther("100"));
        await quoteToken.mint(bob.address, ethers.parseEther("1000000"));

        await baseToken.connect(alice).approve(await market.getAddress(), ethers.MaxUint256);
        await quoteToken.connect(alice).approve(await market.getAddress(), ethers.MaxUint256);
        await baseToken.connect(bob).approve(await market.getAddress(), ethers.MaxUint256);
        await quoteToken.connect(bob).approve(await market.getAddress(), ethers.MaxUint256);
    });

    describe("Deposit/Withdraw", function () {
        it("should deposit base tokens", async function () {
            const amount = ethers.parseEther("10");
            await market.connect(alice).depositBase(amount);

            const balances = await market.getUserBalances(alice.address);
            expect(balances._baseFree).to.equal(amount);
        });

        it("should deposit quote tokens", async function () {
            const amount = ethers.parseEther("1000");
            await market.connect(alice).depositQuote(amount);

            const balances = await market.getUserBalances(alice.address);
            expect(balances._quoteFree).to.equal(amount);
        });

        it("should withdraw base tokens", async function () {
            const amount = ethers.parseEther("10");
            await market.connect(alice).depositBase(amount);
            await market.connect(alice).withdrawBase(amount);

            const balances = await market.getUserBalances(alice.address);
            expect(balances._baseFree).to.equal(0n);
        });

        it("should withdraw quote tokens", async function () {
            const amount = ethers.parseEther("1000");
            await market.connect(alice).depositQuote(amount);
            await market.connect(alice).withdrawQuote(amount);

            const balances = await market.getUserBalances(alice.address);
            expect(balances._quoteFree).to.equal(0n);
        });
    });

    describe("Limit Orders", function () {
        it("should place a resting bid order", async function () {
            await market.connect(alice).depositQuote(ethers.parseEther("5000"));

            const price = ethers.parseEther("2000");
            const amount = ethers.parseEther("1");

            const tx = await market.connect(alice).placeLimitOrder(true, price, amount);
            await tx.wait();

            const [bestBidPrice, bestBidQty] = await market.getBestBid();
            expect(bestBidPrice).to.equal(price);
            expect(bestBidQty).to.equal(amount);
        });

        it("should place a resting ask order", async function () {
            await market.connect(bob).depositBase(ethers.parseEther("10"));

            const price = ethers.parseEther("2100");
            const amount = ethers.parseEther("1");

            await market.connect(bob).placeLimitOrder(false, price, amount);

            const [bestAskPrice, bestAskQty] = await market.getBestAsk();
            expect(bestAskPrice).to.equal(price);
            expect(bestAskQty).to.equal(amount);
        });

        it("should match crossing limit orders", async function () {
            await market.connect(bob).depositBase(ethers.parseEther("10"));
            await market.connect(bob).placeLimitOrder(false, ethers.parseEther("2000"), ethers.parseEther("1"));

            await market.connect(alice).depositQuote(ethers.parseEther("5000"));

            const tx = await market.connect(alice).placeLimitOrder(true, ethers.parseEther("2000"), ethers.parseEther("1"));
            const receipt = await tx.wait();

            const tradeEvent = receipt.logs.find(log => {
                try {
                    return market.interface.parseLog(log)?.name === "Trade";
                } catch {
                    return false;
                }
            });
            expect(tradeEvent).to.not.be.undefined;

            const aliceBalances = await market.getUserBalances(alice.address);
            expect(aliceBalances._baseFree).to.equal(ethers.parseEther("1"));
        });
    });

    describe("Market Orders", function () {
        it("should execute market buy against asks", async function () {
            await market.connect(bob).depositBase(ethers.parseEther("5"));
            await market.connect(bob).placeLimitOrder(false, ethers.parseEther("2000"), ethers.parseEther("2"));
            await market.connect(bob).placeLimitOrder(false, ethers.parseEther("2010"), ethers.parseEther("2"));

            await market.connect(alice).depositQuote(ethers.parseEther("10000"));
            await market.connect(alice).placeMarketOrder(true, ethers.parseEther("3"), 10);

            const aliceBalances = await market.getUserBalances(alice.address);
            expect(aliceBalances._baseFree).to.equal(ethers.parseEther("3"));
        });

        it("should execute market sell against bids", async function () {
            await market.connect(alice).depositQuote(ethers.parseEther("50000"));
            await market.connect(alice).placeLimitOrder(true, ethers.parseEther("2000"), ethers.parseEther("2"));
            await market.connect(alice).placeLimitOrder(true, ethers.parseEther("1990"), ethers.parseEther("2"));

            await market.connect(bob).depositBase(ethers.parseEther("3"));
            await market.connect(bob).placeMarketOrder(false, ethers.parseEther("3"), 10);

            const bobBalances = await market.getUserBalances(bob.address);
            expect(bobBalances._quoteFree).to.be.gt(0n);
        });
    });

    describe("Cancel Orders", function () {
        it("should cancel bid order and release funds", async function () {
            await market.connect(alice).depositQuote(ethers.parseEther("10000"));

            const tx = await market.connect(alice).placeLimitOrder(true, ethers.parseEther("2000"), ethers.parseEther("1"));
            const receipt = await tx.wait();

            const orderEvent = receipt.logs.find(log => {
                try {
                    return market.interface.parseLog(log)?.name === "OrderPlaced";
                } catch {
                    return false;
                }
            });
            const orderId = market.interface.parseLog(orderEvent).args.orderId;

            let balances = await market.getUserBalances(alice.address);
            expect(balances._quoteReserved).to.equal(ethers.parseEther("2000"));

            await market.connect(alice).cancelOrder(orderId);

            balances = await market.getUserBalances(alice.address);
            expect(balances._quoteReserved).to.equal(0n);
            expect(balances._quoteFree).to.equal(ethers.parseEther("10000"));
        });

        it("should cancel ask order and release funds", async function () {
            await market.connect(bob).depositBase(ethers.parseEther("10"));

            const tx = await market.connect(bob).placeLimitOrder(false, ethers.parseEther("2500"), ethers.parseEther("2"));
            const receipt = await tx.wait();

            const orderEvent = receipt.logs.find(log => {
                try {
                    return market.interface.parseLog(log)?.name === "OrderPlaced";
                } catch {
                    return false;
                }
            });
            const orderId = market.interface.parseLog(orderEvent).args.orderId;

            let balances = await market.getUserBalances(bob.address);
            expect(balances._baseReserved).to.equal(ethers.parseEther("2"));

            await market.connect(bob).cancelOrder(orderId);

            balances = await market.getUserBalances(bob.address);
            expect(balances._baseReserved).to.equal(0n);
            expect(balances._baseFree).to.equal(ethers.parseEther("10"));
        });
    });

    describe("Factory", function () {
        it("should create markets", async function () {
            const count = await factory.allMarketsLength();
            expect(count).to.equal(1n);
        });

        it("should prevent duplicate markets", async function () {
            await expect(
                factory.createMarket(await baseToken.getAddress(), await quoteToken.getAddress())
            ).to.be.revertedWith("Market exists");
        });

        it("should return all markets", async function () {
            const markets = await factory.getAllMarkets();
            expect(markets.length).to.equal(1);
        });
    });

    describe("Price Level FIFO", function () {
        it("should maintain FIFO order within same price level", async function () {
            await market.connect(alice).depositBase(ethers.parseEther("5"));
            await market.connect(bob).depositBase(ethers.parseEther("5"));

            await market.connect(alice).placeLimitOrder(false, ethers.parseEther("2000"), ethers.parseEther("1"));
            await market.connect(bob).placeLimitOrder(false, ethers.parseEther("2000"), ethers.parseEther("1"));

            const buyer = (await ethers.getSigners())[4];
            await quoteToken.mint(buyer.address, ethers.parseEther("10000"));
            await quoteToken.connect(buyer).approve(await market.getAddress(), ethers.MaxUint256);
            await market.connect(buyer).depositQuote(ethers.parseEther("5000"));

            const tx = await market.connect(buyer).placeMarketOrder(true, ethers.parseEther("1"), 10);
            const receipt = await tx.wait();

            const tradeEvent = receipt.logs.find(log => {
                try {
                    return market.interface.parseLog(log)?.name === "Trade";
                } catch {
                    return false;
                }
            });
            const parsed = market.interface.parseLog(tradeEvent);
            expect(parsed.args.maker).to.equal(alice.address);
        });
    });

    describe("Spread", function () {
        it("should return correct spread", async function () {
            await market.connect(alice).depositQuote(ethers.parseEther("10000"));
            await market.connect(bob).depositBase(ethers.parseEther("10"));

            await market.connect(alice).placeLimitOrder(true, ethers.parseEther("1990"), ethers.parseEther("1"));
            await market.connect(bob).placeLimitOrder(false, ethers.parseEther("2010"), ethers.parseEther("1"));

            const [bidPrice, askPrice] = await market.getSpread();
            expect(bidPrice).to.equal(ethers.parseEther("1990"));
            expect(askPrice).to.equal(ethers.parseEther("2010"));
        });
    });
});
