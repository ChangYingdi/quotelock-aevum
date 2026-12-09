// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {QuoteLock} from "../src/QuoteLock.sol";

/// @notice EIP-712 signing helpers for tests: merchant quote signatures for QuoteLock
///         and EIP-3009 ReceiveWithAuthorization signatures for USD8-style tokens.
library Signing {
    bytes32 private constant _RECEIVE_TYPEHASH = keccak256(
        "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );

    function signQuote(Vm vm, uint256 key, QuoteLock quoteLock, QuoteLock.Quote memory q)
        internal
        view
        returns (bytes memory)
    {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, quoteLock.quoteDigest(q));
        return abi.encodePacked(r, s, v);
    }

    function signReceive(
        Vm vm,
        uint256 key,
        bytes32 tokenDomainSeparator,
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce
    ) internal returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 structHash = keccak256(abi.encode(_RECEIVE_TYPEHASH, from, to, value, validAfter, validBefore, nonce));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", tokenDomainSeparator, structHash));
        return vm.sign(key, digest);
    }
}
