// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20, IERC3009, SafeTransfer, ReentrancyGuard} from "./Interfaces.sol";

/// @title QuoteLock
/// @notice Escrowed stablecoin checkout where the price is locked by the merchant's own
///         EIP-712 signature — and the buyer is protected until the merchant confirms delivery.
///
/// @dev Why this exists. The Aevum starter kit's `Checkout` deliberately does not know prices:
///      anyone can call `pay(orderId, 1)` and mark an order paid for 0.000001 tUSD8. QuoteLock
///      fixes that at the contract layer:
///
///      1. The merchant signs a {Quote}: amount, payee terms, fee split, expiry and a refund
///         delay. The contract recovers the signer and refuses anything the merchant did not sign.
///      2. Payment does not go straight to the merchant. It is held in escrow by this contract.
///      3. The merchant calls {confirmDelivery} to settle: the fee split is paid out atomically
///         (fee to `feeRecipient`, remainder to the merchant).
///      4. If the merchant never confirms, the payer can reclaim the full amount after
///         `refundDelay`. The merchant can also refund voluntarily at any time while held.
///
///      Two ways to fund a quote:
///      - {payQuote}: payer approves this contract, then pays (payer sends the transaction).
///      - {payQuoteWithAuthorization}: payer signs an EIP-3009 `ReceiveWithAuthorization`
///        off-chain; anyone (a relayer, the merchant, an agent contract) submits it. The signed
///        nonce is bound to the payment id, so the authorization cannot be replayed against a
///        different order, and `receiveWithAuthorization` means only this contract can pull
///        the funds.
contract QuoteLock is ReentrancyGuard {
    using SafeTransfer for IERC20;

    /// @notice Hard cap on the settlement fee split, a deliberate risk parameter:
    ///         no signed quote can divert more than 10% of a payment away from the merchant.
    uint16 public constant MAX_FEE_BPS = 1000;

    struct Quote {
        address merchant; // signer of the quote; receives settlement
        address payer; // address(0) = any payer; otherwise only this address may pay
        uint256 amount; // total amount, in token base units
        uint16 feeBps; // fee split at settlement, basis points of `amount`
        address feeRecipient; // receives the fee at settlement (ignored when feeBps == 0)
        bytes32 orderId; // merchant's order / invoice id
        uint256 expiry; // quote cannot be paid after this timestamp
        uint256 refundDelay; // seconds after funding before the payer may reclaim
        uint256 salt; // makes otherwise-identical quotes distinct signatures
    }

    enum Status {
        None,
        Held,
        Settled,
        Refunded
    }

    struct Payment {
        address merchant;
        address payer;
        uint256 amount;
        uint16 feeBps;
        address feeRecipient;
        uint256 fundedAt;
        uint256 refundDelay;
        Status status;
    }

    IERC20 public immutable token;

    mapping(bytes32 paymentId => Payment) private _payments;

    bytes32 private immutable _domainSeparator;
    bytes32 private constant _QUOTE_TYPEHASH = keccak256(
        "Quote(address merchant,address payer,uint256 amount,uint16 feeBps,address feeRecipient,bytes32 orderId,uint256 expiry,uint256 refundDelay,uint256 salt)"
    );

    event QuotePaid(
        bytes32 indexed paymentId, bytes32 indexed orderId, address indexed merchant, address payer, uint256 amount
    );
    event Settled(bytes32 indexed paymentId, address indexed merchant, uint256 merchantAmount, uint256 feeAmount);
    event Refunded(bytes32 indexed paymentId, address indexed payer, uint256 amount, bool byMerchant);

    error ZeroAddress();
    error InvalidQuote();
    error QuoteExpired();
    error BadMerchantSignature();
    error WrongPayer();
    error AlreadyPaid(bytes32 paymentId);
    error NotHeld(bytes32 paymentId);
    error NotMerchant();
    error NotPayer();
    error RefundTooEarly(bytes32 paymentId, uint256 unlockAt);

    constructor(IERC20 token_) {
        if (address(token_) == address(0)) revert ZeroAddress();
        token = token_;
        _domainSeparator = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("QuoteLock"),
                keccak256("1"),
                block.chainid,
                address(this)
            )
        );
    }

    // ------------------------------------------------------------------ views

    function domainSeparator() external view returns (bytes32) {
        return _domainSeparator;
    }

    /// @notice The id of the payment for a merchant's order. One payment per (merchant, orderId).
    function paymentIdOf(address merchant, bytes32 orderId) public pure returns (bytes32) {
        return keccak256(abi.encode(merchant, orderId));
    }

    function paymentOf(bytes32 paymentId) external view returns (Payment memory) {
        return _payments[paymentId];
    }

    /// @notice The EIP-3009 nonce a payer must sign to fund `paymentId` gaslessly.
    ///         Binding the nonce to the payment stops a relayer from replaying the
    ///         authorization against any other payment.
    function authorizationNonce(bytes32 paymentId) public view returns (bytes32) {
        return keccak256(abi.encode(address(this), paymentId));
    }

    /// @notice EIP-712 digest of a quote; what the merchant signs.
    function quoteDigest(Quote calldata q) public view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(
                _QUOTE_TYPEHASH,
                q.merchant,
                q.payer,
                q.amount,
                q.feeBps,
                q.feeRecipient,
                q.orderId,
                q.expiry,
                q.refundDelay,
                q.salt
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", _domainSeparator, structHash));
    }

    // ------------------------------------------------------------------ paying

    /// @notice Pay a merchant-signed quote from your own wallet (approve first).
    function payQuote(Quote calldata q, bytes calldata merchantSignature) external nonReentrant returns (bytes32) {
        bytes32 paymentId = _validateQuote(q, merchantSignature, msg.sender);
        _payments[paymentId] = _newPayment(q, msg.sender);
        token.safeTransferFrom(msg.sender, address(this), q.amount);
        emit QuotePaid(paymentId, q.orderId, q.merchant, msg.sender, q.amount);
        return paymentId;
    }

    /// @notice Pay a merchant-signed quote with an EIP-3009 authorization signed by the
    ///         payer (`from`, proven by the signature the token verifies). Anyone may
    ///         submit; the payer needs no gas token.
    function payQuoteWithAuthorization(
        Quote calldata q,
        bytes calldata merchantSignature,
        address from,
        uint256 validAfter,
        uint256 validBefore,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant returns (bytes32) {
        bytes32 paymentId = _validateQuote(q, merchantSignature, from);
        _payments[paymentId] = _newPayment(q, from);
        IERC3009(address(token))
            .receiveWithAuthorization(
                from, address(this), q.amount, validAfter, validBefore, authorizationNonce(paymentId), v, r, s
            );
        emit QuotePaid(paymentId, q.orderId, q.merchant, from, q.amount);
        return paymentId;
    }

    // ------------------------------------------------------------------ settlement

    /// @notice Merchant confirms delivery: escrow settles atomically with the fee split.
    function confirmDelivery(bytes32 paymentId) external nonReentrant {
        Payment storage p = _payments[paymentId];
        if (p.status != Status.Held) revert NotHeld(paymentId);
        if (msg.sender != p.merchant) revert NotMerchant();
        p.status = Status.Settled;
        uint256 fee = (p.amount * p.feeBps) / 10_000;
        uint256 merchantAmount = p.amount - fee;
        if (fee > 0) token.safeTransfer(p.feeRecipient, fee);
        token.safeTransfer(p.merchant, merchantAmount);
        emit Settled(paymentId, p.merchant, merchantAmount, fee);
    }

    /// @notice Merchant refunds a held payment in full, at any time before settlement.
    function refund(bytes32 paymentId) external nonReentrant {
        Payment storage p = _payments[paymentId];
        if (p.status != Status.Held) revert NotHeld(paymentId);
        if (msg.sender != p.merchant) revert NotMerchant();
        p.status = Status.Refunded;
        token.safeTransfer(p.payer, p.amount);
        emit Refunded(paymentId, p.payer, p.amount, true);
    }

    /// @notice Payer reclaims a held payment once `refundDelay` has passed without the
    ///         merchant confirming delivery. This is the buyer-protection leg of the escrow.
    function claimRefund(bytes32 paymentId) external nonReentrant {
        Payment storage p = _payments[paymentId];
        if (p.status != Status.Held) revert NotHeld(paymentId);
        if (msg.sender != p.payer) revert NotPayer();
        uint256 unlockAt = p.fundedAt + p.refundDelay;
        if (block.timestamp < unlockAt) revert RefundTooEarly(paymentId, unlockAt);
        p.status = Status.Refunded;
        token.safeTransfer(p.payer, p.amount);
        emit Refunded(paymentId, p.payer, p.amount, false);
    }

    // ------------------------------------------------------------------ internals

    function _newPayment(Quote calldata q, address payer) private view returns (Payment memory) {
        return Payment({
            merchant: q.merchant,
            payer: payer,
            amount: q.amount,
            feeBps: q.feeBps,
            feeRecipient: q.feeRecipient,
            fundedAt: block.timestamp,
            refundDelay: q.refundDelay,
            status: Status.Held
        });
    }

    function _validateQuote(Quote calldata q, bytes calldata merchantSignature, address payer)
        private
        view
        returns (bytes32 paymentId)
    {
        if (q.merchant == address(0) || q.amount == 0) revert InvalidQuote();
        if (q.feeBps > MAX_FEE_BPS) revert InvalidQuote();
        if (q.feeBps > 0 && q.feeRecipient == address(0)) revert InvalidQuote();
        if (block.timestamp > q.expiry) revert QuoteExpired();
        if (q.payer != address(0) && q.payer != payer) revert WrongPayer();
        if (_recover(quoteDigest(q), merchantSignature) != q.merchant) revert BadMerchantSignature();
        paymentId = paymentIdOf(q.merchant, q.orderId);
        if (_payments[paymentId].status != Status.None) revert AlreadyPaid(paymentId);
    }

    function _recover(bytes32 digest, bytes calldata signature) private pure returns (address) {
        if (signature.length != 65) return address(0);
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(signature.offset)
            s := calldataload(add(signature.offset, 32))
            v := byte(0, calldataload(add(signature.offset, 64)))
        }
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) return address(0);
        if (v != 27 && v != 28) return address(0);
        return ecrecover(digest, v, r, s);
    }
}
