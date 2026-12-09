// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20, SafeTransfer, ReentrancyGuard} from "./Interfaces.sol";
import {QuoteLock} from "./QuoteLock.sol";

/// @title AgentPayPolicy
/// @notice A scoped spending policy for an autonomous agent. The owner keeps custody of the
///         funds and the kill switch; the agent gets a bounded ability to pay — never the keys.
///
/// @dev The owner (a person, a finance team, a treasury) creates a policy for one agent
///      address and funds it with tUSD8. The agent can then pay, but only inside rails the
///      contract enforces on every call:
///
///      - a per-payment cap and a rolling period cap (e.g. at most 200 tUSD8 per day),
///      - a payee allowlist (confirmation of payee: money can only go where the owner said),
///      - an expiry after which the policy is dead,
///      - instant revocation by the owner at any time.
///
///      The agent can also settle merchant-signed QuoteLock quotes
///      ({agentPayQuote}): the allowlist is checked against the quote's merchant, the caps
///      against the quote amount, and the escrow is funded from the policy balance — so an
///      agent can run procurement end-to-end while every payment stays inside the policy
///      and leaves an on-chain audit trail (events carry a free-form memo / reference).
contract AgentPayPolicy is ReentrancyGuard {
    using SafeTransfer for IERC20;

    struct Policy {
        address owner;
        address agent;
        uint256 perTxCap;
        uint256 periodCap;
        uint256 periodSeconds;
        uint256 periodStart;
        uint256 spentInPeriod;
        uint256 expiresAt;
        uint256 balance;
        bool revoked;
    }

    IERC20 public immutable token;
    /// @notice The only QuoteLock this policy contract will ever approve or call.
    ///         Pinned at construction: letting the agent pass an arbitrary
    ///         "quoteLock" address would let a fake contract spend the approval
    ///         to any payee, bypassing the allowlist entirely.
    QuoteLock public immutable quoteLock;

    uint256 private _totalAllocated;
    mapping(bytes32 paymentId => uint256 policyId) private _quotePolicy;
    mapping(bytes32 paymentId => bool) private _refundCredited;

    uint256 public nextPolicyId = 1;
    mapping(uint256 policyId => Policy) private _policies;
    mapping(uint256 policyId => mapping(address payee => bool)) private _allowedPayees;

    event PolicyCreated(
        uint256 indexed policyId, address indexed owner, address indexed agent, uint256 perTxCap, uint256 periodCap
    );
    event PolicyFunded(uint256 indexed policyId, address indexed from, uint256 amount);
    event PayeeAllowed(uint256 indexed policyId, address indexed payee, bool allowed);
    event AgentPayment(uint256 indexed policyId, address indexed payee, uint256 amount, string memo);
    event AgentQuotePaid(uint256 indexed policyId, bytes32 indexed paymentId, address indexed merchant, uint256 amount);
    event PolicyRevoked(uint256 indexed policyId);
    event Withdrawn(uint256 indexed policyId, address indexed owner, uint256 amount);
    event RefundCredited(uint256 indexed policyId, bytes32 indexed paymentId, uint256 amount);

    error ZeroAddress();
    error InvalidPolicy();
    error NoPolicy(uint256 policyId);
    error NotOwner();
    error NotAgent();
    error PolicyRevokedError(uint256 policyId);
    error PolicyExpired(uint256 policyId);
    error PayeeNotAllowed(address payee);
    error OverPerTxCap(uint256 amount, uint256 cap);
    error OverPeriodCap(uint256 amount, uint256 remaining);
    error InsufficientBalance(uint256 amount, uint256 balance);
    error ZeroAmount();
    error TokenMismatch();
    error RefundNotCreditable(bytes32 paymentId);

    constructor(IERC20 token_, QuoteLock quoteLock_) {
        if (address(token_) == address(0) || address(quoteLock_) == address(0)) revert ZeroAddress();
        if (address(quoteLock_.token()) != address(token_)) revert TokenMismatch();
        quoteLock = quoteLock_;
        token = token_;
    }

    // ------------------------------------------------------------------ owner actions

    /// @notice Create a policy for `agent`. Returns the new policy id.
    function createPolicy(address agent, uint256 perTxCap, uint256 periodCap, uint256 periodSeconds, uint256 expiresAt)
        external
        returns (uint256 policyId)
    {
        if (agent == address(0)) revert ZeroAddress();
        if (perTxCap == 0 || periodCap < perTxCap || periodSeconds == 0) revert InvalidPolicy();
        if (expiresAt <= block.timestamp) revert InvalidPolicy();
        policyId = nextPolicyId++;
        _policies[policyId] = Policy({
            owner: msg.sender,
            agent: agent,
            perTxCap: perTxCap,
            periodCap: periodCap,
            periodSeconds: periodSeconds,
            periodStart: block.timestamp,
            spentInPeriod: 0,
            expiresAt: expiresAt,
            balance: 0,
            revoked: false
        });
        emit PolicyCreated(policyId, msg.sender, agent, perTxCap, periodCap);
    }

    /// @notice Deposit tUSD8 into a policy you own (approve first).
    function fundPolicy(uint256 policyId, uint256 amount) external nonReentrant {
        Policy storage p = _policy(policyId);
        if (msg.sender != p.owner) revert NotOwner();
        if (amount == 0) revert ZeroAmount();
        p.balance += amount;
        _totalAllocated += amount;
        token.safeTransferFrom(msg.sender, address(this), amount);
        emit PolicyFunded(policyId, msg.sender, amount);
    }

    /// @notice Allow or disallow a payee for a policy you own (confirmation of payee).
    function setPayeeAllowed(uint256 policyId, address payee, bool allowed) external {
        Policy storage p = _policy(policyId);
        if (msg.sender != p.owner) revert NotOwner();
        if (payee == address(0)) revert ZeroAddress();
        _allowedPayees[policyId][payee] = allowed;
        emit PayeeAllowed(policyId, payee, allowed);
    }

    /// @notice The kill switch: the agent can no longer pay from this policy.
    ///         The balance stays put until the owner withdraws it.
    function revokePolicy(uint256 policyId) external {
        Policy storage p = _policy(policyId);
        if (msg.sender != p.owner) revert NotOwner();
        p.revoked = true;
        emit PolicyRevoked(policyId);
    }

    /// @notice Withdraw unused policy funds back to the owner.
    function withdraw(uint256 policyId, uint256 amount) external nonReentrant {
        Policy storage p = _policy(policyId);
        if (msg.sender != p.owner) revert NotOwner();
        if (amount == 0) revert ZeroAmount();
        if (amount > p.balance) revert InsufficientBalance(amount, p.balance);
        p.balance -= amount;
        _totalAllocated -= amount;
        token.safeTransfer(msg.sender, amount);
        emit Withdrawn(policyId, msg.sender, amount);
    }

    // ------------------------------------------------------------------ agent actions

    /// @notice Pay a payee directly from the policy balance, inside the rails.
    function agentPay(uint256 policyId, address payee, uint256 amount, string calldata memo) external nonReentrant {
        Policy storage p = _policy(policyId);
        _checkAgent(p, policyId, payee, amount);
        p.balance -= amount;
        _totalAllocated -= amount;
        token.safeTransfer(payee, amount);
        emit AgentPayment(policyId, payee, amount, memo);
    }

    /// @notice Settle a merchant-signed QuoteLock quote from the policy balance.
    ///         The allowlist is checked against the quote's merchant and the caps against
    ///         the quote amount. The quote's `payer` must be open (address(0)) or name this
    ///         contract. Funds move into QuoteLock escrow; a later refund returns to this
    ///         contract and is credited back to the policy balance automatically.
    function agentPayQuote(uint256 policyId, QuoteLock.Quote calldata q, bytes calldata merchantSignature)
        external
        nonReentrant
        returns (bytes32 paymentId)
    {
        Policy storage p = _policy(policyId);
        _checkAgent(p, policyId, q.merchant, q.amount);
        p.balance -= q.amount;
        _totalAllocated -= q.amount;
        token.safeApprove(address(quoteLock), q.amount);
        // This contract is the payer of record: escrow refunds come back here.
        paymentId = quoteLock.payQuote(q, merchantSignature);
        token.safeApprove(address(quoteLock), 0);
        _quotePolicy[paymentId] = policyId;
        emit AgentQuotePaid(policyId, paymentId, q.merchant, q.amount);
    }

    /// @notice Re-credit one specific escrow refund to the policy that funded it.
    ///         The payment id is the claim ticket: it must belong to this policy,
    ///         be Refunded in QuoteLock with this contract as payer, and not have
    ///         been credited before. (The previous amount-only version let any
    ///         policy owner race to absorb another policy's refund.)
    function creditRefund(uint256 policyId, bytes32 paymentId) external {
        Policy storage p = _policy(policyId);
        if (msg.sender != p.owner) revert NotOwner();
        if (_quotePolicy[paymentId] != policyId || _refundCredited[paymentId]) {
            revert RefundNotCreditable(paymentId);
        }
        QuoteLock.Payment memory payment = quoteLock.paymentOf(paymentId);
        if (payment.status != QuoteLock.Status.Refunded || payment.payer != address(this)) {
            revert RefundNotCreditable(paymentId);
        }
        _refundCredited[paymentId] = true;
        p.balance += payment.amount;
        _totalAllocated += payment.amount;
        emit RefundCredited(policyId, paymentId, payment.amount);
    }

    // ------------------------------------------------------------------ views

    function policyOf(uint256 policyId) external view returns (Policy memory) {
        return _policies[policyId];
    }

    function payeeAllowed(uint256 policyId, address payee) external view returns (bool) {
        return _allowedPayees[policyId][payee];
    }

    /// @notice Tokens held by this contract that are not allocated to any live policy
    ///         accounting — e.g. escrow refunds that arrived as plain transfers.
    function unallocatedBalance() public view returns (uint256) {
        uint256 held = token.balanceOf(address(this));
        return held > _totalAllocated ? held - _totalAllocated : 0;
    }

    // ------------------------------------------------------------------ internals

    function _policy(uint256 policyId) private view returns (Policy storage p) {
        p = _policies[policyId];
        if (p.owner == address(0)) revert NoPolicy(policyId);
    }

    /// @dev Every agent spend passes through here: identity, liveness, allowlist, caps.
    ///      On success the spend is booked into the current period window.
    function _checkAgent(Policy storage p, uint256 policyId, address payee, uint256 amount) private {
        if (msg.sender != p.agent) revert NotAgent();
        if (p.revoked) revert PolicyRevokedError(policyId);
        if (block.timestamp >= p.expiresAt) revert PolicyExpired(policyId);
        if (amount == 0) revert ZeroAmount();
        if (!_allowedPayees[policyId][payee]) revert PayeeNotAllowed(payee);
        if (amount > p.perTxCap) revert OverPerTxCap(amount, p.perTxCap);
        if (block.timestamp >= p.periodStart + p.periodSeconds) {
            p.periodStart = block.timestamp;
            p.spentInPeriod = 0;
        }
        uint256 remaining = p.periodCap - p.spentInPeriod;
        if (amount > remaining) revert OverPeriodCap(amount, remaining);
        if (amount > p.balance) revert InsufficientBalance(amount, p.balance);
        p.spentInPeriod += amount;
    }
}
