// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {QuoteLock} from "../../src/QuoteLock.sol";
import {AgentPayPolicy} from "../../src/AgentPayPolicy.sol";
import {IERC20} from "../../src/Interfaces.sol";
import {Signing} from "../Signing.sol";

interface ITUSD8 is IERC20 {
    function DOMAIN_SEPARATOR() external view returns (bytes32);
    function authorizationState(address, bytes32) external view returns (bool);
}

/// @notice Runs QuoteLock + AgentPayPolicy against the REAL tUSD8 on a local fork of
///         Aevum testnet. No real funds: `deal` writes balances into the fork only.
///         Run: forge test --match-path 'test/fork/*' --fork-url aevum --evm-version shanghai
contract AevumForkTest is Test {
    ITUSD8 internal constant TUSD8 = ITUSD8(0x456569838f1d43009A91ebA4263147Afd7233483);

    QuoteLock internal quoteLock;
    AgentPayPolicy internal policy;
    address internal platform = makeAddr("platform");
    address internal merchant;
    uint256 internal merchantKey;

    function setUp() public {
        quoteLock = new QuoteLock(TUSD8);
        policy = new AgentPayPolicy(TUSD8, quoteLock);
        (merchant, merchantKey) = makeAddrAndKey("merchant");
    }

    function test_real_tusd8_domain_separator() public view {
        bytes32 expected = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("tUSD8"),
                keccak256("2"),
                uint256(44005),
                address(TUSD8)
            )
        );
        assertEq(TUSD8.DOMAIN_SEPARATOR(), expected);
    }

    function _quote(uint256 amount, uint16 feeBps, bytes32 orderId) internal view returns (QuoteLock.Quote memory) {
        return QuoteLock.Quote({
            merchant: merchant,
            payer: address(0),
            amount: amount,
            feeBps: feeBps,
            feeRecipient: platform,
            orderId: orderId,
            expiry: block.timestamp + 1 days,
            refundDelay: 3 days,
            salt: 1
        });
    }

    function test_fork_pay_quote_and_settle_split() public {
        address buyer = makeAddr("buyer");
        deal(address(TUSD8), buyer, 100e6);
        QuoteLock.Quote memory q = _quote(60e6, 250, keccak256("fork-order-1"));
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);

        vm.startPrank(buyer);
        TUSD8.approve(address(quoteLock), 60e6);
        bytes32 paymentId = quoteLock.payQuote(q, sig);
        vm.stopPrank();

        assertEq(TUSD8.balanceOf(address(quoteLock)), 60e6);
        vm.prank(merchant);
        quoteLock.confirmDelivery(paymentId);
        assertEq(TUSD8.balanceOf(merchant), 58.5e6);
        assertEq(TUSD8.balanceOf(platform), 1.5e6);
    }

    function test_fork_gasless_pay_with_real_tusd8() public {
        (address payer, uint256 payerKey) = makeAddrAndKey("fork-gasless-buyer");
        deal(address(TUSD8), payer, 50e6);
        QuoteLock.Quote memory q = _quote(20e6, 0, keccak256("fork-order-2"));
        q.payer = payer;
        bytes memory sig = Signing.signQuote(vm, merchantKey, quoteLock, q);
        bytes32 paymentId = quoteLock.paymentIdOf(q.merchant, q.orderId);

        (uint8 v, bytes32 r, bytes32 s) = Signing.signReceive(
            vm,
            payerKey,
            TUSD8.DOMAIN_SEPARATOR(),
            payer,
            address(quoteLock),
            q.amount,
            0,
            block.timestamp + 1 hours,
            quoteLock.authorizationNonce(paymentId)
        );

        vm.prank(makeAddr("relayer"));
        quoteLock.payQuoteWithAuthorization(q, sig, payer, 0, block.timestamp + 1 hours, v, r, s);

        assertEq(TUSD8.balanceOf(address(quoteLock)), 20e6);
        assertTrue(TUSD8.authorizationState(payer, quoteLock.authorizationNonce(paymentId)));
    }

    function test_fork_agent_policy_pays_supplier() public {
        address owner = makeAddr("owner");
        address agent = makeAddr("agent");
        address supplier = makeAddr("supplier");
        deal(address(TUSD8), owner, 200e6);

        vm.startPrank(owner);
        uint256 policyId = policy.createPolicy(agent, 50e6, 120e6, 1 days, block.timestamp + 7 days);
        TUSD8.approve(address(policy), 200e6);
        policy.fundPolicy(policyId, 200e6);
        policy.setPayeeAllowed(policyId, supplier, true);
        vm.stopPrank();

        vm.prank(agent);
        policy.agentPay(policyId, supplier, 45e6, "fork-invoice-1");
        assertEq(TUSD8.balanceOf(supplier), 45e6);
    }
}
