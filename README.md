# QuoteLock

**Quote-locked escrow payments with agent spending policies — for Aevum testnet (QDay), settled in tUSD8.**

A merchant's price is only real when the merchant has signed it. A buyer's money is only
gone when the goods arrive. And an AI agent should be able to pay — inside rails its owner
controls, never with the owner's keys. QuoteLock is the three contracts' worth of plumbing
that makes all three true in one flow.

Built for the **Aevum Builder Challenge #1** (DoraHacks). Tracks: *Invoice Payments*,
*Native AI Assistants*, with *Confirmation of Payee* built into the policy layer.

---

## The problem

The Aevum starter kit's `Checkout` is a fine minimal checkout, and its own docs name the
hole in it: the contract doesn't know prices, so **anyone can call `pay(orderId, 1)` and
mark an order paid for 0.000001 tUSD8**, front-running the real buyer. The docs tell you to
fix it in your app layer. QuoteLock fixes it in the contract layer — and then keeps going:

1. **Unsigned prices are not prices.** A payment is only accepted against a quote the
   merchant signed (EIP-712): amount, fee split, expiry, refund delay, optional payer
   binding. Tamper with any field and the signature check rejects the payment.
2. **Instant settlement is not always what you want.** Marketplaces, freelancers and
   physical-goods commerce need the money to wait until delivery. QuoteLock holds payment
   in escrow; the merchant settles by confirming delivery, and if they never do, the
   payer reclaims in full after the quote's refund delay. Settlement itself is atomic
   with its fee split (platform/partner share, hard-capped at 10%).
3. **Agents need budgets, not keys.** `AgentPayPolicy` lets an owner fund a scoped
   policy — per-payment cap, rolling period cap, payee allowlist, expiry, instant
   revocation — and lets the agent pay suppliers directly or settle QuoteLock quotes
   from the policy balance. Every spend is an on-chain event with a memo: a complete
   audit trail the owner can read back.

## How it works

```
 merchant ──signs EIP-712 Quote(amount, split, expiry, refundDelay)──▶ buyer / agent
 buyer ──approve + payQuote──▶ QuoteLock escrow (HELD)
                                  │ merchant confirmDelivery
                                  ├─▶ merchant  (amount − fee)
                                  └─▶ feeRecipient (fee, ≤10% hard cap)
                                  │ refundDelay passes, no confirmation
                                  └─▶ payer reclaims in full (claimRefund)
 merchant may refund voluntarily at any time while HELD.

 gasless variant: buyer signs EIP-3009 ReceiveWithAuthorization (nonce bound to the
 payment id) ──▶ anyone relays ──▶ escrow funded, buyer spent no tQDAY.

 agent variant: owner funds AgentPayPolicy ──▶ agent settles the quote from policy
 balance inside per-tx / period caps and the merchant allowlist.
```

Contracts:

| Contract | Role |
| --- | --- |
| `src/QuoteLock.sol` | Signed quotes, escrow, split settlement, refund legs |
| `src/AgentPayPolicy.sol` | Scoped agent budgets: caps, allowlist, expiry, revocation |
| `src/MockUSD8.sol` | Local stand-in for tUSD8 (ERC20 + EIP-2612 + EIP-3009). Local testing only — Aevum already has the real tUSD8 |

Design notes, trust model and known constraints: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).
Demo Day talk track: [docs/DEMO_SCRIPT.md](docs/DEMO_SCRIPT.md).

## Quickstart

You need Foundry (`foundryup`). Everything below runs offline except the fork tests.

```bash
make check        # build + unit tests + fork tests against the real tUSD8
./cli/demo.sh     # the full story on a local Shanghai chain, with tx hashes
```

The demo walks: merchant signs a quote → buyer pays 100 mUSD8 into escrow → merchant
confirms → 97.5 / 2.5 split settles → an agent pays a supplier inside its policy rails →
a second buyer pays *gaslessly* via EIP-3009 → the merchant never confirms → after the
refund delay the buyer reclaims in full.

### Testing

- **Unit tests** (`test/`, 26 tests): quote validation (bad signature, tampered amount,
  expiry, wrong payer, double pay, fee cap), escrow lifecycle (settle split math, voluntary
  refund, timed reclaim), gasless funding + nonce replay protection, and every policy rail
  (caps, period window reset, allowlist, expiry, revocation, quote settlement via policy,
  refund re-crediting).
- **Fork tests** (`test/fork/`, 4 tests): the same flows against the **real tUSD8** on a
  local fork of Aevum testnet — including the real EIP-712 domain separator
  (`tUSD8`, version `2`, chain 44005) and a real EIP-3009 gasless payment.

