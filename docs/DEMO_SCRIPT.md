# Demo Day talk track (3–5 minutes)

Pair this with `./cli/demo.sh` running on screen (or the testnet deployment, once live).
Timings assume the local demo; every step prints a transaction hash to point at.

**0:00 — The hook (30s).**
"Every stablecoin checkout demo starts with 'the buyer pays the merchant'. Ours starts
with a question: who said that price? In the starter kit's checkout, the contract doesn't
know the price — anyone can mark any order paid for a fraction of a cent. QuoteLock makes
the merchant *sign* the price, makes the money *wait* for delivery, and lets an AI agent
do the paying — inside a budget its owner controls."

**0:30 — Act 1: signed quote + escrow + split settlement (90s).**
Show the merchant signing the quote off-chain (EIP-712: amount, 2.5% platform fee,
expiry, 3-day refund delay). Buyer approves and pays — funds land in escrow, *not* with
the merchant. Merchant confirms delivery: one transaction settles 97.5 to the merchant
and 2.5 to the platform. "The split is enforced by the contract, and a hard cap means no
signed quote can ever divert more than 10%."

**2:00 — Act 2: the agent pays (60s).**
Owner creates a policy: 50 per payment, 120 per day, supplier allowlisted, expires in a
week — and funds it. The agent pays the supplier 20 with a memo. "The agent never holds
the owner's keys. Over the cap? Reverts. Unlisted payee? Reverts. Owner hits revoke?
Dead instantly. And every payment is an on-chain event — that's the audit trail."

**3:00 — Act 3: gasless + buyer protection (60s).**
A second buyer pays with a single EIP-3009 signature — a relayer submits it, the buyer
spends no gas token, and the signature's nonce is bound to this one payment so it can't
be replayed. Then: the merchant never confirms. Time passes (3-day refund delay), and
the buyer reclaims every cent. "Escrow is only buyer protection if the refund leg is
automatic. Here it is."

**4:00 — Close (30s).**
"All of this runs against the real tUSD8 in our fork tests — 28 tests green — and the
contracts are deployed on Aevum testnet at the addresses in the README. QuoteLock is the
payment layer we'd want under every marketplace and every agent on QDay: prices you can
verify, money that waits for delivery, and agents that pay inside rails."
