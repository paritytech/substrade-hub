// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: © 2026 Parity Technologies
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {DLOBFactory} from "../src/DLOBFactory.sol";
import {DLOB} from "../src/DLOB.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";
import {MockXcm} from "../src/mocks/MockXcm.sol";
import {MockSystem} from "../src/mocks/MockSystem.sol";
import {TokenConfig} from "../src/types/TokenConfig.sol";

contract DLOBTest is Test {
    DLOBFactory public factory;
    DLOB public dlob;
    MockXcm public mockXcm;
    MockSystem public mockSystem;
    MockERC20 public baseToken;
    MockERC20 public quoteToken;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address charlie = address(0xC);

    uint96 constant TICK_SIZE = 1e15;
    uint96 constant MIN_ORDER_SIZE = 1e6;
    uint128 constant MAX_ORDER_SIZE = 1e24;
    uint256 constant PRECISION = 1e18;

    function setUp() public {
        mockXcm = new MockXcm();
        mockSystem = new MockSystem();
        DLOB impl = new DLOB();
        factory = new DLOBFactory(address(mockXcm), address(mockSystem), address(impl), 1);
        factory.setMinCrossChainFee(1e9); // 0.000000001 DOT (1 planck unit for testing)

        baseToken = new MockERC20("Base", "BASE");
        quoteToken = new MockERC20("Quote", "QUOTE");
        address dlobAddr = factory.createMarket(
            TokenConfig(address(baseToken), ""),
            TokenConfig(address(quoteToken), ""),
            TICK_SIZE,
            MIN_ORDER_SIZE,
            MAX_ORDER_SIZE
        );
        dlob = DLOB(payable(dlobAddr));

        // Mint tokens
        baseToken.mint(alice, 1_000_000e18);
        baseToken.mint(bob, 1_000_000e18);
        baseToken.mint(charlie, 1_000_000e18);
        quoteToken.mint(alice, 1_000_000e18);
        quoteToken.mint(bob, 1_000_000e18);
        quoteToken.mint(charlie, 1_000_000e18);

        // Approvals
        vm.prank(alice);
        baseToken.approve(address(dlob), type(uint256).max);
        vm.prank(alice);
        quoteToken.approve(address(dlob), type(uint256).max);
        vm.prank(bob);
        baseToken.approve(address(dlob), type(uint256).max);
        vm.prank(bob);
        quoteToken.approve(address(dlob), type(uint256).max);
        vm.prank(charlie);
        baseToken.approve(address(dlob), type(uint256).max);
        vm.prank(charlie);
        quoteToken.approve(address(dlob), type(uint256).max);

        // Fund accounts with DOT for cross-chain tests
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(charlie, 100 ether);
    }

    // ──────────────────── Placement Tests ─────────────────────

    function testPlaceBuyLimitOrder() public {
        vm.prank(alice);
        (uint32 orderId,) = dlob.placeLimitOrder(
            DLOB.Side.Buy,
            50e15, // price: 0.05 in PRECISION
            100e6, // amount: 100 base units
            bytes32(0),
            bytes32(0),
            0,
            0,
            false
        );

        assertEq(orderId, 1);
        DLOB.Order memory o = dlob.getOrder(orderId);
        assertEq(o.owner, alice);
        assertEq(uint8(o.side), uint8(DLOB.Side.Buy));
        assertEq(o.price, 50e15);
        assertEq(o.remainingAmount, 100e6);
        assertEq(o.originalAmount, 100e6);

        (uint96 bid, uint96 ask) = dlob.getBestPrices();
        assertEq(bid, 50e15);
        assertEq(ask, 0);
    }

    function testPlaceSellLimitOrder() public {
        vm.prank(bob);
        (uint32 orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 200e6, bytes32(0), bytes32(0), 0, 0, false);

        assertEq(orderId, 1);
        DLOB.Order memory o = dlob.getOrder(orderId);
        assertEq(o.owner, bob);
        assertEq(uint8(o.side), uint8(DLOB.Side.Sell));
        assertEq(o.remainingAmount, 200e6);

        (uint96 bid, uint96 ask) = dlob.getBestPrices();
        assertEq(bid, 0);
        assertEq(ask, 60e15);
    }

    function testPlaceCrossChainOrder() public {
        bytes32 settlement = bytes32(uint256(0xDEAD));
        vm.prank(alice);
        (uint32 orderId,) = dlob.placeLimitOrder{value: 1e9}(
            DLOB.Side.Buy,
            50e15,
            100e6,
            bytes32(uint256(1)), // originAccount
            settlement,
            1000, // destParaId
            0,
            false
        );

        assertEq(dlob.getOrderFeeReserve(orderId), 1e9);
        assertEq(dlob.getSettlementAccount(orderId), settlement);
    }

    function testRevertTickAlignment() public {
        vm.prank(alice);
        vm.expectRevert(DLOB.NotTickAligned.selector);
        dlob.placeLimitOrder(
            DLOB.Side.Buy,
            50e15 + 1, // not aligned
            100e6,
            bytes32(0),
            bytes32(0),
            0,
            0,
            false
        );
    }

    function testRevertMinSize() public {
        vm.prank(alice);
        vm.expectRevert(DLOB.BelowMinSize.selector);
        dlob.placeLimitOrder(
            DLOB.Side.Buy, 50e15, MIN_ORDER_SIZE - 1, bytes32(0), bytes32(0), 0, 0, false
        );
    }

    function testRevertMaxSize() public {
        vm.prank(alice);
        vm.expectRevert(DLOB.AboveMaxSize.selector);
        dlob.placeLimitOrder(
            DLOB.Side.Buy, 50e15, MAX_ORDER_SIZE + 1, bytes32(0), bytes32(0), 0, 0, false
        );
    }

    function testRevertSettlementAccountMismatch() public {
        vm.prank(alice);
        vm.expectRevert(DLOB.InvalidSettlementAccount.selector);
        dlob.placeLimitOrder(
            DLOB.Side.Buy,
            50e15,
            100e6,
            bytes32(0),
            bytes32(uint256(1)), // non-zero settlement with destParaId=0
            0,
            0,
            false
        );
    }

    function testRevertMissingSettlementAccount() public {
        vm.prank(alice);
        vm.expectRevert(DLOB.InvalidSettlementAccount.selector);
        dlob.placeLimitOrder{value: 1e9}(
            DLOB.Side.Buy,
            50e15,
            100e6,
            bytes32(uint256(1)),
            bytes32(0), // zero settlement with destParaId>0
            1000,
            0,
            false
        );
    }

    function testRevertInsufficientFeeReserve() public {
        vm.prank(alice);
        vm.expectRevert(DLOB.InsufficientFeeReserve.selector);
        dlob.placeLimitOrder{value: 0}(
            DLOB.Side.Buy,
            50e15,
            100e6,
            bytes32(uint256(1)),
            bytes32(uint256(0xDEAD)),
            1000,
            0,
            false
        );
    }

    function testRevertLocalOrderWithValue() public {
        vm.prank(alice);
        vm.expectRevert(DLOB.LocalOrderWithValue.selector);
        dlob.placeLimitOrder{value: 1}(
            DLOB.Side.Buy, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false
        );
    }

    function testRevertAlreadyExpired() public {
        vm.warp(1000);
        vm.prank(alice);
        vm.expectRevert(DLOB.AlreadyExpired.selector);
        dlob.placeLimitOrder(
            DLOB.Side.Buy,
            50e15,
            100e6,
            bytes32(0),
            bytes32(0),
            0,
            500, // already expired
            false
        );
    }

    function testPlaceWithExpiry() public {
        vm.warp(1000);
        vm.prank(alice);
        (uint32 orderId,) = dlob.placeLimitOrder(
            DLOB.Side.Buy, 50e15, 100e6, bytes32(0), bytes32(0), 0, 2000, false
        );

        DLOB.Order memory o = dlob.getOrder(orderId);
        assertEq(o.expireTimestamp, 2000);
    }

    // ──────────────────── Cancellation Tests ──────────────────

    function testHaltRefusesNewOrdersAndKeepsExitsOpen() public {
        vm.prank(alice);
        (uint32 resting,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(alice);
        (uint32 reduced,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 61e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        factory.setHalted(true);

        vm.prank(bob);
        vm.expectRevert(DLOB.Halted.selector);
        dlob.placeLimitOrder(DLOB.Side.Buy, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(bob);
        vm.expectRevert(DLOB.Halted.selector);
        dlob.placeMarketOrder(DLOB.Side.Buy, 100e6, type(uint96).max, 0, bytes32(0), bytes32(0), 0);

        // Exits stay open: reduce and cancel.
        vm.prank(alice);
        dlob.reduceOrder(reduced, 50e6, bytes32(0));
        assertEq(dlob.getOrder(reduced).remainingAmount, 50e6);
        vm.prank(alice);
        dlob.cancelOrder(resting, bytes32(0));
        assertEq(uint8(dlob.getOrder(resting).status), uint8(DLOB.OrderStatus.Cancelled));

        // Resuming lets orders in again.
        factory.setHalted(false);
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
    }

    function testCancelOwnOrder() public {
        vm.prank(alice);
        (uint32 orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        uint256 balBefore = baseToken.balanceOf(alice);
        vm.prank(alice);
        dlob.cancelOrder(orderId, bytes32(0));

        assertEq(baseToken.balanceOf(alice), balBefore + 100e6);
        DLOB.Order memory o = dlob.getOrder(orderId);
        assertEq(uint8(o.status), uint8(DLOB.OrderStatus.Cancelled));
        assertEq(o.remainingAmount, 0);
    }

    function testRevertCancelOthersOrder() public {
        vm.prank(alice);
        (uint32 orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(bob);
        vm.expectRevert(DLOB.NotOrderOwner.selector);
        dlob.cancelOrder(orderId, bytes32(0));
    }

    function testRevertCancelAlreadyCancelled() public {
        vm.prank(alice);
        (uint32 orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(alice);
        dlob.cancelOrder(orderId, bytes32(0));

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(DLOB.OrderNotActive.selector, orderId));
        dlob.cancelOrder(orderId, bytes32(0));
    }

    function testBatchCancel() public {
        vm.startPrank(alice);
        (uint32 id1,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        (uint32 id2,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 70e15, 200e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.stopPrank();

        uint32[] memory ids = new uint32[](2);
        ids[0] = id1;
        ids[1] = id2;

        uint256 balBefore = baseToken.balanceOf(alice);
        vm.prank(alice);
        dlob.batchCancelOrders(ids, bytes32(0));

        assertEq(baseToken.balanceOf(alice), balBefore + 300e6);
    }

    // ──────────────────── Market Order Record Tests ─────────────

    /// Cancel, reduce and batch-cancel must all refuse a market order, which never rests.
    function _assertNotCancellable(address owner, uint32 orderId) internal {
        assertEq(
            dlob.getOrder(orderId).remainingAmount, 0, "market order keeps no remaining amount"
        );

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(DLOB.OrderNotActive.selector, orderId));
        dlob.cancelOrder(orderId, bytes32(0));

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(DLOB.OrderNotActive.selector, orderId));
        dlob.reduceOrder(orderId, MIN_ORDER_SIZE, bytes32(0));

        uint32[] memory ids = new uint32[](1);
        ids[0] = orderId;
        uint256 baseBefore = baseToken.balanceOf(address(dlob));
        uint256 quoteBefore = quoteToken.balanceOf(address(dlob));
        vm.prank(owner);
        dlob.batchCancelOrders(ids, bytes32(0));
        assertEq(baseToken.balanceOf(address(dlob)), baseBefore, "batch cancel moved no base");
        assertEq(quoteToken.balanceOf(address(dlob)), quoteBefore, "batch cancel moved no quote");
    }

    function testUnfilledMarketSellCannotBeCancelled() public {
        // A resting ask puts base escrow in the market.
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 300e6, bytes32(0), bytes32(0), 0, 0, false);

        uint32 orderId = dlob.nextOrderId();
        uint256 aliceBase = baseToken.balanceOf(alice);
        vm.prank(alice);
        dlob.placeMarketOrder(DLOB.Side.Sell, 100e6, 0, 0, bytes32(0), bytes32(0), 0);

        _assertNotCancellable(alice, orderId);
        assertEq(baseToken.balanceOf(alice), aliceBase, "unfilled sell returned exactly once");
        assertEq(baseToken.balanceOf(address(dlob)), 300e6, "resting ask's escrow untouched");
    }

    function testPartlyFilledMarketSellCannotBeCancelled() public {
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 40e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(charlie);
        dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 300e6, bytes32(0), bytes32(0), 0, 0, false);

        uint32 orderId = dlob.nextOrderId();
        uint256 aliceBase = baseToken.balanceOf(alice);
        vm.prank(alice);
        uint128 filled =
            dlob.placeMarketOrder(DLOB.Side.Sell, 100e6, 0, 0, bytes32(0), bytes32(0), 0);
        assertEq(filled, 40e6);

        _assertNotCancellable(alice, orderId);
        assertEq(aliceBase - baseToken.balanceOf(alice), 40e6, "paid only the filled base");
        assertEq(baseToken.balanceOf(address(dlob)), 300e6, "resting ask's escrow untouched");
    }

    function testFilledMarketSellCannotBeCancelled() public {
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(charlie);
        dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 300e6, bytes32(0), bytes32(0), 0, 0, false);

        uint32 orderId = dlob.nextOrderId();
        vm.prank(alice);
        dlob.placeMarketOrder(DLOB.Side.Sell, 100e6, 0, 0, bytes32(0), bytes32(0), 0);

        _assertNotCancellable(alice, orderId);
        assertEq(baseToken.balanceOf(address(dlob)), 300e6, "resting ask's escrow untouched");
    }

    function testMarketBuyCannotBeCancelled() public {
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 50e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(charlie);
        dlob.placeLimitOrder(DLOB.Side.Buy, 40e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        uint32 orderId = dlob.nextOrderId();
        vm.prank(alice);
        dlob.placeMarketOrder(DLOB.Side.Buy, 100e6, type(uint96).max, 0, bytes32(0), bytes32(0), 0);

        _assertNotCancellable(alice, orderId);
    }

    function testRestingOrderStillCancellableAfterMarketOrders() public {
        vm.prank(bob);
        (uint32 restingId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 300e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(alice);
        dlob.placeMarketOrder(DLOB.Side.Buy, 100e6, type(uint96).max, 0, bytes32(0), bytes32(0), 0);

        uint256 bobBase = baseToken.balanceOf(bob);
        vm.prank(bob);
        dlob.cancelOrder(restingId, bytes32(0));
        assertEq(baseToken.balanceOf(bob) - bobBase, 200e6, "refunds the unfilled 200e6");
        assertEq(baseToken.balanceOf(address(dlob)), 0, "market holds no base afterwards");
    }

    // ──────────────────── Reduce Order Tests ─────────────────

    function testReduceLocalOrder() public {
        vm.prank(alice);
        (uint32 orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        uint256 balBefore = baseToken.balanceOf(alice);
        vm.prank(alice);
        dlob.reduceOrder(orderId, 50e6, bytes32(0));

        assertEq(baseToken.balanceOf(alice), balBefore + 50e6);
        DLOB.Order memory o = dlob.getOrder(orderId);
        assertEq(o.remainingAmount, 50e6);
    }

    function testReduceBuyRefundsEscrowDifference() public {
        // At price 0.05, 2,000,002 base escrows 100,001 quote and 1,000,001 base escrows 50,001,
        // so reducing frees 50,000 (the freed 1,000,001 rounded up on its own would be 50,001).
        uint256 aliceQuote = quoteToken.balanceOf(alice);
        vm.prank(alice);
        (uint32 orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 2e6 + 2, bytes32(0), bytes32(0), 0, 0, false);
        assertEq(aliceQuote - quoteToken.balanceOf(alice), 100_001);

        vm.prank(alice);
        dlob.reduceOrder(orderId, 1e6 + 1, bytes32(0));
        assertEq(quoteToken.balanceOf(address(dlob)), 50_001, "the remaining escrow stays");

        vm.prank(alice);
        dlob.cancelOrder(orderId, bytes32(0));
        assertEq(quoteToken.balanceOf(alice), aliceQuote, "whole escrow back, no more");
        assertEq(quoteToken.balanceOf(address(dlob)), 0);
    }

    function testFuzzReduceThenCancelReturnsExactEscrow(
        uint128 amount,
        uint128 newAmount,
        uint96 priceTicks
    ) public {
        amount = uint128(bound(amount, 2 * MIN_ORDER_SIZE, 1e15));
        newAmount = uint128(bound(newAmount, MIN_ORDER_SIZE, amount - 1));
        uint96 price = uint96(bound(priceTicks, 1, 1e6)) * TICK_SIZE;

        uint256 aliceQuote = quoteToken.balanceOf(alice);
        vm.prank(alice);
        (uint32 orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Buy, price, amount, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(alice);
        dlob.reduceOrder(orderId, newAmount, bytes32(0));
        vm.prank(alice);
        dlob.cancelOrder(orderId, bytes32(0));

        assertEq(quoteToken.balanceOf(alice), aliceQuote, "reduce plus cancel return the escrow");
        assertEq(quoteToken.balanceOf(address(dlob)), 0, "nothing left behind or overpaid");
    }

    function testReduceBelowMinCancels() public {
        vm.prank(alice);
        (uint32 orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(alice);
        dlob.reduceOrder(orderId, MIN_ORDER_SIZE / 2, bytes32(0));

        DLOB.Order memory o = dlob.getOrder(orderId);
        assertEq(uint8(o.status), uint8(DLOB.OrderStatus.Cancelled));
        assertEq(o.remainingAmount, 0);
    }

    function testRevertReduceIncrease() public {
        vm.prank(alice);
        (uint32 orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(alice);
        vm.expectRevert(DLOB.ReduceOnly.selector);
        dlob.reduceOrder(orderId, 200e6, bytes32(0));
    }

    function testRevertReduceToZero() public {
        vm.prank(alice);
        (uint32 orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(alice);
        vm.expectRevert(DLOB.ReduceToZero.selector);
        dlob.reduceOrder(orderId, 0, bytes32(0));
    }

    // ──────────────────── Matching Tests ──────────────────────

    function testExactFill() public {
        // Bob places sell at 50e15
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        // Alice places buy at 50e15 — should match
        uint256 aliceBaseBefore = baseToken.balanceOf(alice);
        uint256 bobQuoteBefore = quoteToken.balanceOf(bob);

        vm.prank(alice);
        dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        // Alice got base tokens
        assertEq(baseToken.balanceOf(alice), aliceBaseBefore + 100e6);
        // Bob got quote tokens (100e6 * 50e15 / 1e18 = 5e6)
        uint128 expectedQuote = uint128((uint256(100e6) * 50e15) / PRECISION);
        assertEq(quoteToken.balanceOf(bob), bobQuoteBefore + expectedQuote);

        // Order book should be empty
        (uint96 bid, uint96 ask) = dlob.getBestPrices();
        assertEq(bid, 0);
        assertEq(ask, 0);
    }

    function testPartialFill() public {
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 200e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(alice);
        dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        // Bob's order should have 100e6 remaining
        DLOB.Order memory bobOrder = dlob.getOrder(1);
        assertEq(bobOrder.remainingAmount, 100e6);

        // Ask should still be at 50e15
        (, uint96 ask) = dlob.getBestPrices();
        assertEq(ask, 50e15);
    }

    function testNoMatchPositiveSpread() public {
        vm.prank(alice);
        dlob.placeLimitOrder(DLOB.Side.Buy, 40e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        // Both should rest
        (uint96 bid, uint96 ask) = dlob.getBestPrices();
        assertEq(bid, 40e15);
        assertEq(ask, 50e15);
    }

    function testPriceTimePriority() public {
        // Two sells at the same price
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(charlie);
        dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        // Buy 100 — should fill Bob first (FIFO)
        uint256 bobQuoteBefore = quoteToken.balanceOf(bob);
        uint256 charlieQuoteBefore = quoteToken.balanceOf(charlie);

        vm.prank(alice);
        dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        uint128 expectedQuote = uint128((uint256(100e6) * 50e15) / PRECISION);
        assertEq(quoteToken.balanceOf(bob), bobQuoteBefore + expectedQuote);
        assertEq(quoteToken.balanceOf(charlie), charlieQuoteBefore); // Charlie untouched
    }

    function testSelfTradeCancelsRestingOrder() public {
        vm.prank(alice);
        (uint32 sellId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        uint256 aliceBase = baseToken.balanceOf(alice);

        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(dlob));
        emit DLOB.OrderCancelled(sellId, 100e6, 0);
        (uint32 buyId,) =
            dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        assertEq(uint8(dlob.getOrder(sellId).status), uint8(DLOB.OrderStatus.Cancelled));
        assertEq(dlob.getOrder(sellId).remainingAmount, 0);
        assertEq(
            baseToken.balanceOf(alice), aliceBase + 100e6, "the resting sell's escrow is refunded"
        );
        assertEq(dlob.getOrder(buyId).remainingAmount, 100e6, "the buy rests in full");
        (uint96 bestBid, uint96 bestAsk) = dlob.getBestPrices();
        assertEq(bestBid, 50e15);
        assertEq(bestAsk, 0, "the cancelled sell's level is gone");
    }

    function testSelfTradeCancelsThenFillsTheNextOrder() public {
        vm.prank(alice);
        (uint32 ownId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(charlie);
        dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        uint256 charlieQuote = quoteToken.balanceOf(charlie);

        vm.prank(alice);
        (uint32 buyId,) =
            dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        assertEq(uint8(dlob.getOrder(ownId).status), uint8(DLOB.OrderStatus.Cancelled));
        assertEq(dlob.getOrder(buyId).remainingAmount, 0, "the buy filled against charlie");
        assertEq(quoteToken.balanceOf(charlie), charlieQuote + uint256(100e6) * 50e15 / PRECISION);
    }

    function testSelfTradeKeepsOrdersFromAnotherOriginAccount() public {
        vm.prank(alice);
        (uint32 sellId,) = dlob.placeLimitOrder(
            DLOB.Side.Sell, 50e15, 100e6, bytes32(uint256(1)), bytes32(0), 0, 0, false
        );
        vm.prank(alice);
        dlob.placeLimitOrder(
            DLOB.Side.Buy, 50e15, 100e6, bytes32(uint256(2)), bytes32(0), 0, 0, false
        );
        assertEq(uint8(dlob.getOrder(sellId).status), uint8(DLOB.OrderStatus.Active));
        assertEq(dlob.getOrder(sellId).remainingAmount, 0, "the sell filled");
    }

    function testSelfTradeCancelsForMarketOrders() public {
        vm.prank(alice);
        (uint32 sellId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(alice);
        uint128 filled =
            dlob.placeMarketOrder(DLOB.Side.Buy, 100e6, 50e15, 0, bytes32(0), bytes32(0), 0);

        assertEq(filled, 0, "nothing else to fill");
        assertEq(uint8(dlob.getOrder(sellId).status), uint8(DLOB.OrderStatus.Cancelled));
    }

    function testSelfTradeCancelsCountTowardTheBudget() public {
        for (uint256 i; i < LOCAL_FILLS_PER_TX; i++) {
            vm.prank(alice);
            dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 10e6, bytes32(0), bytes32(0), 0, 0, false);
        }
        vm.prank(bob);
        (uint32 bobId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 10e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(alice);
        (, uint128 returned) =
            dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 10e6, bytes32(0), bytes32(0), 0, 0, false);

        assertEq(returned, 10e6, "the budget ran out on alice's own orders, so the buy came back");
        assertEq(dlob.getOrder(bobId).remainingAmount, 10e6, "bob's order is still resting");
    }

    function testPostOnlyRests() public {
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(alice);
        (uint32 buyId, uint128 returned) =
            dlob.placeLimitOrder(DLOB.Side.Buy, 59e15, 100e6, bytes32(0), bytes32(0), 0, 0, true);

        assertEq(returned, 0);
        assertEq(dlob.getOrder(buyId).remainingAmount, 100e6, "the buy rests below the best ask");
    }

    function testPostOnlyRestsOnAnEmptyBook() public {
        vm.prank(alice);
        (uint32 sellId,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, true);
        assertEq(dlob.getOrder(sellId).remainingAmount, 100e6);
    }

    function testPostOnlyRevertsWhenItWouldCross() public {
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Buy, 40e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.startPrank(alice);
        vm.expectRevert(DLOB.PostOnlyWouldCross.selector);
        dlob.placeLimitOrder(DLOB.Side.Buy, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, true);
        vm.expectRevert(DLOB.PostOnlyWouldCross.selector);
        dlob.placeLimitOrder(DLOB.Side.Sell, 40e15, 100e6, bytes32(0), bytes32(0), 0, 0, true);
        vm.stopPrank();
    }

    function testPostOnlyTreatsAnUnremovedExpiredBestAsLive() public {
        vm.warp(1000);
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 60e15, 100e6, bytes32(0), bytes32(0), 0, 1500, false);
        vm.warp(2000);

        vm.prank(alice);
        vm.expectRevert(DLOB.PostOnlyWouldCross.selector);
        dlob.placeLimitOrder(DLOB.Side.Buy, 60e15, 100e6, bytes32(0), bytes32(0), 0, 0, true);
    }

    function testExpiredOrderSkippedDuringMatching() public {
        vm.warp(1000);

        // Bob places sell that expires at 1500
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 1500, false);

        // Charlie places sell at same price, no expiry
        vm.prank(charlie);
        dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        // Warp past Bob's expiry
        vm.warp(2000);

        // Alice buys — should skip Bob (expired) and fill against Charlie
        uint256 charlieQuoteBefore = quoteToken.balanceOf(charlie);
        vm.prank(alice);
        dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        uint128 expectedQuote = uint128((uint256(100e6) * 50e15) / PRECISION);
        assertEq(quoteToken.balanceOf(charlie), charlieQuoteBefore + expectedQuote);

        // Bob's order should be cancelled (expired during matching)
        DLOB.Order memory bobOrder = dlob.getOrder(1);
        assertEq(uint8(bobOrder.status), uint8(DLOB.OrderStatus.Cancelled));
    }

    // ──────────────────── Expired Order Backlog Tests ─────────────

    uint256 constant LOCAL_FILLS_PER_TX = 6; // MATCH_BUDGET (12) / FILL_COST (2); a cleanup costs FILL_COST

    /// Charlie rests `n` minimum-size asks at `price`, all expiring at `expiry`; returns the first id.
    function _expiringAsks(uint256 n, uint96 price, uint64 expiry) internal returns (uint32 first) {
        first = dlob.nextOrderId();
        for (uint256 i = 0; i < n; i++) {
            vm.prank(charlie);
            dlob.placeLimitOrder(
                DLOB.Side.Sell, price, MIN_ORDER_SIZE, bytes32(0), bytes32(0), 0, expiry, false
            );
        }
    }

    function _countCancelled(uint32 first, uint256 n) internal view returns (uint256 cancelled) {
        for (uint32 id = first; id < first + n; id++) {
            if (dlob.getOrder(id).status == DLOB.OrderStatus.Cancelled) cancelled++;
        }
    }

    function testExpiredCleanupCountsTowardFillCap() public {
        // More expired orders than one cap, few enough for the second transaction to finish them.
        uint256 expired = LOCAL_FILLS_PER_TX + 4;
        vm.warp(1000);
        uint32 first = _expiringAsks(expired, 50e15, 1500);
        vm.prank(bob); // live liquidity behind the expired level
        dlob.placeLimitOrder(DLOB.Side.Sell, 51e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.warp(2000);

        // The first taker transaction does at most LOCAL_FILLS_PER_TX units of work: here, all expiries.
        vm.prank(alice);
        uint128 filled = dlob.placeMarketOrder(
            DLOB.Side.Buy, 10e6, type(uint96).max, 0, bytes32(0), bytes32(0), 0
        );
        assertEq(filled, 0, "the budget is spent on expired orders");
        assertEq(
            _countCancelled(first, expired), LOCAL_FILLS_PER_TX, "exactly the budget is cleaned up"
        );

        // The next one finishes the cleanup and reaches the live ask.
        vm.prank(alice);
        filled = dlob.placeMarketOrder(
            DLOB.Side.Buy, 10e6, type(uint96).max, 0, bytes32(0), bytes32(0), 0
        );
        assertEq(filled, 10e6, "fills once the backlog is gone");
        assertEq(_countCancelled(first, expired), expired);
    }

    function testLargeExpiredBacklogStaysBoundedPerTransaction() public {
        vm.warp(1000);
        uint32 first = _expiringAsks(400, 50e15, 1500);
        vm.warp(2000);

        vm.prank(alice);
        dlob.placeMarketOrder(DLOB.Side.Buy, 10e6, type(uint96).max, 0, bytes32(0), bytes32(0), 0);
        assertEq(
            _countCancelled(first, 400), LOCAL_FILLS_PER_TX, "one transaction, one budget of work"
        );
    }

    function testPurgeExpiredRemovesOnlyExpiredOrders() public {
        vm.warp(1000);
        uint32 first = _expiringAsks(3, 50e15, 1500);
        vm.prank(bob);
        (uint32 live,) =
            dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 7e6, bytes32(0), bytes32(0), 0, 0, false);
        _expiringAsks(2, 50e15, 1500);
        vm.warp(2000);

        uint256 charlieBase = baseToken.balanceOf(charlie);
        vm.prank(alice); // anyone can purge
        assertEq(dlob.purgeExpired(DLOB.Side.Sell, 50e15, 2), 2, "examines at most maxOrders");
        vm.prank(alice);
        assertEq(dlob.purgeExpired(DLOB.Side.Sell, 50e15, 100), 3, "skips the live order");

        assertEq(_countCancelled(first, 6), 5, "every expired order removed");
        assertEq(uint8(dlob.getOrder(live).status), uint8(DLOB.OrderStatus.Active));
        assertEq(baseToken.balanceOf(charlie) - charlieBase, 5 * MIN_ORDER_SIZE, "owners refunded");
        assertEq(dlob.getDepthAtPrice(DLOB.Side.Sell, 50e15), 7e6, "only the live order remains");
    }

    function testPurgeExpiredRemovesEmptyLevel() public {
        vm.warp(1000);
        _expiringAsks(4, 50e15, 1500);
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 52e15, 10e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.warp(2000);

        dlob.purgeExpired(DLOB.Side.Sell, 50e15, 100);
        assertEq(dlob.getDepthAtPrice(DLOB.Side.Sell, 50e15), 0);
        (, uint96 bestAsk) = dlob.getBestPrices();
        assertEq(bestAsk, 52e15, "best ask moves past the purged level");
    }

    function testPurgeExpiredUnknownLevelIsNoop() public {
        assertEq(dlob.purgeExpired(DLOB.Side.Buy, 50e15, 10), 0);
    }

    // ──────────────────── View Tests ──────────────────────────

    // ──────────────────── Orders by owner ─────────────────────

    function _rest(address who, uint96 price) internal returns (uint32 orderId) {
        vm.prank(who);
        (orderId,) =
            dlob.placeLimitOrder(DLOB.Side.Buy, price, 100e6, bytes32(0), bytes32(0), 0, 0, false);
    }

    /// @dev The ids of a `getOrdersByOwner` page, newest first.
    function _page(address owner, uint32 olderThan) internal view returns (uint32[] memory ids) {
        uint256 packed = dlob.getOrdersByOwner(owner, olderThan);
        uint256 n;
        for (uint256 p = packed; p != 0; p >>= 32) {
            n++;
        }
        ids = new uint32[](n);
        for (uint256 i = n; i > 0; i--) {
            ids[i - 1] = uint32(packed);
            packed >>= 32;
        }
    }

    function testOrdersByOwnerListsRestedOrdersNewestFirst() public {
        uint32 first = _rest(alice, 50e15);
        _rest(bob, 51e15);
        uint32 second = _rest(alice, 52e15);

        uint32[] memory ids = _page(alice, 0);
        assertEq(ids.length, 2);
        assertEq(ids[0], second);
        assertEq(ids[1], first);
        assertEq(_page(charlie, 0).length, 0);
    }

    function testOrdersByOwnerIgnoresOtherAccountsOrders() public {
        uint32 mine = _rest(alice, 50e15);
        for (uint96 i = 0; i < 20; i++) {
            _rest(bob, 40e15 + i * TICK_SIZE);
            vm.prank(bob);
            dlob.placeMarketOrder(DLOB.Side.Sell, 1e6, 60e15, 0, bytes32(0), bytes32(0), 0);
        }

        uint32[] memory ids = _page(alice, 0);
        assertEq(ids.length, 1);
        assertEq(ids[0], mine);
    }

    function testOrdersByOwnerPages() public {
        uint32 first;
        for (uint96 i = 0; i < 19; i++) {
            uint32 id = _rest(alice, 40e15 + i * TICK_SIZE);
            if (i == 0) first = id;
        }

        uint32[] memory page1 = _page(alice, 0);
        uint32[] memory page2 = _page(alice, page1[7]);
        uint32[] memory page3 = _page(alice, page2[7]);
        assertEq(page1.length, 8);
        assertEq(page2.length, 8);
        assertEq(page3.length, 3);
        assertEq(page1[0], first + 18);
        assertEq(page2[0], first + 10);
        assertEq(page3[2], first);
        assertEq(_page(alice, first).length, 0);
    }

    function testOrdersByOwnerSkipsOrdersThatNeverRested() public {
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        vm.prank(alice);
        dlob.placeMarketOrder(DLOB.Side.Buy, 10e6, 50e15, 0, bytes32(0), bytes32(0), 0);
        vm.prank(alice);
        dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 10e6, bytes32(0), bytes32(0), 0, 0, false);
        assertEq(_page(alice, 0).length, 0);

        vm.prank(alice);
        (uint32 partlyFilled,) =
            dlob.placeLimitOrder(DLOB.Side.Buy, 50e15, 200e6, bytes32(0), bytes32(0), 0, 0, false);
        uint32[] memory ids = _page(alice, 0);
        assertEq(ids.length, 1);
        assertEq(ids[0], partlyFilled);
    }

    function testOrdersByOwnerKeepsCancelledAndFilledOrders() public {
        uint32 cancelled = _rest(alice, 50e15);
        uint32 filled = _rest(alice, 51e15);
        vm.prank(alice);
        dlob.cancelOrder(cancelled, bytes32(0));
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 51e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        uint32[] memory ids = _page(alice, 0);
        assertEq(ids.length, 2);
        assertEq(ids[0], filled);
        assertEq(ids[1], cancelled);
    }

    function testGetSpread() public {
        vm.prank(alice);
        dlob.placeLimitOrder(DLOB.Side.Buy, 40e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(bob);
        dlob.placeLimitOrder(DLOB.Side.Sell, 50e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);

        assertEq(dlob.getSpread(), 10e15);
    }

    function testGetOrderBook() public {
        vm.prank(alice);
        dlob.placeLimitOrder(DLOB.Side.Buy, 40e15, 100e6, bytes32(0), bytes32(0), 0, 0, false);
        vm.prank(alice);
        dlob.placeLimitOrder(DLOB.Side.Buy, 30e15, 200e6, bytes32(0), bytes32(0), 0, 0, false);

        (uint96[] memory prices, uint128[] memory volumes, uint8 count) =
            dlob.getOrderBook(DLOB.Side.Buy, 5);

        assertEq(count, 2);
        assertEq(prices[0], 40e15);
        assertEq(volumes[0], 100e6);
        assertEq(prices[1], 30e15);
        assertEq(volumes[1], 200e6);
    }

    // ──────────────────── Admin Tests ─────────────────────────

    function testSweepOrphanedDot() public {
        // Create market with deposit
        factory.setMarketCreationDeposit(10e10);
        MockERC20 base2 = new MockERC20("B2", "B2");
        MockERC20 quote2 = new MockERC20("Q2", "Q2");
        address dlob2Addr = factory.createMarket{value: 10e10}(
            TokenConfig(address(base2), ""),
            TokenConfig(address(quote2), ""),
            TICK_SIZE,
            MIN_ORDER_SIZE,
            MAX_ORDER_SIZE
        );
        DLOB dlob2 = DLOB(payable(dlob2Addr));

        // Sweep the deposit
        uint128 available = uint128(address(dlob2).balance) - dlob2.totalFeeReserveBalance();
        assertEq(available, 10e10);

        address recipient = address(0x1234);
        dlob2.sweepOrphanedDot(recipient, uint128(10e10));
        assertEq(recipient.balance, 10e10);
    }

    function testSweepOrphanedDotNotAdmin() public {
        vm.prank(address(0xBEEF));
        vm.expectRevert(DLOB.NotAdmin.selector);
        dlob.sweepOrphanedDot(address(0x1234), 1);
    }

    // ──────────────────── Depth Integrity Tests ───────────────────

    /// @notice Fuzz test: depth at a price level equals sum of remaining amounts after
    ///         random placements, cancellations, and fills.
    function testFuzzDepthIntegrity(uint8 numOrders, uint8 cancelMask, uint8 fillCount) public {
        uint256 n = bound(numOrders, 2, 20);
        uint96 price = 50e15;
        uint128 orderSize = 10e6;

        address[3] memory senders = [alice, bob, charlie];
        uint32[] memory orderIds = new uint32[](n);

        for (uint256 i = 0; i < n; i++) {
            address sender = senders[i % 3];
            vm.prank(sender);
            (orderIds[i],) = dlob.placeLimitOrder(
                DLOB.Side.Sell, price, orderSize, bytes32(uint256(i + 100)), bytes32(0), 0, 0, false
            );
        }

        for (uint256 i = 0; i < n; i++) {
            if (cancelMask & (uint256(1) << (i % 8)) != 0) {
                address sender = senders[i % 3];
                vm.prank(sender);
                dlob.cancelOrder(orderIds[i], bytes32(uint256(i + 100)));
            }
        }

        uint256 fillN = bound(fillCount, 0, 5);
        if (fillN > 0) {
            uint128 buyAmount = uint128(fillN * orderSize);
            vm.prank(alice);
            dlob.placeMarketOrder(
                DLOB.Side.Buy, buyAmount, type(uint96).max, 0, bytes32(uint256(999)), bytes32(0), 0
            );
        }

        uint128 depth = dlob.getDepthAtPrice(DLOB.Side.Sell, price);
        uint128 sumRemaining = 0;
        for (uint256 i = 0; i < n; i++) {
            DLOB.Order memory o = dlob.getOrder(orderIds[i]);
            if (o.price == price && uint8(o.status) == uint8(DLOB.OrderStatus.Active)) {
                sumRemaining += o.remainingAmount;
            }
        }
        assertEq(depth, sumRemaining, "Depth must equal sum of remaining amounts");
    }

    /// @notice Deterministic depth test: place, cancel some, fill some, check depth.
    function testDepthIntegrityDeterministic() public {
        uint96 price = 50e15;
        uint128 orderSize = 100e6;

        vm.prank(bob);
        (uint32 id1,) = dlob.placeLimitOrder(
            DLOB.Side.Sell, price, orderSize, bytes32(uint256(10)), bytes32(0), 0, 0, false
        );
        vm.prank(bob);
        (uint32 id2,) = dlob.placeLimitOrder(
            DLOB.Side.Sell, price, orderSize, bytes32(uint256(11)), bytes32(0), 0, 0, false
        );
        vm.prank(charlie);
        (uint32 id3,) = dlob.placeLimitOrder(
            DLOB.Side.Sell, price, orderSize, bytes32(uint256(12)), bytes32(0), 0, 0, false
        );
        vm.prank(charlie);
        (uint32 id4,) = dlob.placeLimitOrder(
            DLOB.Side.Sell, price, orderSize, bytes32(uint256(13)), bytes32(0), 0, 0, false
        );
        vm.prank(bob);
        (uint32 id5,) = dlob.placeLimitOrder(
            DLOB.Side.Sell, price, orderSize, bytes32(uint256(14)), bytes32(0), 0, 0, false
        );

        assertEq(dlob.getDepthAtPrice(DLOB.Side.Sell, price), 500e6);

        vm.prank(bob);
        dlob.cancelOrder(id2, bytes32(uint256(11)));
        vm.prank(charlie);
        dlob.cancelOrder(id4, bytes32(uint256(13)));

        assertEq(dlob.getDepthAtPrice(DLOB.Side.Sell, price), 300e6);

        vm.prank(alice);
        dlob.placeMarketOrder(DLOB.Side.Buy, 150e6, type(uint96).max, 0, bytes32(0), bytes32(0), 0);

        assertEq(dlob.getDepthAtPrice(DLOB.Side.Sell, price), 150e6);

        assertEq(dlob.getOrder(id1).remainingAmount, 0);
        assertEq(dlob.getOrder(id3).remainingAmount, 50e6);
        assertEq(dlob.getOrder(id5).remainingAmount, 100e6);
    }
}
