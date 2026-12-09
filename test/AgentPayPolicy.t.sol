// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {QuoteLock} from "../src/QuoteLock.sol";
import {AgentPayPolicy} from "../src/AgentPayPolicy.sol";
import {MockUSD8} from "../src/MockUSD8.sol";
import {IERC20} from "../src/Interfaces.sol";
import {Signing} from "./Signing.sol";

contract AgentPayPolicyTest is Test {
    MockUSD8 internal token;
    AgentPayPolicy internal policy;
    QuoteLock internal quoteLock;

    address internal owner = makeAddr("owner");
    address internal agent = makeAddr("agent");
    address internal supplier = makeAddr("supplier");
    address internal stranger = makeAddr("stranger");
    address internal merchant;
    uint256 internal merchantKey;
    uint256 internal policyId;

    function setUp() public {
        token = new MockUSD8();
        quoteLock = new QuoteLock(IERC20(address(token)));
        policy = new AgentPayPolicy(IERC20(address(token)), quoteLock);
        (merchant, merchantKey) = makeAddrAndKey("merchant");
        token.mint(owner, 10_000e6);

        vm.startPrank(owner);
        policyId = policy.createPolicy(agent, 50e6, 120e6, 1 days, block.timestamp + 7 days);
        token.approve(address(policy), 500e6);
        policy.fundPolicy(policyId, 500e6);
        policy.setPayeeAllowed(policyId, supplier, true);
        policy.setPayeeAllowed(policyId, merchant, true);
        vm.stopPrank();
    }

    // -------------------------------------------------------------- direct payments

    function test_agent_pay_within_rails() public {
        vm.prank(agent);
        policy.agentPay(policyId, supplier, 20e6, "invoice-1001");
        assertEq(token.balanceOf(supplier), 20e6);
        assertEq(policy.policyOf(policyId).balance, 480e6);
        assertEq(policy.policyOf(policyId).spentInPeriod, 20e6);
    }

    function test_agent_pay_not_agent_reverts() public {
        vm.prank(stranger);
        vm.expectRevert(AgentPayPolicy.NotAgent.selector);
        policy.agentPay(policyId, supplier, 1e6, "x");
    }

    function test_agent_pay_unlisted_payee_reverts() public {
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentPayPolicy.PayeeNotAllowed.selector, stranger));
        policy.agentPay(policyId, stranger, 1e6, "x");
    }

    function test_agent_pay_over_per_tx_cap_reverts() public {
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentPayPolicy.OverPerTxCap.selector, 51e6, 50e6));
        policy.agentPay(policyId, supplier, 51e6, "x");
    }

    function test_agent_pay_over_period_cap_reverts_then_window_resets() public {
        vm.startPrank(agent);
        policy.agentPay(policyId, supplier, 50e6, "a");
        policy.agentPay(policyId, supplier, 50e6, "b");
        policy.agentPay(policyId, supplier, 20e6, "c"); // 120 total = period cap
        vm.expectRevert(abi.encodeWithSelector(AgentPayPolicy.OverPeriodCap.selector, 1e6, 0));
        policy.agentPay(policyId, supplier, 1e6, "d");
        vm.stopPrank();

        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(agent);
        policy.agentPay(policyId, supplier, 10e6, "next-period");
        assertEq(policy.policyOf(policyId).spentInPeriod, 10e6);
    }

    function test_agent_pay_after_expiry_reverts() public {
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentPayPolicy.PolicyExpired.selector, policyId));
        policy.agentPay(policyId, supplier, 1e6, "x");
    }

    function test_revoke_blocks_agent_owner_withdraws() public {
        vm.prank(owner);
        policy.revokePolicy(policyId);

        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentPayPolicy.PolicyRevokedError.selector, policyId));
        policy.agentPay(policyId, supplier, 1e6, "x");

        uint256 before = token.balanceOf(owner);
        vm.prank(owner);
        policy.withdraw(policyId, 500e6);
        assertEq(token.balanceOf(owner), before + 500e6);
    }

    function test_fund_and_withdraw_guards() public {
        vm.prank(stranger);
        vm.expectRevert(AgentPayPolicy.NotOwner.selector);
        policy.fundPolicy(policyId, 1e6);

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(AgentPayPolicy.InsufficientBalance.selector, 501e6, 500e6));
        policy.withdraw(policyId, 501e6);
    }

    // -------------------------------------------------------------- quote settlement via policy

    function _merchantQuote(uint256 amount, bytes32 orderId) internal view returns (QuoteLock.Quote memory) {
        return QuoteLock.Quote({
            merchant: merchant,
            payer: address(0),
            amount: amount,
            feeBps: 0,
            feeRecipient: address(0),
            orderId: orderId,
            expiry: block.timestamp + 1 days,
            refundDelay: 1 days,
            salt: 7
        });
    }

    function test_agent_pays_quote_into_escrow_and_merchant_settles() public {
        QuoteLock.Quote memory q = _merchantQuote(30e6, keccak256("po-1"));
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);

        vm.prank(agent);
        bytes32 paymentId = policy.agentPayQuote(policyId, q, sig);

        // Funds sit in QuoteLock escrow; the policy contract is the payer of record.
        assertEq(token.balanceOf(address(quoteLock)), 30e6);
        assertEq(quoteLock.paymentOf(paymentId).payer, address(policy));
        assertEq(policy.policyOf(policyId).balance, 470e6);

        vm.prank(merchant);
        quoteLock.confirmDelivery(paymentId);
        assertEq(token.balanceOf(merchant), 30e6);
    }

    function test_agent_quote_to_unlisted_merchant_reverts() public {
        (address otherMerchant, uint256 otherKey) = makeAddrAndKey("other-merchant");
        QuoteLock.Quote memory q = _merchantQuote(10e6, keccak256("po-2"));
        q.merchant = otherMerchant;
        bytes memory sig = Signing.signQuote(vm, otherKey, quoteLock, q);

        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentPayPolicy.PayeeNotAllowed.selector, otherMerchant));
        policy.agentPayQuote(policyId, q, sig);
    }

    function test_agent_quote_refund_returns_to_policy() public {
        QuoteLock.Quote memory q = _merchantQuote(30e6, keccak256("po-3"));
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);

        vm.prank(agent);
        bytes32 paymentId = policy.agentPayQuote(policyId, q, sig);
        assertEq(policy.policyOf(policyId).balance, 470e6);

        vm.prank(merchant);
        quoteLock.refund(paymentId); // refund goes to the payer of record: the policy contract
        assertEq(token.balanceOf(address(policy)), 500e6);
        assertEq(policy.unallocatedBalance(), 30e6);

        vm.prank(owner);
        policy.creditRefund(policyId, paymentId);
        assertEq(policy.policyOf(policyId).balance, 500e6);
        assertEq(policy.unallocatedBalance(), 0);
    }

    function test_credit_refund_cannot_be_claimed_twice_or_by_other_policy() public {
        QuoteLock.Quote memory q = _merchantQuote(30e6, keccak256("po-4"));
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);
        vm.prank(agent);
        bytes32 paymentId = policy.agentPayQuote(policyId, q, sig);
        vm.prank(merchant);
        quoteLock.refund(paymentId);

        // A second policy (even same owner) cannot absorb this refund.
        vm.startPrank(owner);
        uint256 otherId = policy.createPolicy(agent, 50e6, 120e6, 1 days, block.timestamp + 7 days);
        vm.expectRevert(abi.encodeWithSelector(AgentPayPolicy.RefundNotCreditable.selector, paymentId));
        policy.creditRefund(otherId, paymentId);
        // Rightful policy credits once; second claim reverts.
        policy.creditRefund(policyId, paymentId);
        vm.expectRevert(abi.encodeWithSelector(AgentPayPolicy.RefundNotCreditable.selector, paymentId));
        policy.creditRefund(policyId, paymentId);
        vm.stopPrank();
        assertEq(policy.policyOf(policyId).balance, 500e6);
    }

    function test_policy_pins_quotelock_and_token() public {
        assertEq(address(policy.quoteLock()), address(quoteLock));
        MockUSD8 other = new MockUSD8();
        vm.expectRevert(AgentPayPolicy.TokenMismatch.selector);
        new AgentPayPolicy(IERC20(address(other)), quoteLock);
    }
}
