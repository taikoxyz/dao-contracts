// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { Multisig } from "../../src/Multisig.sol";

/// @dev Has the two functions of a Safe that the registry reads
contract SafeMock {
    address[] internal owners;
    uint256 public getThreshold;

    constructor(address[] memory _owners, uint256 _threshold) {
        (owners, getThreshold) = (_owners, _threshold);
    }

    function getOwners() external view returns (address[] memory) {
        return owners;
    }

    function setOwner(uint256 _index, address _owner) external {
        owners[_index] = _owner;
    }
}

/// @dev Smart wallets answer unknown calls in many ways
contract WalletMock {
    enum Answer {
        NOTHING,
        REVERT,
        ALL_GAS,
        GARBAGE,
        ZERO,
        LONG,
        REVERT_WITH_ONE,
        NOT_AN_ARRAY
    }

    Answer immutable answer;

    constructor(Answer _answer) {
        answer = _answer;
    }

    fallback() external {
        if (answer == Answer.REVERT) revert();
        if (answer == Answer.ALL_GAS) assembly { invalid() }
        if (answer == Answer.GARBAGE) assembly { return(0, 7) }
        if (answer == Answer.ZERO) {
            assembly {
                mstore(0, 0)
                return(0, 32)
            }
        }
        if (answer == Answer.LONG) {
            assembly {
                mstore(0, 1)
                return(0, 64)
            }
        }
        if (answer == Answer.REVERT_WITH_ONE) {
            assembly {
                mstore(0, 1)
                revert(0, 32)
            }
        }
        if (answer == Answer.NOT_AN_ARRAY) {
            assembly {
                mstore(0, 1)
                return(0, 32)
            }
        }
    }
}

/// @dev Says that it has a threshold, and answers to getOwners() with the given bytes
contract BadSafeMock {
    bytes internal owners;

    constructor(bytes memory _owners) {
        owners = _owners;
    }

    function getThreshold() external pure returns (uint256) {
        return 1;
    }

    function getOwners() external view virtual {
        bytes memory _owners = owners;
        assembly {
            return(add(_owners, 32), mload(_owners))
        }
    }
}

/// @dev The same, but the call fails
contract RevertingSafeMock is BadSafeMock {
    constructor(bytes memory _owners) BadSafeMock(_owners) { }

    function getOwners() external view override {
        bytes memory _owners = owners;
        assembly {
            revert(add(_owners, 32), mload(_owners))
        }
    }
}

contract BurningSafeMock is BadSafeMock("") {
    function getOwners() external view override {
        assembly {
            invalid()
        }
    }
}

/// @dev Not a Safe the first time that it is asked in a transaction, and a Safe with an ECDSA owner the next one. It tells them apart by the cost of a cold access.
contract TwoFacedAgent {
    uint160 internal probe = uint160(uint256(keccak256("probe")));

    fallback() external {
        address _probe = address(probe);
        uint256 _gas = gasleft();
        uint256 _balance = _probe.balance;
        if (_gas - gasleft() > 1000 + _balance) return;
        if (msg.sig == SafeMock.getOwners.selector) {
            assembly {
                mstore(0, 32)
                mstore(32, 1)
                mstore(64, 0x1111)
                return(0, 96)
            }
        }
        assembly {
            mstore(0, 1)
            return(0, 32)
        }
    }

    /// @dev Also works for the emergency multisig when _emergency is true
    function vote(
        address _multisig,
        uint256 _id,
        uint256 _times,
        bool _emergency
    )
        external
        returns (uint256 votes)
    {
        bytes memory _call = _emergency
            ? abi.encodeWithSignature("approve(uint256)", _id)
            : abi.encodeCall(Multisig.approve, (_id, false));
        for (uint256 i; i < _times; i++) {
            probe++;
            (bool _ok,) = _multisig.call(_call);
            if (_ok) votes++;
        }
    }
}
