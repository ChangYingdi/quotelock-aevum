#!/usr/bin/env bash
# QuoteLock end-to-end demo on a local Shanghai-hardfork chain.
#
# Deploys MockUSD8 + QuoteLock + AgentPayPolicy, then walks the whole story:
#   1. a merchant signs a price quote off-chain (EIP-712),
#   2. a buyer pays it into escrow (approve + payQuote),
#   3. the merchant confirms delivery and the escrow settles with a fee split,
#   4. an owner funds an agent policy and the agent pays a supplier inside its rails.
# Every step prints its transaction hash. Nothing here touches Aevum testnet;
# for the same flows against the real tUSD8 see the fork tests
# (forge test --match-path 'test/fork/*' --fork-url aevum).
#
# Requires: foundry (forge/cast/anvil), python3. Run from the repo root: ./cli/demo.sh
set -euo pipefail
export PATH="$HOME/.foundry/bin:$PATH"

RPC=http://127.0.0.1:8546
PORT=8546

# anvil's well-known dev accounts (public test keys — never use anywhere else)
OWNER=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
OWNER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
MERCHANT=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
MERCHANT_KEY=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
BUYER=0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC
BUYER_KEY=0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a
PLATFORM=0x90F79bf6EB2c4f870365E785982E1f101E93b906
AGENT=0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65
AGENT_KEY=0x47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a
SUPPLIER=0x9965507D1a55bcC2695C58ba16FB37d819B0A4dc

say() { printf '\n=== %s ===\n' "$*"; }
txhash() { grep -E '^transactionHash' | awk '{print $NF}'; }
bal() { cast call "$TOKEN" "balanceOf(address)(uint256)" "$1" --rpc-url $RPC; }

say "Starting anvil (Shanghai hardfork) on $RPC"
for p in $(pgrep -x anvil 2>/dev/null); do kill "$p" 2>/dev/null || true; done
sleep 1
anvil --hardfork shanghai --port $PORT --silent &
ANVIL_PID=$!
trap 'kill $ANVIL_PID 2>/dev/null || true' EXIT
for i in $(seq 1 20); do
  if cast chain-id --rpc-url $RPC >/dev/null 2>&1; then break; fi
  sleep 0.5
done

say "Deploying MockUSD8 + QuoteLock + AgentPayPolicy"
DEPLOY_OUT=$(DEPLOY_MOCK=1 forge script script/Deploy.s.sol --rpc-url $RPC --broadcast --private-key $OWNER_KEY 2>&1)
TOKEN=$(echo "$DEPLOY_OUT" | grep 'MockUSD8:' | awk '{print $2}')
QUOTELock=$(echo "$DEPLOY_OUT" | grep 'QuoteLock:' | awk '{print $2}')
POLICY=$(echo "$DEPLOY_OUT" | grep 'AgentPayPolicy:' | awk '{print $2}')
echo "MockUSD8       $TOKEN"
echo "QuoteLock      $QUOTELock"
echo "AgentPayPolicy $POLICY"

say "Minting 1,000 mUSD8 to the buyer"
cast send "$TOKEN" "mint(address,uint256)" $BUYER 1000000000 --private-key $OWNER_KEY --rpc-url $RPC >/dev/null
echo "buyer balance: $(bal $BUYER)"

ORDER_ID=$(cast keccak "quotelock-demo-order-1")
EXPIRY=$(( $(date +%s) + 86400 ))
AMOUNT=100000000   # 100.00 mUSD8
FEE_BPS=250        # 2.5% to the platform

say "Merchant signs the quote off-chain (EIP-712)"
TYPED_DATA=$(python3 - "$QUOTELock" "$MERCHANT" "$PLATFORM" "$ORDER_ID" "$EXPIRY" "$AMOUNT" "$FEE_BPS" <<'PY'
import json, sys
quotelock, merchant, platform, order_id, expiry, amount, fee_bps = sys.argv[1:8]
print(json.dumps({
  "domain": {"name": "QuoteLock", "version": "1", "chainId": 31337, "verifyingContract": quotelock},
  "types": {
    "EIP712Domain": [
      {"name": "name", "type": "string"}, {"name": "version", "type": "string"},
      {"name": "chainId", "type": "uint256"}, {"name": "verifyingContract", "type": "address"}],
    "Quote": [
      {"name": "merchant", "type": "address"}, {"name": "payer", "type": "address"},
      {"name": "amount", "type": "uint256"}, {"name": "feeBps", "type": "uint16"},
      {"name": "feeRecipient", "type": "address"}, {"name": "orderId", "type": "bytes32"},
      {"name": "expiry", "type": "uint256"}, {"name": "refundDelay", "type": "uint256"},
      {"name": "salt", "type": "uint256"}]},
  "primaryType": "Quote",
  "message": {
    "merchant": merchant, "payer": "0x0000000000000000000000000000000000000000",
    "amount": amount, "feeBps": int(fee_bps), "feeRecipient": platform,
    "orderId": order_id, "expiry": int(expiry), "refundDelay": 259200, "salt": 1}
}))
PY
)
SIG=$(cast wallet sign --data "$TYPED_DATA" --private-key $MERCHANT_KEY)
echo "quote signature: $SIG"
QUOTE="($MERCHANT,0x0000000000000000000000000000000000000000,$AMOUNT,$FEE_BPS,$PLATFORM,$ORDER_ID,$EXPIRY,259200,1)"
PAYMENT_ID=$(cast call "$QUOTELock" "paymentIdOf(address,bytes32)(bytes32)" $MERCHANT $ORDER_ID --rpc-url $RPC)
echo "payment id: $PAYMENT_ID"

