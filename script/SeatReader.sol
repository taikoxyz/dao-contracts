// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EncryptionRegistryV2 } from "../src/EncryptionRegistryV2.sol";

/// @notice What the registry says about the seat of a member
struct Seat {
    // It would approve the seat, with the gas that it gives to the check
    bool ready;
    // The same without that limit
    bool postQuantum;
    bool canVote;
    bool ecdsaControlsMember;
    bool ecdsaControlsVoter;
}

library SeatLib {
    /// @dev What the registry gives to the check of each seat (SEAT_CHECK_GAS there). It leaves out a seat that needs more
    uint256 internal constant SEAT_CHECK_GAS = 1_500_000;

    function read(
        EncryptionRegistryV2 _v2,
        address _member
    )
        internal
        view
        returns (Seat memory seat_)
    {
        // Before the rest, because what has been read before costs less gas
        try _v2.isPqSeat{ gas: SEAT_CHECK_GAS }(_member) returns (bool _ready) {
            seat_.ready = _ready;
        } catch { }

        (address _agent,) = _v2.accounts(_member);
        seat_.postQuantum = _v2.isPqSeat(_member);
        seat_.canVote = _v2.canVote(_member);
        seat_.ecdsaControlsMember = _v2.isEcdsaControlled(_member);
        seat_.ecdsaControlsVoter = _v2.isEcdsaControlled(_agent == address(0) ? _member : _agent);
    }
}

/// @notice Reads a seat within an eth_call that creates this contract. The node runs it, and nothing is deployed.
contract SeatReader {
    constructor(EncryptionRegistryV2 _v2, address _member) {
        bytes memory _seat = abi.encode(SeatLib.read(_v2, _member));
        // Instead of the code of a contract
        assembly {
            return(add(_seat, 32), mload(_seat))
        }
    }
}
