// SPDX-License-Identifier: AGPL-3.0-or-later

pragma solidity ^0.8.17;

import { EncryptionRegistry } from "./EncryptionRegistry.sol";
import { SignerList } from "./SignerList.sol";
import { IEncryptionRegistry } from "./interfaces/IEncryptionRegistry.sol";
import { IEncryptionRegistryV2 } from "./interfaces/IEncryptionRegistryV2.sol";
import { ISignerList } from "./interfaces/ISignerList.sol";
import { ERC165 } from "@openzeppelin/contracts/utils/introspection/ERC165.sol";
import { IERC165 } from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

/// @dev The part of a Safe (1.1.1 or later) that tells who controls it
interface ISafe {
    function getOwners() external view returns (address[] memory);
    function getThreshold() external view returns (uint256);
    function getModulesPaginated(
        address start,
        uint256 pageSize
    )
        external
        view
        returns (address[] memory array, address next);
}

/// @title EncryptionRegistryV2
/// @notice Replaces the EncryptionRegistry through SignerList.updateSettings(). It keeps the interface that the SignerList and the web app use, and adds what a council of post-quantum accounts needs:
/// - Accounts with code can be appointed, because an EOA that retired its ECDSA key has code.
/// - A post-quantum public key next to the X25519 one, for the hybrid encryption of the emergency payloads.
/// - For a limited time, the DAO can accept the votes of the post-quantum seats that it approves, and of no other seat.
/// - A signer that leaves the SignerList and comes back starts again, also if nobody has called removeUnused() in between.
/// @dev The multisigs resolve who votes for whom through this contract on each approval. This is why the DAO can choose the seats without a change on them.
contract EncryptionRegistryV2 is IEncryptionRegistryV2, ERC165 {
    /// @dev Same layout as on the first version, so that accounts() returns the same.
    struct RegisteredAccount {
        address appointedAgent;
        bytes32 publicKey;
    }

    /// @notice Size of an ML-KEM-768 encapsulation key (FIPS 203)
    uint256 public constant PQ_PUBLIC_KEY_LENGTH = 1184;

    /// @notice The longest time that the DAO can require post-quantum accounts for, before it has to renew it.
    /// @dev A bound on the damage of a mistake: if no seat could vote, no proposal could undo it.
    uint256 public constant MAX_REQUIREMENT_PERIOD = 365 days;

    /// @dev A member Safe, a Safe that owns it, and the owners of the latter
    uint256 internal constant MAX_SAFE_DEPTH = 2;

    /// @dev Enough for a Safe with about 100 owners
    uint256 internal constant SAFE_CALL_GAS = 300_000;

    /// @dev Several times what a seat with nested Safes needs, and little enough for one seat not to use up a transaction
    uint256 internal constant SEAT_CHECK_GAS = 1_500_000;

    /// @dev Enough for an owner that is a Safe with tens of owners. One owner must not use up the gas of its seat
    uint256 internal constant OWNER_CHECK_GAS = 250_000;

    SignerList public immutable signerList;
    address public immutable dao;

    /// @inheritdoc IEncryptionRegistry
    address[] public accountList;

    /// @notice The public key and (optional) appointed agent or each registered account
    mapping(address => RegisteredAccount) public accounts;

    /// @notice The appointment as registered, whether the seat can vote or not
    mapping(address => address) public registeredAppointerOf;

    /// @inheritdoc IEncryptionRegistryV2
    uint64 public pqRequiredUntil;

    /// @inheritdoc IEncryptionRegistryV2
    /// @dev The seats of the previous rounds no longer count
    uint64 public pqRound;

    /// @dev The last round in which the DAO approved each seat
    mapping(address => uint64) internal pqApprovedRound;

    /// @dev The seats approved in the current round
    address[] internal pqSeats;

    mapping(address => bytes) internal pqPublicKeys;

    /// @dev The last block in which each account, or its agent, registered something. See removeUnused()
    mapping(address => uint256) internal registeredAtBlock;

    constructor(SignerList _signerList) {
        if (!IERC165(address(_signerList)).supportsInterface(type(ISignerList).interfaceId)) {
            revert InvalidAddressList();
        }
        signerList = _signerList;
        dao = address(_signerList.dao());
    }

    modifier onlyDao() {
        if (msg.sender != dao) revert OnlyDao();
        _;
    }

    /// @dev Before the DAO switches to this contract, and after it moves to another one, nothing that is written here has any effect. It fails instead of misleading the caller.
    modifier onlyInUse() {
        (EncryptionRegistry _current,) = signerList.settings();
        if (address(_current) != address(this)) revert NotInUse();
        _;
    }

    // Members

    /// @inheritdoc IEncryptionRegistry
    function appointAgent(address _newAgent) external onlyInUse {
        // Appointing ourselves is the same as unappointing
        if (_newAgent == msg.sender) _newAgent = address(0);

        address _previousAppointer = registeredAppointerOf[_newAgent];
        if (!signerList.isListed(msg.sender)) {
            revert MustBeListed();
        } else if (signerList.isListed(_newAgent)) {
            // Appointing an already listed signer is not allowed, as votes would be locked
            revert AlreadyListed();
        } else if (_newAgent == accounts[msg.sender].appointedAgent) {
            return; // done
        } else if (_previousAppointer != address(0) && signerList.isListed(_previousAppointer)) {
            revert AlreadyAppointed();
        } else if (
            _newAgent != address(0) && block.timestamp < pqRequiredUntil
                && isEcdsaControlled(_newAgent)
        ) {
            // Whoever breaks the ECDSA key of the agent could set its post-quantum key, and vote. Also while the requirement is suspended, because the DAO's approval of the seat counts again when it resumes
            revert MustBePostQuantum(_newAgent);
        }

        // The agent of a member that the DAO has removed is free
        if (_previousAppointer != address(0)) _forget(_previousAppointer);

        _register(msg.sender);
        _setAgent(msg.sender, _newAgent);
    }

    /// @inheritdoc IEncryptionRegistry
    function setOwnPublicKey(bytes32 _publicKey) external {
        if (!signerList.isListed(msg.sender)) {
            revert MustBeListed();
        } else if (accounts[msg.sender].appointedAgent != address(0)) {
            revert MustResetAppointedAgent();
        }
        _setPublicKey(msg.sender, _publicKey);
    }

    /// @inheritdoc IEncryptionRegistry
    function setPublicKey(address _accountOwner, bytes32 _publicKey) external {
        if (!signerList.isListed(_accountOwner)) {
            revert MustBeListed();
        } else if (accounts[_accountOwner].appointedAgent != msg.sender) {
            revert MustBeAppointed();
        }
        _setPublicKey(_accountOwner, _publicKey);
    }

    /// @inheritdoc IEncryptionRegistryV2
    function setPqPublicKey(
        address _accountOwner,
        bytes calldata _publicKey
    )
        external
        onlyInUse
    {
        if (!signerList.isListed(_accountOwner)) {
            revert MustBeListed();
        } else if (msg.sender != _voterOf(_accountOwner)) {
            revert MustBeAppointed();
        } else if (_publicKey.length != PQ_PUBLIC_KEY_LENGTH) {
            revert InvalidPqPublicKey();
        }

        _register(_accountOwner);
        pqPublicKeys[_accountOwner] = _publicKey;
        emit PqPublicKeySet(_accountOwner, _publicKey);
    }

    // DAO

    /// @inheritdoc IEncryptionRegistryV2
    function importAccounts(EncryptionRegistry _from) external onlyDao {
        if (accountList.length != 0) revert AlreadyImported();

        address[] memory _list = _from.getRegisteredAccounts();
        for (uint256 i = 0; i < _list.length; i++) {
            address _account = _list[i];
            (address _agent, bytes32 _publicKey) = _from.accounts(_account);
            // See removeUnused()
            if (!signerList.isListed(_account) || _isAgentListed(_agent)) continue;

            accountList.push(_account);
            accounts[_account] = RegisteredAccount(_agent, _publicKey);
            emit AgentAppointed(_account, _agent);
            emit PublicKeySet(_account, _publicKey);
            if (_agent != address(0)) registeredAppointerOf[_agent] = _account;
        }
    }

    /// @inheritdoc IEncryptionRegistryV2
    function requirePqUntil(uint64 _until, address[] calldata _members) external onlyDao {
        uint64 _round = ++pqRound;
        pqRequiredUntil = _until;
        delete pqSeats;
        emit PqRequired(_until);
        // It can always be ended, also while the SignerList uses another registry
        if (_until == 0) return;

        (EncryptionRegistry _current, uint16 _required) = signerList.settings();
        if (address(_current) != address(this)) {
            revert NotInUse();
        } else if (_until <= block.timestamp || _until > block.timestamp + MAX_REQUIREMENT_PERIOD) {
            revert InvalidRequirementPeriod();
        }

        uint256 _approved;
        for (uint256 i = 0; i < _members.length; i++) {
            // Whoever executes the proposal must not leave a seat out by sending little gas
            if (gasleft() < 2 * SEAT_CHECK_GAS) revert NotEnoughGas();

            // A member that is not ready is left out. Otherwise any of them could stop the proposal
            address _member = _members[i];
            if (pqApprovedRound[_member] == _round || !signerList.isListed(_member)) continue;
            try this.isPqSeat{ gas: SEAT_CHECK_GAS }(_member) returns (bool _ready) {
                if (!_ready) continue;
            } catch {
                continue;
            }

            pqApprovedRound[_member] = _round;
            pqSeats.push(_member);
            emit PqSeatApproved(_member, _until);
            _approved++;
        }
        // The council must be able to pass proposals right after this one
        if (_approved < _required) revert NotEnoughPqSeats(_required, _approved);
    }

    /// @notice Erases the agent and the keys of the accounts that are not a signer on the SignerList, and of the signers whose agent has become a signer too
    /// @dev Called by SignerList.addSigners() on the registry in use, after adding them. Anyone can call it, for example after the DAO removes signers.
    /// It also decides who votes on the proposals that are open. An emergency payload that was encrypted for an agent can only be read by it, and from then on the signer that appointed it is the one that votes. See the README.
    /// It cannot tell who left and came back while the SignerList used another registry. After a rollback, deploy a new contract and import again instead of returning to this one.
    function removeUnused() external {
        for (uint256 i = 0; i < accountList.length;) {
            address _account = accountList[i];
            // A signer that comes back must not get its old agent back. SignerList.removeSigners() does not call this function, so what a signer has when it is added is from its previous time.
            // What it has registered in the same block is new, because only a signer can register. What was imported in the same block may be old.
            // Within one block, a signer that is removed and added has not left, unless this runs in between
            // An agent that becomes a signer only votes for itself. Without the last condition, the signer that appointed it could not vote
            if (
                !signerList.isListed(_account)
                    || (registeredAtBlock[_account] != block.number
                        && !signerList.isListedAtBlock(_account, block.number - 1))
                    || _isAgentListed(accounts[_account].appointedAgent)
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

    // Views that the SignerList relies on

    /// @inheritdoc IEncryptionRegistry
    /// @dev Returns zero if the seat cannot vote for now. See registeredAppointerOf().
    function appointerOf(address _agent) external view returns (address) {
        address _account = registeredAppointerOf[_agent];
        return _account == address(0) || canVote(_account) ? _account : address(0);
    }

    /// @inheritdoc IEncryptionRegistry
    /// @dev Returns zero if the seat cannot vote for now. See accounts().
    function getAppointedAgent(address _account) external view returns (address) {
        return canVote(_account) ? _voterOf(_account) : address(0);
    }

    /// @inheritdoc IEncryptionRegistry
    function getRegisteredAccounts() external view returns (address[] memory) {
        return accountList;
    }

    // Views

    /// @inheritdoc IEncryptionRegistryV2
    function pqPublicKeyOf(address _account) external view returns (bytes memory) {
        return pqPublicKeys[_account];
    }

    /// @inheritdoc IEncryptionRegistryV2
    /// @dev The SignerList does not tell this contract when the DAO replaces signers. If too few approved seats remained and the requirement went on, no proposal could correct it until the end.
    function isPqRequired() public view returns (bool) {
        if (block.timestamp >= pqRequiredUntil) return false;

        (, uint16 _required) = signerList.settings();
        uint256 _listed;
        for (uint256 i = 0; i < pqSeats.length; i++) {
            if (signerList.isListed(pqSeats[i])) _listed++;
        }
        return _listed >= _required;
    }

    /// @inheritdoc IEncryptionRegistryV2
    /// @dev Must not call any account. The multisigs ask twice within an approval, first whether the agent can vote and then for whom. An account that answered each time in a different way could vote many times.
    function canVote(address _account) public view returns (bool) {
        if (!isPqRequired()) return true;
        return pqApprovedRound[_account] == pqRound && !_isEcdsaKeyAlive(_account)
            && !_isEcdsaKeyAlive(_voterOf(_account));
    }

    /// @inheritdoc IEncryptionRegistryV2
    function isPqSeat(address _account) public view returns (bool) {
        address _voter = _voterOf(_account);
        if (isEcdsaControlled(_account)) return false;
        if (_voter == _account) return true;
        // An agent that is also a member only votes for itself. Possible until removeUnused(), if it was added while the SignerList used another registry
        return !signerList.isListed(_voter) && !isEcdsaControlled(_voter);
    }

    /// @inheritdoc IEncryptionRegistryV2
    function isEcdsaControlled(address _account) public view returns (bool) {
        return _isEcdsaControlled(_account, MAX_SAFE_DEPTH);
    }

    /// @notice Checks if this or the parent contract supports an interface by its ID.
    /// @param _interfaceId The ID of the interface.
    /// @return Returns `true` if the interface is supported.
    function supportsInterface(bytes4 _interfaceId) public view virtual override returns (bool) {
        return _interfaceId == type(IEncryptionRegistry).interfaceId
            || _interfaceId == type(IEncryptionRegistryV2).interfaceId
            || super.supportsInterface(_interfaceId);
    }

    /// @dev Only for this contract to call itself with a limit of gas
    function isOwnerEcdsaControlled(
        address _owner,
        uint256 _depth
    )
        external
        view
        returns (bool)
    {
        return _isEcdsaControlled(_owner, _depth);
    }

    // Internal helpers

    /// @dev Zero stands for no agent, whatever the SignerList says about it
    function _isAgentListed(address _agent) internal view returns (bool) {
        return _agent != address(0) && signerList.isListed(_agent);
    }

    function _voterOf(address _account) internal view returns (address) {
        address _agent = accounts[_account].appointedAgent;
        return _agent == address(0) ? _account : _agent;
    }

    /// @dev A Safe is controlled by ECDSA keys if the owners that they control reach its threshold, or if it has a module enabled. Any other account with code is taken as post-quantum, because its signers cannot be known from here. This includes an EOA that retired its first key: the new one may be an ECDSA key too (EIP-8141), and it is not readable from another contract. People have to review the accounts of a seat before the DAO approves it, and the ones that its member appoints later.
    /// The fallback handler of a Safe is not checked. A Safe passes the calls that it does not know to this contract, which also answers for it when another Safe asks for its signature (EIP-1271). With an unusual handler, an outsider could sign for the Safe, or call that handler as the Safe. So people have to review the handler of each Safe too: the member, the agent, and the owners that are Safes.
    function _isEcdsaControlled(
        address _account,
        uint256 _depth
    )
        internal
        view
        returns (bool)
    {
        if (_isEcdsaKeyAlive(_account)) return true;

        uint256 _threshold = _thresholdOf(_account);
        if (_threshold == 0) return false;
        // Too many nested Safes to tell
        if (_depth == 0) return true;
        // A module acts for the Safe without its owners, and may have an ECDSA key of its own. It cannot be told from here
        if (!_hasNoModules(_account)) return true;

        (bool _ok, uint256[] memory _owners) = _ownersOf(_account);
        // It looks like a Safe, and the answer is not an array or is too long. It must not pass for another kind of wallet
        if (!_ok) return true;

        uint256 _controlled;
        for (uint256 i = 0; i < _owners.length; i++) {
            // An owner that cannot be checked counts as controlled
            try this.isOwnerEcdsaControlled{
                gas: OWNER_CHECK_GAS
            }(address(uint160(_owners[i])), _depth - 1) returns (
                bool _yes
            ) {
                if (!_yes) continue;
            } catch { }
            _controlled++;
        }
        return _controlled >= _threshold;
    }

    /// @dev The rule of EIP-8151: the ECDSA key of an address works while its code is empty or an EIP-7702 delegation (0xef0100 || address). An EOA that retired the key holds 0xef0101 || address (EIP-7851 and EIP-8141).
    /// Before EIP-8151 is active, ecrecover still accepts the retired key. The owner of a Safe is not post-quantum until then, whatever this returns, because that key can sign for the Safe.
    function _isEcdsaKeyAlive(address _account) internal view returns (bool) {
        uint256 _length = _account.code.length;
        return _length == 0 || (_length == 23 && _isEip7702Delegation(_account.code));
    }

    function _isEip7702Delegation(bytes memory _code) internal pure returns (bool) {
        return _code.length == 23 && _code[0] == 0xef && _code[1] == 0x01 && _code[2] == 0x00;
    }

    /// @dev Zero if the account is not a Safe. Never reverts, whatever it answers: a wallet may accept any call and return nothing, or use up all the gas that it gets.
    function _thresholdOf(address _account) internal view returns (uint256) {
        (bool _ok, bytes memory _data) =
            _account.staticcall{ gas: SAFE_CALL_GAS }(abi.encodeCall(ISafe.getThreshold, ()));
        return _ok && _data.length == 32 ? abi.decode(_data, (uint256)) : 0;
    }

    function _ownersOf(address _safe) internal view returns (bool, uint256[] memory) {
        (bool _ok, bytes memory _data) =
            _safe.staticcall{ gas: SAFE_CALL_GAS }(abi.encodeCall(ISafe.getOwners, ()));
        // The only encoding of an array: offset, length and one word per owner
        if (!_ok || _data.length < 64 || _data.length % 32 != 0) return (false, new uint256[](0));
        (uint256 _offset, uint256 _length) = abi.decode(_data, (uint256, uint256));
        if (_offset != 32 || _length != _data.length / 32 - 2) return (false, new uint256[](0));

        return (true, abi.decode(_data, (uint256[])));
    }

    /// @dev False also if the Safe does not answer as expected
    function _hasNoModules(address _safe) internal view returns (bool) {
        // Safe keeps its modules in a linked list that starts and ends with this address
        address _sentinel = address(1);
        (bool _ok, bytes memory _data) = _safe.staticcall{
            gas: SAFE_CALL_GAS
        }(abi.encodeCall(ISafe.getModulesPaginated, (_sentinel, 1)));
        // The only encoding of an empty array, followed by the end of the list
        return _ok && keccak256(_data) == keccak256(abi.encode(new address[](0), _sentinel));
    }

    /// @dev Replaces the agent of an account, or removes it (zero), and erases its keys. As on the first version, AgentAppointed stands for both
    function _setAgent(address _account, address _agent) internal {
        delete registeredAppointerOf[accounts[_account].appointedAgent];
        // The keys too: the old agent should no longer be able to see new content
        accounts[_account] = RegisteredAccount(_agent, 0);
        delete pqPublicKeys[_account];
        if (_agent != address(0)) registeredAppointerOf[_agent] = _account;
        emit AgentAppointed(_account, _agent);
    }

    /// @dev Erases all that an account has registered, and takes it off the list. Same events as on the first version, one for each thing that it had
    function _forget(address _account) internal {
        RegisteredAccount memory _registered = accounts[_account];
        if (_registered.appointedAgent != address(0)) {
            delete registeredAppointerOf[_registered.appointedAgent];
            emit AgentAppointed(_account, address(0));
        }
        if (_registered.publicKey != 0) emit PublicKeySet(_account, 0);
        if (pqPublicKeys[_account].length != 0) emit PqPublicKeySet(_account, "");
        delete accounts[_account];
        delete pqPublicKeys[_account];

        for (uint256 i = 0; i < accountList.length; i++) {
            if (accountList[i] != _account) continue;
            // Swap it with the last element and remove it
            accountList[i] = accountList[accountList.length - 1];
            accountList.pop();
            return;
        }
    }

    function _setPublicKey(address _account, bytes32 _publicKey) internal onlyInUse {
        _register(_account);
        accounts[_account].publicKey = _publicKey;
        emit PublicKeySet(_account, _publicKey);
    }

    function _register(address _account) internal {
        registeredAtBlock[_account] = block.number;
        for (uint256 i = 0; i < accountList.length; i++) {
            if (accountList[i] == _account) return;
        }
        accountList.push(_account);
    }
}
