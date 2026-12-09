.PHONY: build test test-fork check demo deploy-aevum

build: ## Compile (Shanghai-pinned) and format-check
	forge build
	forge fmt --check

test: ## Unit tests (local, no network)
	forge test --no-match-path 'test/fork/*'

test-fork: ## Fork tests against the real tUSD8 on Aevum testnet state
	forge test --match-path 'test/fork/*' --fork-url aevum --evm-version shanghai

check: build test test-fork ## Everything CI would run

demo: ## Full story on a local Shanghai chain (escrow split, agent rails, gasless refund)
	./cli/demo.sh

deploy-aevum: ## Deploy to Aevum testnet. Needs: ACCOUNT=<cast keystore account> funded from the faucet
	forge script script/Deploy.s.sol --rpc-url aevum --broadcast --legacy --account $(ACCOUNT)
