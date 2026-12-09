# QuoteLock architecture

## Components

```
┌────────────┐   EIP-712 Quote    ┌──────────────┐
│  Merchant  │ ─────────────────▶ │ Buyer / Agent │
└────────────┘                    └──────┬───────┘
       ▲                                 │ payQuote (approve+transferFrom)
       │                                 │ or payQuoteWithAuthorization (EIP-3009)
       │ confirmDelivery                 ▼
       │                          ┌─────────────┐        ┌──────────────┐
       └───────────────────────── │  QuoteLock  │ ─────▶ │   tUSD8      │
            settle: split         │   escrow    │ holds  │ (Aevum       │
                                  └─────────────┘ funds  │  44005)      │
                                        ▲                └──────────────┘
                                        │ agentPayQuote (policy is payer)
                                  ┌─────┴───────────┐
                                  │ AgentPayPolicy │ owner: create / fund /
                                  │  scoped budget │ allowlist / revoke /
                                  └────────────────┘ withdraw
```

## QuoteLock

**Quote** (merchant-signed, EIP-712 domain `QuoteLock`/`1`):

| Field | Meaning |
| --- | --- |
| `merchant` | signer; settlement recipient |
| `payer` | `address(0)` = anyone may pay; otherwise binding |
| `amount` | total, token base units (tUSD8: 6 decimals) |
| `feeBps` / `feeRecipient` | settlement split; `feeBps` hard-capped at 1000 (10%) in the contract |
| `orderId` | merchant order/invoice id; one payment per `(merchant, orderId)` |
| `expiry` | payment deadline for the quote |
| `refundDelay` | seconds after funding before the payer may reclaim an unconfirmed payment |
| `salt` | distinguishes otherwise-identical quotes |

**Payment state machine**: `None → Held → Settled | Refunded`.

- `payQuote` — payer-approved pull into escrow.
- `payQuoteWithAuthorization` — EIP-3009 `receiveWithAuthorization` into escrow. The
  signed nonce must equal `authorizationNonce(paymentId) = keccak256(this, paymentId)`,
  binding the authorization to exactly one payment: a relayer cannot replay it against
  another order, and `receiveWithAuthorization` (not `transferWithAuthorization`) means
  only QuoteLock can pull the funds.
- `confirmDelivery` (merchant only) — settles atomically: fee to `feeRecipient`,
  remainder to merchant. Fee rounding: `fee = amount * feeBps / 10_000` (floor);
  the merchant receives the remainder, so fee + merchant == amount always.
- `refund` (merchant only, while Held) — voluntary full refund to the payer.
- `claimRefund` (payer only, while Held, after `fundedAt + refundDelay`) — buyer
  protection when the merchant never confirms.

## AgentPayPolicy

One policy = one `(owner, agent)` pair with:

- `perTxCap`, `periodCap` over a rolling `periodSeconds` window (window resets lazily
  on the first spend after it lapses), `expiresAt`, `revoked` flag, internal `balance`.
- Owner flows: `createPolicy`, `fundPolicy` (pulls tUSD8 in), `setPayeeAllowed`
  (confirmation of payee), `revokePolicy` (instant kill switch), `withdraw`.
- Agent flows: `agentPay` (direct payment with memo) and `agentPayQuote` (settles a
  QuoteLock quote: allowlist checked against the quote's *merchant*, caps against the
  quote amount; the policy contract becomes the payer of record, so escrow refunds
  return here and the owner re-credits each one with
  `creditRefund(policyId, paymentId)` — the payment id must belong to that
  policy, be Refunded with this contract as payer, and not have been credited
  before, so no policy can absorb another's refund). The QuoteLock address is
  pinned immutably at construction (and its token must match): the agent
  cannot point the approval at a fake "QuoteLock" to bypass the allowlist.
- Every spend passes `_checkAgent`: identity → liveness → allowlist → per-tx cap →
  period cap → balance. Any failure reverts the whole transaction, including the
  period bookkeeping.

## Trust model & risk parameters

- **Merchant** is trusted for delivery only; the contract limits the damage of
  non-delivery to a delayed refund, and limits fee diversion to 10%.
- **Payer** risks at most the escrowed amount for at most `refundDelay` (both visible
  in the signed quote before paying).
- **Agent** can never exceed caps, pay an unlisted payee, act after expiry/revocation,
  or touch funds beyond the policy balance. The owner keeps custody and the kill switch.
- **Relayers** (gasless path) can only submit what the payer signed, to the bound
  payment; they cannot redirect or resize it.

## Aevum-specific adaptations

- `evm_version = "shanghai"` pinned in `foundry.toml` (Cancun opcodes don't exist).
- Deployment uses legacy (type-0) transactions, matching Aevum tooling.
- No WebSocket assumptions anywhere; event reading (if added) must chunk `eth_getLogs`
  to ≤ 1,000 blocks per the public RPC limit.
- Explorer verification is unavailable on Aevum; submissions carry addresses + the
  exact deployed commit instead.

## Known constraints

- Escrow assumes a standard ERC20 (no fee-on-transfer / rebasing); tUSD8 qualifies.
- `unallocatedBalance()` is O(1) (running allocated total); tokens sent to the
  policy contract outside `fundPolicy`/escrow refunds stay unallocated and are
  not withdrawable through any policy — don't send funds there directly.
- QuoteLock keys payments by `(merchant, orderId)`; a merchant reusing an order id for
  a genuinely new sale must use a new id (the salt distinguishes signatures, not payments).
- Contracts are unaudited hackathon code; do not use with mainnet funds.
