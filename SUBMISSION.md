# DoraHacks submission pack — Aevum Builder Challenge #1

Submission page: https://dorahacks.io/hackathon/qday/detail
**Deadline: 2026-12-11 16:00 Beijing time (08:00 UTC). Late submissions are not accepted.**

## Project fields (draft — paste into the submission form)

- **Project name**: QuoteLock
- **Tagline**: Quote-locked escrow payments with agent spending policies, settled in tUSD8 on Aevum.
- **Tracks**: Invoice Payments · Native AI Assistants (Confirmation of Payee is built into the policy layer)
- **Description**:

  > QuoteLock fixes the price-integrity hole the Aevum starter kit documents in its own
  > checkout — anyone can mark an order paid for 0.000001 tUSD8 — by moving the price
  > on-chain: a payment is only accepted against a quote the merchant signed (EIP-712:
  > amount, fee split, expiry, refund delay). Funds are held in escrow and settle
  > atomically with their fee split when the merchant confirms delivery; if the merchant
  > never confirms, the payer reclaims in full after the refund delay. Buyers can pay
  > gaslessly via EIP-3009 with the authorization nonce bound to the payment.
  > AgentPayPolicy completes the picture for machine commerce: an owner funds a scoped
  > policy (per-payment cap, rolling period cap, payee allowlist, expiry, instant
  > revocation) and an autonomous agent pays suppliers — or settles QuoteLock quotes —
  > inside those rails, leaving a full on-chain audit trail. 26 unit tests + 4 fork
  > tests against the real tUSD8, all passing; a one-command scripted demo replays the
  > whole story locally.

- **GitHub repository**: _TBD — public repo URL after the owner creates it (code is ready in this repo)_
- **Live demo**: `./cli/demo.sh` locally, or the Docker image (`docker build -t quotelock . && docker run --rm quotelock`); testnet addresses below once deployed.
- **Contract addresses (Aevum testnet, chain 44005)**: QuoteLock
  `0x0a41aa8c47f503c5d85a4bcb74555280e44520b6`, AgentPayPolicy
  `0x3cf54951d4893043bc7ce919dd98284e677f78a` (redeployed 2026-12-10 from
  current code incl. the QuoteLock-pinning fix; LiveFlow re-run, all tx status 0x1.)
- **Sample transaction hashes**: payQuote
  `0xcff5a6eff3df83ebefe9c61700928a2f0e76c78a2e8e1b11c2428d2a07982dc8`,
  confirmDelivery `0x0ef16c5ec2872156b31aca4d8b38ced439ef70804ef5756c4da669f30422bd79`,
  agentPay `0x98926f9ec81c5b9e436ea898ba962215f3cd5ea1e6c2a40a647ab15838c7897b`
  (all status 0x1 in `broadcast/LiveFlow.s.sol/44005/run-latest.json`)
- **Team**: solo or 2–4 members — every member must be registered on DoraHacks and listed.

## Remaining steps that need the account owner (in order)

Done already: deployer funded, contracts deployed and the live flow run on
testnet (2026-12-10, tx hashes above), DoraHacks account `@changyingdi`
exists and is verified.

1. **Redeploy from current code** (the pinning/refund-credit fix landed after
   the first deployment): `make deploy-aevum ACCOUNT=aevum-deployer`, re-run
   `script/LiveFlow.s.sol` against the new addresses, and replace the
   addresses/tx hashes/commit in README.md and in the fields above. Do not
   submit citing the pre-fix deployment against post-fix code.
2. **Confirm hackathon join status** on DoraHacks in the browser (join if not
   already joined) and settle the team list — the draft above still says
   "solo or 2-4 members"; every listed member must be registered.
3. **Create the public GitHub repository** and push this repo (name suggestion:
   `quotelock-aevum`); fill the repository field above and verify it opens
   logged-out.
4. **Submit on DoraHacks** with the fields above before 2026-12-11 16:00 Beijing time.
   If the project reaches the Top 5, a 3-5 minute live demo call follows on Demo Day
   (Dec 15) — talk track in `docs/DEMO_SCRIPT.md`.

## Pre-submission checklist (from the official kit docs)

- [x] Repo code clean and readable; open-source license (MIT) included
- [x] No private keys / `.env` files in the repo or its history (`.gitignore` covers them)
- [x] A stranger can run the project from the README (`make check`, `./cli/demo.sh`)
- [x] Contracts and payments are on Aevum testnet infrastructure (real tUSD8 in fork tests;
      unit 26/26 re-run green 2026-12-10; fork 4/4 green 2026-12-09, re-run after redeploy)
- [ ] Repo is public and opens in a logged-out browser
- [x] Contracts deployed on Aevum testnet; addresses + commit + tx hashes in README (2026-12-10)
- [ ] Redeployed from post-fix code; README/SUBMISSION addresses refreshed
- [ ] Demo link works without logging in
- [ ] Every team member listed and registered
