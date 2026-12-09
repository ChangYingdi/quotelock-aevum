// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {QuoteLock} from "../src/QuoteLock.sol";
import {AgentPayPolicy} from "../src/AgentPayPolicy.sol";
import {IERC20} from "../src/Interfaces.sol";

/// @notice One-command live run on Aevum testnet, after Deploy.s.sol.
///
/// Produces the sample transactions the submission cites:
///   payQuote -> confirmDelivery (97.5/2.5 split) -> createPolicy/fundPolicy
///   -> agentPay, all against the real tUSD8.
///
/// Only the deployer account needs funding (>= 1.5 tUSD8 + a little tQDAY
/// for gas, e.g. the Discord /faucet grant of 1 tQDAY + 5 tUSD8). The
/// merchant and agent are throwaway keys derived from the deployer address;
/// they receive just enough tQDAY for their one transaction each, and the
/// merchant sweeps its tUSD8 back to the deployer at the end. Derived keys
/// are recomputable by anyone who knows the deployer address, so they must
/// never hold anything beyond this run's dust — testnet only.
///
/// Usage:
///   QUOTELOCK=0x... POLICY=0x... forge script script/LiveFlow.s.sol \
///     --rpc-url aevum --broadcast --legacy --account <keystore-account>
///
/// Env:
///   QUOTELOCK  deployed QuoteLock address (required)
///   POLICY     deployed AgentPayPolicy address (required)
///   TUSD8      token address (default: real tUSD8 on Aevum testnet)
contract LiveFlow is Script {
    address internal constant TUSD8_AEVUM = 0x456569838f1d43009A91ebA4263147Afd7233483;

    uint256 internal constant QUOTE_AMOUNT = 1_000_000; // 1.00 tUSD8
    uint256 internal constant POLICY_FUND = 500_000; // 0.50 tUSD8
    uint256 internal constant AGENT_PAY = 200_000; // 0.20 tUSD8

    QuoteLock internal quoteLock;
    AgentPayPolicy internal policy;
    IERC20 internal token;
    address internal deployer;
    address internal merchant;
    address internal agent;
    uint256 internal merchantKey;
    uint256 internal agentKey;

    function run() external {
        quoteLock = QuoteLock(vm.envAddress("QUOTELOCK"));
        policy = AgentPayPolicy(vm.envAddress("POLICY"));
        token = IERC20(vm.envOr("TUSD8", TUSD8_AEVUM));

        deployer = msg.sender;
        merchantKey = uint256(keccak256(abi.encodePacked("quotelock-live-merchant", deployer)));
        agentKey = uint256(keccak256(abi.encodePacked("quotelock-live-agent", deployer)));
        merchant = vm.addr(merchantKey);
        agent = vm.addr(agentKey);

        require(token.balanceOf(deployer) >= QUOTE_AMOUNT + POLICY_FUND, "deployer needs >= 1.5 tUSD8");
        console.log("Deployer (buyer/owner/platform):", deployer);
        console.log("Merchant (throwaway):", merchant);
        console.log("Agent (throwaway):", agent);

        // Merchant signs the quote off-chain (EIP-712), deployer pays it.
        QuoteLock.Quote memory q = QuoteLock.Quote({
            merchant: merchant,
            payer: deployer,
            amount: QUOTE_AMOUNT,
            feeBps: 250,
            feeRecipient: deployer,
            orderId: keccak256("quotelock-live-order-1"),
            expiry: block.timestamp + 1 days,
            refundDelay: 3 days,
            salt: 1
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(merchantKey, quoteLock.quoteDigest(q));
        bytes memory sig = abi.encodePacked(r, s, v);
        bytes32 paymentId = quoteLock.paymentIdOf(merchant, q.orderId);

        vm.startBroadcast();
        // Gas dust for the throwaway merchant/agent (one tx each, plus sweep).
        (bool okM,) = merchant.call{value: 0.02 ether}("");
        (bool okA,) = agent.call{value: 0.02 ether}("");
        require(okM && okA, "gas dust transfer failed");
        token.approve(address(quoteLock), QUOTE_AMOUNT);
        quoteLock.payQuote(q, sig);
        vm.stopBroadcast();
        console.log("payQuote done, paymentId:");
        console.logBytes32(paymentId);

        vm.startBroadcast(merchantKey);
        quoteLock.confirmDelivery(paymentId);
        vm.stopBroadcast();
        console.log("confirmDelivery done (split settled)");

        vm.startBroadcast();
        uint256 policyId = policy.createPolicy(agent, POLICY_FUND, POLICY_FUND * 2, 1 days, block.timestamp + 7 days);
        token.approve(address(policy), POLICY_FUND);
        policy.fundPolicy(policyId, POLICY_FUND);
        policy.setPayeeAllowed(policyId, merchant, true);
        vm.stopBroadcast();
        console.log("policy created + funded, id:", policyId);

        vm.startBroadcast(agentKey);
        policy.agentPay(policyId, merchant, AGENT_PAY, "live-invoice-1");
        vm.stopBroadcast();
        console.log("agentPay done");

        // Sweep the merchant's tUSD8 back to the deployer; throwaway keys
        // are left holding only gas dust.
        uint256 merchantBal = token.balanceOf(merchant);
        if (merchantBal > 0) {
            vm.startBroadcast(merchantKey);
            token.transfer(deployer, merchantBal);
            vm.stopBroadcast();
        }
        console.log("merchant tUSD8 swept back:", merchantBal);
        console.log("deployer tUSD8 balance:", token.balanceOf(deployer));
    }
}