say "Buyer approves and pays the quote into escrow"
cast send "$TOKEN" "approve(address,uint256)" $QUOTELock $AMOUNT --private-key $BUYER_KEY --rpc-url $RPC >/dev/null
TX=$(cast send "$QUOTELock" "payQuote((address,address,uint256,uint16,address,bytes32,uint256,uint256,uint256),bytes)(bytes32)" "$QUOTE" "$SIG" --private-key $BUYER_KEY --rpc-url $RPC | txhash)
echo "payQuote tx: $TX"
echo "escrow balance: $(bal $QUOTELock)  (buyer: $(bal $BUYER))"

say "Merchant confirms delivery — escrow settles with the 2.5% split"
TX=$(cast send "$QUOTELock" "confirmDelivery(bytes32)" $PAYMENT_ID --private-key $MERCHANT_KEY --rpc-url $RPC | txhash)
echo "confirmDelivery tx: $TX"
echo "merchant: $(bal $MERCHANT)  platform: $(bal $PLATFORM)  escrow: $(bal $QUOTELock)"

say "Agent policy: owner creates + funds a policy, allowlists the supplier"
TX=$(cast send "$POLICY" "createPolicy(address,uint256,uint256,uint256,uint256)(uint256)" $AGENT 50000000 120000000 86400 $(( $(date +%s) + 604800 )) --private-key $OWNER_KEY --rpc-url $RPC | txhash)
echo "createPolicy tx: $TX (policy id 1)"
cast send "$TOKEN" "mint(address,uint256)" $OWNER 500000000 --private-key $OWNER_KEY --rpc-url $RPC >/dev/null
cast send "$TOKEN" "approve(address,uint256)" $POLICY 500000000 --private-key $OWNER_KEY --rpc-url $RPC >/dev/null
cast send "$POLICY" "fundPolicy(uint256,uint256)" 1 500000000 --private-key $OWNER_KEY --rpc-url $RPC >/dev/null
cast send "$POLICY" "setPayeeAllowed(uint256,address,bool)" 1 $SUPPLIER true --private-key $OWNER_KEY --rpc-url $RPC >/dev/null

say "Agent pays the supplier 20 mUSD8 inside its rails (cap 50 / day 120)"
TX=$(cast send "$POLICY" "agentPay(uint256,address,uint256,string)" 1 $SUPPLIER 20000000 "demo-invoice-1" --private-key $AGENT_KEY --rpc-url $RPC | txhash)
echo "agentPay tx: $TX"
echo "supplier balance: $(bal $SUPPLIER)"

# ------------------------------------------------------------ Act 2: gasless + buyer protection
MNEMONIC="test test test test test test test test test test test junk"
BUYER2_KEY=$(cast wallet private-key --mnemonic "$MNEMONIC" --mnemonic-index 7)
BUYER2=$(cast wallet address --private-key $BUYER2_KEY)
RELAYER_KEY=$(cast wallet private-key --mnemonic "$MNEMONIC" --mnemonic-index 8)

