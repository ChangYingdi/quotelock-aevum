// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {QuoteLock} from "../src/QuoteLock.sol";
import {MockUSD8} from "../src/MockUSD8.sol";
import {IERC20} from "../src/Interfaces.sol";
import {Signing} from "./Signing.sol";

contract QuoteLockTest is Test {
    MockUSD8 internal token;
    QuoteLock internal quoteLock;

    address internal platform = makeAddr("platform");
    address internal buyer = makeAddr("buyer");
    address internal relayer = makeAddr("relayer");
    address internal merchant;
    uint256 internal merchantKey;

    function setUp() public {
        token = new MockUSD8();
        quoteLock = new QuoteLock(IERC20(address(token)));
        (merchant, merchantKey) = makeAddrAndKey("merchant");
        token.mint(buyer, 1_000e6);
    }

    function _quote(uint256 amount, uint16 feeBps) internal view returns (QuoteLock.Quote memory) {
        return QuoteLock.Quote({
            merchant: merchant,
            payer: address(0),
            amount: amount,
            feeBps: feeBps,
            feeRecipient: platform,
            orderId: keccak256("order-1"),
            expiry: block.timestamp + 1 days,
            refundDelay: 3 days,
            salt: 1
        });
    }

    function _pay(QuoteLock.Quote memory q) internal returns (bytes32 paymentId) {
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);
        vm.startPrank(buyer);
        token.approve(address(quoteLock), q.amount);
        paymentId = quoteLock.payQuote(q, sig);
        vm.stopPrank();
    }

    // -------------------------------------------------------------- happy paths

    function test_pay_and_confirm_settles_with_split() public {
        QuoteLock.Quote memory q = _quote(100e6, 250); // 2.5% fee
        bytes32 paymentId = _pay(q);

        assertEq(token.balanceOf(address(quoteLock)), 100e6);
        assertEq(uint256(quoteLock.paymentOf(paymentId).status), uint256(QuoteLock.Status.Held));

        vm.prank(merchant);
        quoteLock.confirmDelivery(paymentId);

        assertEq(token.balanceOf(platform), 2.5e6);
        assertEq(token.balanceOf(merchant), 97.5e6);
        assertEq(token.balanceOf(address(quoteLock)), 0);
        assertEq(uint256(quoteLock.paymentOf(paymentId).status), uint256(QuoteLock.Status.Settled));
    }

    function test_pay_no_fee_all_to_merchant() public {
        QuoteLock.Quote memory q = _quote(40e6, 0);
        bytes32 paymentId = _pay(q);
        vm.prank(merchant);
        quoteLock.confirmDelivery(paymentId);
        assertEq(token.balanceOf(merchant), 40e6);
        assertEq(token.balanceOf(platform), 0);
    }

    function test_gasless_pay_with_authorization() public {
        (address payer, uint256 payerKey) = makeAddrAndKey("gasless-buyer");
        token.mint(payer, 100e6);
        QuoteLock.Quote memory q = _quote(25e6, 100);
        q.payer = payer;
        bytes memory merchantSig = Signing.signQuote(vm, merchantKey, quoteLock, q);
        bytes32 paymentId = quoteLock.paymentIdOf(q.merchant, q.orderId);

        (uint8 v, bytes32 r, bytes32 s) = Signing.signReceive(
            vm,
            payerKey,
            token.DOMAIN_SEPARATOR(),
            payer,
            address(quoteLock),
            q.amount,
            0,
            block.timestamp + 1 hours,
            quoteLock.authorizationNonce(paymentId)
        );

        vm.prank(relayer);
        bytes32 returned =
            quoteLock.payQuoteWithAuthorization(q, merchantSig, payer, 0, block.timestamp + 1 hours, v, r, s);

        assertEq(returned, paymentId);
        assertEq(token.balanceOf(payer), 75e6);
        assertEq(token.balanceOf(address(quoteLock)), 25e6);
        assertTrue(token.authorizationState(payer, quoteLock.authorizationNonce(paymentId)));

        // The same authorization cannot be replayed for another payment.
        QuoteLock.Quote memory q2 = _quote(25e6, 100);
        q2.orderId = keccak256("order-2");
        q2.payer = payer;
        bytes memory merchantSig2 = Signing.signQuote(vm, merchantKey, quoteLock, q2);
        vm.prank(relayer);
        vm.expectRevert(); // nonce for paymentId #2 differs, so the old signature is invalid there
        quoteLock.payQuoteWithAuthorization(q2, merchantSig2, payer, 0, block.timestamp + 1 hours, v, r, s);
    }

    // -------------------------------------------------------------- quote validation

    function test_bad_merchant_signature_reverts() public {
        QuoteLock.Quote memory q = _quote(10e6, 0);
        (, uint256 wrongKey) = makeAddrAndKey("impostor");
        bytes memory sig = Signing.signQuote(vm, wrongKey, quoteLock, q);
        vm.prank(buyer);
        vm.expectRevert(QuoteLock.BadMerchantSignature.selector);
        quoteLock.payQuote(q, sig);
    }

    function test_tampered_amount_reverts() public {
        QuoteLock.Quote memory q = _quote(10e6, 0);
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);
        q.amount = 1; // attacker tries to pay 0.000001 for a 10 tUSD8 quote
        vm.prank(buyer);
        vm.expectRevert(QuoteLock.BadMerchantSignature.selector);
        quoteLock.payQuote(q, sig);
    }

    function test_expired_quote_reverts() public {
        QuoteLock.Quote memory q = _quote(10e6, 0);
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);
        vm.warp(block.timestamp + 2 days);
        vm.prank(buyer);
        vm.expectRevert(QuoteLock.QuoteExpired.selector);
        quoteLock.payQuote(q, sig);
    }

    function test_wrong_payer_reverts() public {
        QuoteLock.Quote memory q = _quote(10e6, 0);
        q.payer = makeAddr("alice");
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);
        vm.prank(buyer);
        vm.expectRevert(QuoteLock.WrongPayer.selector);
        quoteLock.payQuote(q, sig);
    }

    function test_double_pay_reverts() public {
        QuoteLock.Quote memory q = _quote(10e6, 0);
        _pay(q);
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);
        vm.startPrank(buyer);
        token.approve(address(quoteLock), q.amount);
        vm.expectRevert(
            abi.encodeWithSelector(QuoteLock.AlreadyPaid.selector, quoteLock.paymentIdOf(q.merchant, q.orderId))
        );
        quoteLock.payQuote(q, sig);
        vm.stopPrank();
    }

    function test_fee_over_cap_reverts() public {
        QuoteLock.Quote memory q = _quote(10e6, 1001); // cap is 1000 bps
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);
        vm.prank(buyer);
        vm.expectRevert(QuoteLock.InvalidQuote.selector);
        quoteLock.payQuote(q, sig);
    }

    // -------------------------------------------------------------- refunds

    function test_merchant_voluntary_refund() public {
        QuoteLock.Quote memory q = _quote(30e6, 0);
        bytes32 paymentId = _pay(q);

        vm.prank(merchant);
        quoteLock.refund(paymentId);

        assertEq(token.balanceOf(buyer), 1_000e6);
        assertEq(uint256(quoteLock.paymentOf(paymentId).status), uint256(QuoteLock.Status.Refunded));

        vm.prank(merchant);
        vm.expectRevert(abi.encodeWithSelector(QuoteLock.NotHeld.selector, paymentId));
        quoteLock.confirmDelivery(paymentId);
    }

    function test_claim_refund_after_delay() public {
        QuoteLock.Quote memory q = _quote(30e6, 0);
        bytes32 paymentId = _pay(q);

        QuoteLock.Payment memory p = quoteLock.paymentOf(paymentId);
        vm.prank(buyer);
        vm.expectRevert(
            abi.encodeWithSelector(QuoteLock.RefundTooEarly.selector, paymentId, p.fundedAt + p.refundDelay)
        );
        quoteLock.claimRefund(paymentId);

        vm.warp(block.timestamp + 3 days + 1);
        vm.prank(buyer);
        quoteLock.claimRefund(paymentId);

        assertEq(token.balanceOf(buyer), 1_000e6);
        assertEq(uint256(quoteLock.paymentOf(paymentId).status), uint256(QuoteLock.Status.Refunded));
    }

    function test_claim_refund_only_by_payer() public {
        QuoteLock.Quote memory q = _quote(30e6, 0);
        bytes32 paymentId = _pay(q);
        vm.warp(block.timestamp + 4 days);
        vm.prank(relayer);
        vm.expectRevert(QuoteLock.NotPayer.selector);
        quoteLock.claimRefund(paymentId);
    }

    function test_confirm_only_by_merchant() public {
        QuoteLock.Quote memory q = _quote(30e6, 0);
        bytes32 paymentId = _pay(q);
        vm.prank(buyer);
        vm.expectRevert(QuoteLock.NotMerchant.selector);
        quoteLock.confirmDelivery(paymentId);
    }
}
