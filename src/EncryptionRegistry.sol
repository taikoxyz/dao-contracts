// SPDX-License-Identifier: AGPL-3.0-or-later

pragma solidity ^0.8.17;

import { IEncryptionRegistry } from "./interfaces/IEncryptionRegistry.sol";
import { Addresslist } from "@aragon/osx/plugins/utils/Addresslist.sol";
import { Address } from "@openzeppelin/contracts/utils/Address.sol";
import { ERC165 } from "@openzeppelin/contracts/utils/introspection/ERC165.sol";
import { IERC165 } from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

/// @title EncryptionRegistry - Release 1, Build 1
/// @author Aragon Association - 2024
/// @notice A smart contract where accounts can register their libsodium public key for encryption purposes, as well as appointing an EOA
contract EncryptionRegistry is IEncryptionRegistry, ERC165 {
    struct RegisteredAccount {
        address appointedAgent;
        bytes32 publicKey;
    }

    /// @notice Allows to enumerate the addresses on the registry
    address[] public accountList;

    /// @notice The public key and (optional) appointed agent or each registered account
    mapping(address => RegisteredAccount) public accounts;

    /// @notice A reference to the account that appointed each agent
    mapping(address => address) public appointerOf;

    /// @dev The contract to check whether the caller is a multisig member
    Addresslist addresslist;

    constructor(Addresslist _addresslist) {
        if (!IERC165(address(_addresslist)).supportsInterface(type(Addresslist).interfaceId)) {
            revert InvalidAddressList();
        }

        addresslist = _addresslist;
    }

    /// @inheritdoc IEncryptionRegistry
    function appointAgent(address _newAgent) external {
        // Appointing ourselves is the same as unappointing
        if (_newAgent == msg.sender) _newAgent = address(0);

        address _appointer = appointerOf[_newAgent];
        if (!addresslist.isListed(msg.sender)) {
            revert MustBeListed();
        } else if (Address.isContract(_newAgent)) {
            revert CannotAppointContracts();
        } else if (addresslist.isListed(_newAgent)) {
            // Appointing an already listed signer is not allowed, as votes would be locked
            revert AlreadyListed();
        } else if (_newAgent == accounts[msg.sender].appointedAgent) {
            return; // done
        } else if (_appointer != address(0) && addresslist.isListed(_appointer)) {
            revert AlreadyAppointed();
        }

        // The account that appointed it is no longer listed, and has no way to release it
        if (_appointer != address(0)) _forget(_appointer);

        _register(msg.sender);
        _setAgent(msg.sender, _newAgent);
    }

    /// @inheritdoc IEncryptionRegistry
    function setOwnPublicKey(bytes32 _publicKey) external {
        if (!addresslist.isListed(msg.sender)) {
            revert MustBeListed();
        }
        // If someone else if appointed, the public key cannot be overriden.
        // The appointed value should be set to address(0) or msg.sender first.
        else if (
            accounts[msg.sender].appointedAgent != address(0)
                && accounts[msg.sender].appointedAgent != msg.sender
        ) {
            revert MustResetAppointedAgent();
        }

        _setPublicKey(msg.sender, _publicKey);
        emit PublicKeySet(msg.sender, _publicKey);
    }

    /// @inheritdoc IEncryptionRegistry
    function setPublicKey(address _accountOwner, bytes32 _publicKey) external {
        if (!addresslist.isListed(_accountOwner)) {
            revert MustBeListed();
        } else if (accounts[_accountOwner].appointedAgent != msg.sender) {
            revert MustBeAppointed();
        }

        _setPublicKey(_accountOwner, _publicKey);
        emit PublicKeySet(_accountOwner, _publicKey);
    }

    /// @inheritdoc IEncryptionRegistry
    function getRegisteredAccounts() external view returns (address[] memory) {
        return accountList;
    }

    /// @inheritdoc IEncryptionRegistry
    function getAppointedAgent(address _account) external view returns (address) {
        if (accounts[_account].appointedAgent != address(0)) {
            return accounts[_account].appointedAgent;
        }
        return _account;
    }

    /// @notice Removes the addresses on accountList which are not a signer on the SignerList, along with their appointed agent and their public key. The same for the signers whose agent has become a signer: they register again.
    /// @dev SignerList.addSigners() calls it after adding the signers, which is the only way for an appointed agent to become a signer. Anyone can call it.
    /// @dev SignerList.removeSigners() does not call it: an account that is removed and added back with no call in between keeps its agent and its public key, unless another signer has appointed that agent. See appointAgent().
    /// @dev It also decides who votes on the proposals that are open. An emergency payload that was encrypted for an agent can only be read by it, and from then on the signer that appointed it is the one that votes. See the README.
    function removeUnused() external {
        for (uint256 i = 0; i < accountList.length;) {
            address _account = accountList[i];
            address _agent = accounts[_account].appointedAgent;
            // An agent that has become a signer only votes for itself: nobody could vote for the account that appointed it
            if (
                !addresslist.isListed(_account)
                    || (_agent != address(0) && addresslist.isListed(_agent))
            ) {
                // Another account takes its place on the list
                _forget(_account);
                continue;
            }
            unchecked {
                i++;
            }
        }
    }

    /// @notice Checks if this or the parent contract supports an interface by its ID.
    /// @param _interfaceId The ID of the interface.
    /// @return Returns `true` if the interface is supported.
    function supportsInterface(bytes4 _interfaceId) public view virtual override returns (bool) {
        return _interfaceId == type(IEncryptionRegistry).interfaceId
            || super.supportsInterface(_interfaceId);
    }

    // Internal helpers

    function _setPublicKey(address _account, bytes32 _publicKey) internal {
        _register(_account);
        accounts[_account].publicKey = _publicKey;
    }

    /// @dev Adds the account to accountList, unless it is there already
    function _register(address _account) internal {
        for (uint256 i = 0; i < accountList.length;) {
            if (accountList[i] == _account) return;
            unchecked {
                i++;
            }
        }
        accountList.push(_account);
    }

    /// @dev Replaces the appointed agent of an account, or removes it when `_newAgent` is zero
    function _setAgent(address _account, address _newAgent) internal {
        address _currentAgent = accounts[_account].appointedAgent;
        if (_currentAgent != address(0)) {
            appointerOf[_currentAgent] = address(0);
        }
        // The old appointed agent should no longer be able to see new content
        accounts[_account].publicKey = bytes32(0);

        accounts[_account].appointedAgent = _newAgent;
        if (_newAgent != address(0)) {
            appointerOf[_newAgent] = _account;
        }
        emit AgentAppointed(_account, _newAgent);
    }

    /// @dev Clears the agent and the public key of an account, emits an event for each of them that it had, and takes it off accountList, so that SignerList.getEncryptionAgents() does not return it without a public key. The account registers again if it is a signer, or when it becomes one.
    function _forget(address _account) internal {
        RegisteredAccount memory _registered = accounts[_account];
        if (_registered.appointedAgent != address(0)) {
            appointerOf[_registered.appointedAgent] = address(0);
            emit AgentAppointed(_account, address(0));
        }
        if (_registered.publicKey != bytes32(0)) {
            emit PublicKeySet(_account, bytes32(0));
        }
        delete accounts[_account];

        for (uint256 i = 0; i < accountList.length;) {
            if (accountList[i] == _account) {
                // Swap it with the last element and remove it
                accountList[i] = accountList[accountList.length - 1];
                accountList.pop();
                return;
            }
            unchecked {
                i++;
            }
        }
    }
}