Latest local run: unit 26/26 pass (2026-12-10 recheck); fork 4/4 pass at the 2026-12-09 run, not re-run in the recheck (needs testnet fork RPC).

## Deploying to Aevum testnet

> Status: **redeployed from current code and live-flow-verified on Aevum
> testnet on 2026-12-10** (addresses and tx hashes below), including the
> same-day security fix (AgentPayPolicy pins its QuoteLock immutably and
> credits refunds per payment id).

```bash
# 1. Claim test tokens for your deployer address (web faucet: faucet.qday.info —
#    5 tQDAY / 24h; or Discord /faucet — 1 tQDAY + 5 tUSD8).
# 2. Import the deployer key into an encrypted keystore (never commit keys):
cast wallet import aevum-deployer --interactive
# 3. Deploy (legacy transactions, as Aevum tooling expects):
make deploy-aevum ACCOUNT=aevum-deployer
# 4. Run the live flow once (payQuote -> confirmDelivery -> agentPay against
#    the real tUSD8; needs >= 1.5 tUSD8 on the deployer):
QUOTELOCK=0x... POLICY=0x... forge script script/LiveFlow.s.sol \
  --rpc-url aevum --broadcast --legacy --account aevum-deployer
```

Network facts (from the official starter-kit docs, re-verified on-chain 2026-11-30):

| | |
| --- | --- |
| Chain ID | `44005` |
| RPC | `https://rpc-test.qday.info` (HTTPS only, no WebSocket) |
| Explorer | `https://explorer-test.qday.info` |
| tUSD8 | `0x456569838f1d43009A91ebA4263147Afd7233483` (6 decimals, EIP-2612 + EIP-3009) |
| Gas token | tQDAY (~1 gwei) |
| EVM | **Shanghai** — `evm_version` is pinned in `foundry.toml`; Cancun bytecode reverts |

Explorer contract verification is not available on Aevum yet (per the official docs), so
the verification evidence for this challenge is the deployed addresses plus a link to the
exact commit — filled in below.

### Deployed addresses (Aevum testnet, chain 44005)

| Contract | Address | Explorer |
| --- | --- | --- |
| QuoteLock | `0x0a41aa8c47f503c5d85a4bcb74555280e44520b6` | deploy tx `0xdd63f3514a6e17df9b4914395c842d7a62105430df20cf41e7dd804052ffc1d1` |
| AgentPayPolicy | `0x3cf54951d4893043bc7ce919dd98284e677f78a` | deploy tx `0x36ce8ea81526c50c1e82b8e95c91823aee1c82110dfeeeec9fd9d5c3161f346c` |
| Redeployed | 2026-12-10 from current code (incl. pinning fix); LiveFlow re-run all status 0x1 | |
| Sample tx hashes | payQuote `0xcff5a6eff3df83ebefe9c61700928a2f0e76c78a2e8e1b11c2428d2a07982dc8` · confirmDelivery `0x0ef16c5ec2872156b31aca4d8b38ced439ef70804ef5756c4da669f30422bd79` · agentPay `0x98926f9ec81c5b9e436ea898ba962215f3cd5ea1e6c2a40a647ab15838c7897b` | |

## How this differs from other entries

Public entries we found while building (checked 2026-11-30): an x402 pay-per-request API
gateway with an instant commission-split router; an agent that holds only EIP-3009
*cancel* power over pre-signed payment runs; an HTTP-402 → EIP-3009 relay. QuoteLock is
none of those:

- **Price integrity on-chain** (merchant-signed quotes) — not an app-layer check.
- **Escrow with recourse** — funds are deliberately *held*, with delivery confirmation
  and a timed buyer reclaim; the split settles only at confirmation.
- **An agent that pays, inside rails** — scoped budgets + allowlist + revocation,
  composing directly with the escrow (agent settles quotes from policy balance).

## Roadmap

- Merchant quote *requests* (buyer-proposed terms the merchant countersigns).
- Milestone escrows: split one quote into staged releases.
- ERC-8004 identity hook for payee confirmation once QDay opens the registry.
- Shared-store rate limiting + a hosted relayer for the gasless path; mainnet readiness
  review ahead of QDay's mainnet launch.

## License & credits

MIT (see [LICENSE](LICENSE)). Built with Foundry; tests use
[forge-std](https://github.com/foundry-rs/forge-std) (MIT). The design responds to the
Aevum starter kit's documented price-integrity warning; the kit is MIT-licensed and is
credited here — no kit code is vendored into the contracts.
