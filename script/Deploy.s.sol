// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {QuoteLock} from "../src/QuoteLock.sol";
import {AgentPayPolicy} from "../src/AgentPayPolicy.sol";
import {MockUSD8} from "../src/MockUSD8.sol";
import {IERC20} from "../src/Interfaces.sol";

/// @notice Deploys QuoteLock + AgentPayPolicy.
///
/// Testnet (real tUSD8):
///   forge script script/Deploy.s.sol --rpc-url aevum --broadcast --legacy \
///     --account <keystore-account>
///
/// Local demo (deploys a MockUSD8 first):
///   DEPLOY_MOCK=1 forge script script/Deploy.s.sol --rpc-url http://127.0.0.1:8546 --broadcast \
///     --private-key <anvil-key>
///
/// Env:
///   TUSD8        token address (default: real tUSD8 on Aevum testnet)
///   DEPLOY_MOCK  "1" (as uint) to deploy a fresh MockUSD8 and use it instead
contract Deploy is Script {
    address internal constant TUSD8_AEVUM = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external {
        bool deployMock = vm.envOr("DEPLOY_MOCK", uint256(0)) == 1;
        address tokenAddr = vm.envOr("TUSD8", TUSD8_AEVUM);

        vm.startBroadcast();
        if (deployMock) {
            MockUSD8 mock = new MockUSD8();
            tokenAddr = address(mock);
            console.log("MockUSD8:", tokenAddr);
        }
        QuoteLock quoteLock = new QuoteLock(IERC20(tokenAddr));
        AgentPayPolicy policy = new AgentPayPolicy(IERC20(tokenAddr), quoteLock);
        vm.stopBroadcast();

        console.log("Token:", tokenAddr);
        console.log("QuoteLock:", address(quoteLock));
        console.log("AgentPayPolicy:", address(policy));
    }
}
