// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

/// @notice Shows how a client of the Hegotá fork presents an account that retired its ECDSA key. It has the same rule as EncryptionRegistryV2 and nothing about the DAO. Run by probe.sh with eth_call, so that nothing is deployed.
contract HegotaProbe {
    function probe(
        address _account,
        bytes32 _hash,
        uint8 _v,
        bytes32 _r,
        bytes32 _s
    )
        external
        view
        returns (
            bool keyAlive,
            bytes memory code,
            bool callSucceeds,
            bytes memory callReturns,
            address recovered
        )
    {
        code = _account.code;
        keyAlive = code.length == 0
            || (code.length == 23 && code[0] == 0xef && code[1] == 0x01 && code[2] == 0x00);
        (callSucceeds, callReturns) =
            _account.staticcall{ gas: 300_000 }(abi.encodeWithSignature("getThreshold()"));
        recovered = ecrecover(_hash, _v, _r, _s);
    }
}