say "Act 2: a second buyer pays gaslessly (EIP-3009) — a relayer submits, buyer spends no gas token"
cast send "$TOKEN" "mint(address,uint256)" $BUYER2 50000000 --private-key $OWNER_KEY --rpc-url $RPC >/dev/null
ORDER2=$(cast keccak "quotelock-demo-order-2")
EXPIRY2=$(( $(date +%s) + 86400 ))
AMOUNT2=50000000
TYPED2=$(python3 - "$QUOTELock" "$MERCHANT" "$BUYER2" "$ORDER2" "$EXPIRY2" "$AMOUNT2" <<'PY'
import json, sys
ql, merchant, buyer2, order_id, expiry, amount = sys.argv[1:7]
print(json.dumps({
  "domain": {"name": "QuoteLock", "version": "1", "chainId": 31337, "verifyingContract": ql},
  "types": {
    "EIP712Domain": [
      {"name": "name", "type": "string"}, {"name": "version", "type": "string"},
      {"name": "chainId", "type": "uint256"}, {"name": "verifyingContract", "type": "address"}],
    "Quote": [
      {"name": "merchant", "type": "address"}, {"name": "payer", "type": "address"},
      {"name": "amount", "type": "uint256"}, {"name": "feeBps", "type": "uint16"},
      {"name": "feeRecipient", "type": "address"}, {"name": "orderId", "type": "bytes32"},
      {"name": "expiry", "type": "uint256"}, {"name": "refundDelay", "type": "uint256"},
      {"name": "salt", "type": "uint256"}]},
  "primaryType": "Quote",
  "message": {
    "merchant": merchant, "payer": buyer2, "amount": amount, "feeBps": 0,
    "feeRecipient": "0x0000000000000000000000000000000000000000",
    "orderId": order_id, "expiry": int(expiry), "refundDelay": 259200, "salt": 2}
}))
PY
)
SIG2=$(cast wallet sign --data "$TYPED2" --private-key $MERCHANT_KEY)
QUOTE2="($MERCHANT,$BUYER2,$AMOUNT2,0,0x0000000000000000000000000000000000000000,$ORDER2,$EXPIRY2,259200,2)"
PAYMENT2=$(cast call "$QUOTELock" "paymentIdOf(address,bytes32)(bytes32)" $MERCHANT $ORDER2 --rpc-url $RPC)
NONCE2=$(cast call "$QUOTELock" "authorizationNonce(bytes32)(bytes32)" $PAYMENT2 --rpc-url $RPC)
VALID_BEFORE=$(( $(date +%s) + 3600 ))
AUTHDATA=$(python3 - "$TOKEN" "$BUYER2" "$QUOTELock" "$AMOUNT2" "$VALID_BEFORE" "$NONCE2" <<'PY'
import json, sys
token, buyer2, ql, amount, valid_before, nonce = sys.argv[1:7]
print(json.dumps({
  "domain": {"name": "MockUSD8", "version": "1", "chainId": 31337, "verifyingContract": token},
  "types": {
    "EIP712Domain": [
      {"name": "name", "type": "string"}, {"name": "version", "type": "string"},
      {"name": "chainId", "type": "uint256"}, {"name": "verifyingContract", "type": "address"}],
    "ReceiveWithAuthorization": [
      {"name": "from", "type": "address"}, {"name": "to", "type": "address"},
      {"name": "value", "type": "uint256"}, {"name": "validAfter", "type": "uint256"},
      {"name": "validBefore", "type": "uint256"}, {"name": "nonce", "type": "bytes32"}]},
  "primaryType": "ReceiveWithAuthorization",
  "message": {"from": buyer2, "to": ql, "value": amount, "validAfter": 0,
              "validBefore": int(valid_before), "nonce": nonce}
}))
PY
)
AUTHSIG=$(cast wallet sign --data "$AUTHDATA" --private-key $BUYER2_KEY)
R=0x${AUTHSIG:2:64}; S=0x${AUTHSIG:66:64}; V=$((16#${AUTHSIG:130:2}))
TX=$(cast send "$QUOTELock" "payQuoteWithAuthorization((address,address,uint256,uint16,address,bytes32,uint256,uint256,uint256),bytes,address,uint256,uint256,uint8,bytes32,bytes32)(bytes32)" "$QUOTE2" "$SIG2" $BUYER2 0 $VALID_BEFORE $V $R $S --private-key $RELAYER_KEY --rpc-url $RPC | txhash)
echo "payQuoteWithAuthorization tx (submitted by relayer): $TX"
echo "buyer2: $(bal $BUYER2)  escrow: $(bal $QUOTELock)"

say "Act 3: merchant never confirms — after the 3-day refund delay the buyer reclaims in full"
cast rpc evm_increaseTime 259201 --rpc-url $RPC >/dev/null
cast rpc evm_mine --rpc-url $RPC >/dev/null
TX=$(cast send "$QUOTELock" "claimRefund(bytes32)" $PAYMENT2 --private-key $BUYER2_KEY --rpc-url $RPC | txhash)
echo "claimRefund tx: $TX"
echo "buyer2 restored: $(bal $BUYER2)  escrow: $(bal $QUOTELock)"

say "Demo complete — escrow split settled, agent payment inside policy rails, gasless payment refunded to the buyer."
