# QuoteLock demo image: runs the unit test suite and the full local demo
# (escrow split settlement, agent policy payment, gasless payment + refund)
# against an in-container Shanghai-hardfork chain.
#
#   docker build -t quotelock .
#   docker run --rm quotelock
#
# Note: not built in the author's sandbox (no Docker daemon there); the same
# commands are verified natively — see README "Testing".
FROM ghcr.io/foundry-rs/foundry:latest

WORKDIR /app
COPY . .

RUN forge build

CMD ["sh", "-c", "forge test --no-match-path 'test/fork/*' && ./cli/demo.sh"]
