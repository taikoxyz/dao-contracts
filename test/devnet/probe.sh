#!/usr/bin/env bash
# Usage: test/devnet/probe.sh <rpc of a Hegotá devnet or testnet>
# The key is a public test value. The code of its account is overridden within the call only.
set -euo pipefail
key=0x4141414141414141414141414141414141414141414141414141414141414141
account=$(cast wallet address $key)
hash=$(cast keccak hello)
sig=$(cast wallet sign --no-hash "$hash" --private-key $key)
probe=0x2222222222222222222222222222222222222222
target=3333333333333333333333333333333333333333
forge build test/devnet/HegotaProbe.sol >/dev/null
code=$(jq -r .deployedBytecode.object out/HegotaProbe.sol/HegotaProbe.json)
for override in 0x 0xef0100$target 0xef0101$target; do
    echo "account code: $override"
    cast call $probe 'probe(address,bytes32,uint8,bytes32,bytes32)(bool,bytes,bool,bytes,address)' \
        "$account" "$hash" $((16#${sig:130:2})) "0x${sig:2:64}" "0x${sig:66:64}" \
        --override-code "$probe:$code" --override-code "$account:$override" --rpc-url "$1" \
        | paste -d' ' <(printf '  key alive:\n  code:\n  call succeeds:\n  call returns:\n  ecrecover:\n') -
done
