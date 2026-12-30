// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

// The other console of this version of forge-std prints nothing when there is a number
import { EmergencyMultisig } from "../src/EmergencyMultisig.sol";
import { EncryptionRegistry } from "../src/EncryptionRegistry.sol";
import { EncryptionRegistryV2 } from "../src/EncryptionRegistryV2.sol";
import { Multisig } from "../src/Multisig.sol";
import { OptimisticTokenVotingPlugin } from "../src/OptimisticTokenVotingPlugin.sol";
import { SignerList } from "../src/SignerList.sol";
import { UpgradeChecks } from "../src/UpgradeChecks.sol";
import { StandardProposalCondition } from "../src/conditions/StandardProposalCondition.sol";
import { Seat, SeatReader } from "./SeatReader.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";
import { Address } from "@openzeppelin/contracts/utils/Address.sol";
import { Script, console2 as console } from "forge-std/Script.sol";

/// @dev The cheatcode only reads, but forge-std does not declare it as a view
interface VmRpc {
    function rpc(
        string calldata _method,
        string calldata _params
    )
        external
        view
        returns (bytes memory);
}

/// @notice Deploys the contracts of the upgrade, prints the actions of each DAO proposal and checks the result. It only needs a deployer with gas: nothing changes on the DAO until its proposals are executed.
/// @dev forge script script/PqaiUpgrade.s.sol --rpc-url $RPC_URL --broadcast --verify (plus the signer flags)
///      forge script script/PqaiUpgrade.s.sol --rpc-url $RPC_URL --sig "check(address,address,address[])" <registry> <condition> "[<member>,...]"
///      forge script script/PqaiUpgrade.s.sol --rpc-url $RPC_URL --sig "printProposal2(address,address,uint64,address[],address[])" <registry> <checks> <until> "[<member>,...]" "[<left out>,...]"
///      forge script script/PqaiUpgrade.s.sol --rpc-url $RPC_URL --sig "printRollback(address,address,address[])" <registry> <checks> "[<member>,...]"
contract PqaiUpgradeScript is Script {
    struct Deployment {
        DAO dao;
        Multisig multisig;
        EmergencyMultisig emergencyMultisig;
        OptimisticTokenVotingPlugin optimisticPlugin;
        SignerList signerList;
        EncryptionRegistry registryV1;
    }

    bytes32 internal constant PROPOSER = keccak256("PROPOSER_PERMISSION");

    /// @notice The contracts of the DAO on mainnet. The local tests override it.
    function deployment() public view virtual returns (Deployment memory) {
        return Deployment({
            dao: DAO(payable(0x9CDf589C941ee81D75F34d3755671d614f7cf261)),
            multisig: Multisig(0xD7dA1C25E915438720692bC55eb3a7170cA90321),
            emergencyMultisig: EmergencyMultisig(0x2AffADEb2ef5e1F2a7F58964ee191F1e88317ECd),
            optimisticPlugin: OptimisticTokenVotingPlugin(
                0x989E348275b659d36f8751ea1c10D146211650BE
            ),
            signerList: SignerList(0x0F95E6968EC1B28c794CF1aD99609431de5179c2),
            registryV1: EncryptionRegistry(0x2eFDb93a3B87b930E553d504db67Ee41c69C42d1)
        });
    }

    function run() external {
        require(address(deployment().signerList).code.length != 0, "The DAO is not on this network");

        vm.startBroadcast();
        (EncryptionRegistryV2 _v2, StandardProposalCondition _condition, UpgradeChecks _checks) =
            deploy();
        vm.stopBroadcast();

        console.log("EncryptionRegistryV2", address(_v2));
        console.log("StandardProposalCondition", address(_condition));
        console.log("UpgradeChecks", address(_checks));
        console.log("Members that have to register again:", unregistered(deployment().registryV1));
        _print("Proposal 1", proposal1(_v2, _condition, _checks));
    }

    function deploy()
        public
        returns (
            EncryptionRegistryV2 v2_,
            StandardProposalCondition condition_,
            UpgradeChecks checks_
        )
    {
        Deployment memory _d = deployment();
        v2_ = new EncryptionRegistryV2(_d.signerList);
        (,, uint32 _duration,,) = _d.multisig.multisigSettings();
        condition_ = new StandardProposalCondition(_duration);
        checks_ = new UpgradeChecks();
    }

    /// @notice Switches the registry and puts the minimum duration of the standard proposals in force. In this order. If the DAO changes the settings that it relies on before the execution, or takes the permission from the standard multisig, it reverts: then deploy and make it again.
    function proposal1(
        EncryptionRegistryV2 _v2,
        StandardProposalCondition _condition,
        UpgradeChecks _checks
    )
        public
        view
        returns (IDAO.Action[] memory actions_)
    {
        Deployment memory _d = deployment();
        address _plugin = address(_d.optimisticPlugin);
        address _multisig = address(_d.multisig);

        actions_ = new IDAO.Action[](7);
        actions_[0] = _requireSettings(_checks, address(_d.registryV1));
        actions_[1] = _checkAction(
            _checks, abi.encodeCall(UpgradeChecks.requireDuration, (_d.multisig, _condition))
        );
        actions_[2] = _checkAction(
            _checks,
            abi.encodeCall(UpgradeChecks.requirePermission, (_d.dao, _plugin, _multisig, PROPOSER))
        );
        actions_[3] = _action(
            address(_v2), abi.encodeCall(EncryptionRegistryV2.importAccounts, (_d.registryV1))
        );
        actions_[4] = _useRegistry(address(_v2));
        // Granting with a condition reverts while there is a grant without one
        actions_[5] =
            _action(address(_d.dao), abi.encodeCall(_d.dao.revoke, (_plugin, _multisig, PROPOSER)));
        actions_[6] = _action(
            address(_d.dao),
            abi.encodeCall(_d.dao.grantWithCondition, (_plugin, _multisig, PROPOSER, _condition))
        );
    }

    /// @notice Starts or extends the requirement of post-quantum seats for the given members. Zero and an empty list end it.
    /// @dev Review the new key or wallet of each member and agent before: isPqSeat() does not see them.
    /// A member that has not migrated must not be named. Whoever breaks its key before the execution could migrate it, and the DAO would approve the seat. The registry only ensures minSignerListLength seats, so the approvals of both multisigs are compared here too. If the same proposal changes these settings, compare them by hand.
    /// The approvals that were given before the execution still count, also the ones of ECDSA keys. Look at the open proposals of both multisigs before executing it.
    /// It reverts if the DAO has set or ended the requirement or changed the members since it was made, and if too few seats remain for the approvals that the multisigs need by then.
    /// The actions of the same proposal that add or remove members go before these.
    /// @param _members The ones that can vote from then on
    /// @param _leftOut The other members, which are left out on purpose. Both lists together are the members at the time of the execution, or it reverts.
    function proposal2(
        EncryptionRegistryV2 _v2,
        UpgradeChecks _checks,
        uint64 _until,
        address[] memory _members,
        address[] memory _leftOut
    )
        public
        view
        returns (IDAO.Action[] memory actions_)
    {
        address[] memory _all = _join(_members, _leftOut);
        _requireDistinct(_all);
        for (uint256 i = 0; i < _members.length; i++) {
            require(isReady(_v2, _members[i]), "A member is not ready");
        }

        actions_ = new IDAO.Action[](_until == 0 ? 2 : 4);
        actions_[0] = _checkAction(
            _checks, abi.encodeCall(UpgradeChecks.requirePqRound, (_v2, _v2.pqRound()))
        );
        IDAO.Action memory _require = _action(
            address(_v2), abi.encodeCall(EncryptionRegistryV2.requirePqUntil, (_until, _members))
        );
        // It can always be ended
        if (_until == 0) {
            actions_[1] = _require;
            return actions_;
        }

        Deployment memory _d = deployment();
        (EncryptionRegistry _current,) = _d.signerList.settings();
        require(address(_current) == address(_v2), "The SignerList uses another registry");
        require(_members.length >= _seatsNeeded(_d), "Too few members");
        // The registry looks at the date when the proposal is executed, today or after the longest wait
        require(_until > block.timestamp + longestWait(), "The date is too early");
        require(
            _until <= block.timestamp + _v2.MAX_REQUIREMENT_PERIOD(), "The date is too far away"
        );
        // This one does not pass yet if the same proposal changes the members. With any other error, the checks are older: they do not have it, or it asks for the SignerList
        actions_[1] =
            _action(address(_checks), abi.encodeCall(UpgradeChecks.requireMembers, (_v2, _all)));
        (bool _ok, bytes memory _error) = address(_checks).staticcall(actions_[1].data);
        require(
            _ok || bytes4(_error) == UpgradeChecks.MembersChanged.selector,
            "The checks are out of date"
        );
        actions_[2] = _require;
        // Nothing calls this one here, because it does not pass before the requirement
        actions_[3] = _action(
            address(_checks),
            abi.encodeCall(
                UpgradeChecks.requireSeats, (_v2, _members, _d.multisig, _d.emergencyMultisig)
            )
        );
    }

    /// @notice How long it takes to execute a standard proposal, if the approvals come at the last moment and the L2 takes part in the veto. A requirement that ends before could not be renewed on the standard path either.
    function longestWait() public view returns (uint256) {
        Deployment memory _d = deployment();
        (,, uint32 _duration,, uint32 _expiration) = _d.multisig.multisigSettings();
        (,, uint32 _exitWindow,, uint32 _l2GracePeriod,) = _d.optimisticPlugin.governanceSettings();
        return uint256(_expiration) + _duration + _exitWindow + _l2GracePeriod;
    }

    /// @notice Whether the registry would approve the seat, with the gas that it gives to the check
    function isReady(EncryptionRegistryV2 _v2, address _member) public view returns (bool) {
        return seatOf(_v2, _member).ready;
    }

    /// @notice The state of a seat, as the node of the RPC endpoint sees it.
    /// @dev Nothing else here may read the code of a member, an agent or an owner. The EVM of Foundry may not know the code of an account that retired its ECDSA key (0xef0101 || address): 1.4.2 and 1.7.1 stop when they load it, and in 1.11.0 a call to it burns all of its gas, so that a Safe with several of them would not look ready.
    /// The local tests override it.
    function seatOf(
        EncryptionRegistryV2 _v2,
        address _member
    )
        public
        view
        virtual
        returns (Seat memory)
    {
        return abi.decode(
            _askNode(abi.encodePacked(type(SeatReader).creationCode, abi.encode(_v2, _member))),
            (Seat)
        );
    }

    /// @dev Runs the creation of a contract on the node, at the block of the fork, and returns what it returns. If the node fails, this reverts.
    function _askNode(bytes memory _initCode) internal view returns (bytes memory) {
        return VmRpc(address(vm))
            .rpc(
                "eth_call",
                string.concat(
                    '[{"data":"', vm.toString(_initCode), '"},"', _quantity(block.number), '"]'
                )
            );
    }

    /// @dev JSON-RPC wants numbers in hexadecimal and without leading zeros
    function _quantity(uint256 _number) internal pure returns (string memory) {
        bytes16 _digits = "0123456789abcdef";
        bytes memory _text;
        do {
            _text = abi.encodePacked(_digits[_number & 15], _text);
            _number >>= 4;
        } while (_number != 0);
        return string.concat("0x", string(_text));
    }

    function printProposal2(
        EncryptionRegistryV2 _v2,
        UpgradeChecks _checks,
        uint64 _until,
        address[] memory _members,
        address[] memory _leftOut
    )
        external
        view
    {
        _print("Proposal 2", proposal2(_v2, _checks, _until, _members, _leftOut));
        // Everybody can vote after the end
        if (_until == 0) return;
        console.log("Approvals that were given before the execution still count.");
        console.log("Settle the open proposals of both multisigs before.");
        console.log("Run this again right before the execution, and compare the warnings.");

        for (uint256 i = 0; i < _leftOut.length; i++) {
            console.log("Left out, and could not vote any more:", _leftOut[i]);
        }

        // The rest is only right if previous actions of the same proposal change the members
        SignerList _signerList = deployment().signerList;
        address[] memory _all = _join(_members, _leftOut);
        for (uint256 i = 0; i < _all.length; i++) {
            if (!_signerList.isListed(_all[i])) {
                console.log("WARNING: reverts unless it adds this member before:", _all[i]);
            }
        }
        (address[] memory _missing, uint256 _unknown) = unnamed(_v2, _all);
        for (uint256 i = 0; i < _missing.length; i++) {
            console.log("WARNING: reverts unless it removes this member before:", _missing[i]);
        }
        if (_unknown != 0) {
            console.log(
                "WARNING: reverts unless it removes other members before, not registered:", _unknown
            );
        }
    }

    /// @notice The members that a list does not name: the registered ones, and how many others there are. The SignerList tells the number of its members, and not who they are.
    /// @param _members Without repetitions
    function unnamed(
        EncryptionRegistryV2 _v2,
        address[] memory _members
    )
        public
        view
        returns (address[] memory missing_, uint256 unknown_)
    {
        SignerList _signerList = deployment().signerList;
        unknown_ = _signerList.addresslistLength();
        for (uint256 i = 0; i < _members.length; i++) {
            if (_signerList.isListed(_members[i])) unknown_--;
        }

        address[] memory _all = _v2.getRegisteredAccounts();
        missing_ = new address[](_all.length);
        uint256 _count;
        for (uint256 i = 0; i < _all.length; i++) {
            bool _named = !_signerList.isListed(_all[i]);
            for (uint256 j = 0; j < _members.length && !_named; j++) {
                _named = _all[i] == _members[j];
            }
            if (!_named) missing_[_count++] = _all[i];
        }
        unknown_ -= _count;
        assembly {
            mstore(missing_, _count)
        }
    }

    /// @notice Goes back to the first registry, with the data that it holds by then. It also ends the requirement, which would otherwise be in force again if the DAO returned to this registry. Like proposal 2, it reverts if the DAO has set or ended the requirement since it was made.
    /// @dev Use printRollback(), which tells for whom the first registry has other data.
    function rollback(
        EncryptionRegistryV2 _v2,
        UpgradeChecks _checks
    )
        public
        view
        returns (IDAO.Action[] memory actions_)
    {
        IDAO.Action[] memory _end = proposal2(_v2, _checks, 0, new address[](0), new address[](0));
        actions_ = new IDAO.Action[](4);
        actions_[0] = _requireSettings(_checks, address(_v2));
        actions_[1] = _end[0];
        actions_[2] = _end[1];
        actions_[3] = _useRegistry(address(deployment().registryV1));
    }

    /// @notice Prints the rollback, and a warning for each member that has changed something since the switch: the first registry does not know it. An agent that was replaced, perhaps because its key leaked, would vote again.
    /// @dev Make it when it is needed and not before. The members can correct their data on the first registry while the second one is in use, and then there is no warning about them. The first registry rejects agents with code: a member with such an agent has to remove the old one there, and votes itself after the rollback.
    /// The warnings are only true when they are printed, and nothing on chain repeats them: if a member that changes its agent stopped the rollback, any member could prevent it. So run this again right before the execution, and prefer the emergency path. On the standard path it waits for weeks, and then anyone can execute it.
    /// No warning does not mean that nothing is left if a member has left and come back since the switch. The first registry on mainnet is older than the rules for that, and this only sees what it has for each member today. In that case, deploy a new registry instead.
    /// @param _members Every member. See check()
    function printRollback(
        EncryptionRegistryV2 _v2,
        UpgradeChecks _checks,
        address[] memory _members
    )
        external
        view
    {
        _print("Rollback of the registry", rollback(_v2, _checks));
        console.log(
            "Only for a council whose members have not left and come back since the switch."
        );
        console.log("Otherwise deploy a new registry: the warnings below do not cover that case.");
        console.log("They are only true now. Run this again right before the execution.");
        console.log("Prefer the emergency path: anyone can execute a standard proposal.");
        console.log("Until then, whoever changes its agent does it on the first registry too.");

        EncryptionRegistry _v1 = deployment().registryV1;
        (address[] memory _voters, address[] memory _keys) = differences(_v2, _members);
        for (uint256 i = 0; i < _voters.length; i++) {
            address _voter = voterOn(_v1, _voters[i]);
            console.log("WARNING: another account would vote for the member", _voters[i]);
            console.log("  now:  ", voterOn(EncryptionRegistry(address(_v2)), _voters[i]));
            if (_voter == address(0)) console.log("  after: nobody");
            else console.log("  after:", _voter);
        }
        for (uint256 i = 0; i < _keys.length; i++) {
            console.log("WARNING: another X25519 key for the member", _keys[i]);
        }
    }

    /// @notice The members for whom the first registry does not have the same as the second one
    /// @dev It compares what both have for the members, and not what the first one may still have for earlier agents. See printRollback()
    /// @param _members Every member. See check()
    /// @return voters_ Another account would vote for them, or nobody
    /// @return keys_ The emergency payloads would be encrypted for another X25519 key, or could not be
    function differences(
        EncryptionRegistryV2 _v2,
        address[] memory _members
    )
        public
        view
        returns (address[] memory voters_, address[] memory keys_)
    {
        _requireAllMembers(_members);
        EncryptionRegistry _v1 = deployment().registryV1;
        EncryptionRegistry _current = EncryptionRegistry(address(_v2));

        voters_ = new address[](_members.length);
        keys_ = new address[](_members.length);
        uint256 _voters;
        uint256 _keys;
        for (uint256 i = 0; i < _members.length; i++) {
            address _member = _members[i];
            if (voterOn(_v1, _member) != voterOn(_current, _member)) {
                voters_[_voters++] = _member;
            }
            (, bytes32 _before) = _v1.accounts(_member);
            (, bytes32 _now) = _current.accounts(_member);
            if (_before != _now) keys_[_keys++] = _member;
        }
        assembly {
            mstore(voters_, _voters)
            mstore(keys_, _keys)
        }
    }

    /// @notice Who votes for a member if the SignerList uses the given registry. Zero if nobody can, because its agent is a member too and only votes for itself. It does not consider the requirement, which the rollback ends.
    function voterOn(
        EncryptionRegistry _registry,
        address _member
    )
        public
        view
        returns (address)
    {
        (address _agent,) = _registry.accounts(_member);
        if (_agent == address(0)) return _member;
        return deployment().signerList.isListed(_agent) ? address(0) : _agent;
    }

    /// @notice How many members have to register on the second version, or again if this is about the first one: they have no X25519 key, so the emergency payloads cannot be encrypted for them.
    /// @dev Someone who left and came back may be missing, even if the first registry still returns their data. And the import leaves out the agent and the key of a member whose agent is a member too.
    function unregistered(EncryptionRegistry _registry) public view returns (uint256) {
        SignerList _signerList = deployment().signerList;
        address[] memory _members = _registry.getRegisteredAccounts();
        uint256 _registered;
        for (uint256 i = 0; i < _members.length; i++) {
            // The registry keeps a removed signer until the next one is added
            if (!_signerList.isListed(_members[i])) continue;
            (address _agent, bytes32 _key) = _registry.accounts(_members[i]);
            if (_key == 0 || (_agent != address(0) && _signerList.isListed(_agent))) continue;
            _registered++;
        }
        return _signerList.addresslistLength() - _registered;
    }

    /// @notice Reverts unless proposal 1 has been executed as expected. Prints the state of each seat.
    /// @param _members Every member, also the ones that are not registered. The SignerList does not tell who they are, only its events do, and a list that is not complete is rejected.
    /// @return ready_ The seats that proposal 2 can name today
    /// @return unregistered_ See unregistered()
    function check(
        EncryptionRegistryV2 _v2,
        StandardProposalCondition _condition,
        address[] memory _members
    )
        public
        view
        returns (uint256 ready_, uint256 unregistered_)
    {
        Deployment memory _d = deployment();
        _requireAllMembers(_members);

        (EncryptionRegistry _current, uint16 _minLength) = _d.signerList.settings();
        require(address(_current) == address(_v2), "The SignerList uses another registry");
        require(
            _d.dao
                .hasPermission(
                    address(_d.optimisticPlugin), address(_d.emergencyMultisig), PROPOSER, ""
                ),
            "Emergency path lost"
        );
        (,, uint32 _duration,,) = _d.multisig.multisigSettings();
        require(_canPropose(_d, _duration), "The multisig cannot create proposals");
        require(!_canPropose(_d, _duration - 1), "The condition is not in force");
        require(
            _condition.isGranted(address(0), address(0), 0, _createCall(_duration)),
            "Unexpected condition"
        );

        if (_minLength < _minApprovals(_d)) {
            console.log("WARNING: minSignerListLength is below the approvals needed");
        }

        bool _required = _v2.isPqRequired();
        console.log("Post-quantum seats are required:", _required);
        // It has a date, and too few of the approved members are still listed
        if (!_required && block.timestamp < _v2.pqRequiredUntil()) {
            console.log("WARNING: the requirement is suspended");
        }

        for (uint256 i = 0; i < _members.length; i++) {
            Seat memory _seat = seatOf(_v2, _members[i]);
            _printSeat(_v2, _members[i], _seat);
            if (_seat.ready) {
                ready_++;
            } else if (_seat.postQuantum) {
                console.log("  WARNING: the registry has too little gas to check its Safes");
            } else if (_required && _seat.canVote) {
                console.log("  WARNING: approved, and ECDSA controls it again");
            }
        }
        console.log("Seats ready for proposal 2:", ready_, "needed:", _seatsNeeded(_d));
        unregistered_ = unregistered(EncryptionRegistry(address(_v2)));
        console.log("Members that have to register:", unregistered_);
    }

    function _printSeat(
        EncryptionRegistryV2 _v2,
        address _member,
        Seat memory _seat
    )
        internal
        view
    {
        (address _agent, bytes32 _key) = _v2.accounts(_member);
        address _voter = _agent == address(0) ? _member : _agent;
        console.log("Member", _member, "voter", _voter);
        console.log("  ECDSA controls the member:", _seat.ecdsaControlsMember);
        console.log("  ECDSA controls the voter: ", _seat.ecdsaControlsVoter);
        console.log(
            "  X25519 key:", _key != 0, "ML-KEM key:", _v2.pqPublicKeyOf(_member).length != 0
        );
    }

    function _requireAllMembers(address[] memory _members) internal view {
        SignerList _signerList = deployment().signerList;
        _requireDistinct(_members);
        for (uint256 i = 0; i < _members.length; i++) {
            require(_signerList.isListed(_members[i]), "Not a member");
        }
        require(_members.length == _signerList.addresslistLength(), "A member is missing");
    }

    function _join(
        address[] memory _first,
        address[] memory _second
    )
        internal
        pure
        returns (address[] memory all_)
    {
        all_ = new address[](_first.length + _second.length);
        for (uint256 i = 0; i < all_.length; i++) {
            all_[i] = i < _first.length ? _first[i] : _second[i - _first.length];
        }
    }

    function _requireDistinct(address[] memory _members) internal pure {
        for (uint256 i = 0; i < _members.length; i++) {
            for (uint256 j = 0; j < i; j++) {
                require(_members[i] != _members[j], "A member is repeated");
            }
        }
    }

    /// @dev So that the registry accepts the proposal, and both multisigs can pass the next one
    function _seatsNeeded(Deployment memory _d) internal view returns (uint256) {
        (, uint16 _minLength) = _d.signerList.settings();
        uint256 _approvals = _minApprovals(_d);
        return _minLength > _approvals ? _minLength : _approvals;
    }

    /// @dev The highest of both multisigs
    function _minApprovals(Deployment memory _d) internal view returns (uint256) {
        (, uint16 _standard,,,) = _d.multisig.multisigSettings();
        (, uint16 _emergency,,) = _d.emergencyMultisig.multisigSettings();
        return _standard > _emergency ? _standard : _emergency;
    }

    function _canPropose(Deployment memory _d, uint64 _duration) internal view returns (bool) {
        return _d.dao
            .hasPermission(
                address(_d.optimisticPlugin), address(_d.multisig), PROPOSER, _createCall(_duration)
            );
    }

    function _createCall(uint64 _duration) internal pure returns (bytes memory) {
        return abi.encodeCall(
            OptimisticTokenVotingPlugin.createProposal, ("", new IDAO.Action[](0), 0, _duration)
        );
    }

    /// @dev Stops the proposal if the DAO changes the settings of the SignerList after it is made, because _useRegistry() would undo it. Then make it again.
    function _requireSettings(
        UpgradeChecks _checks,
        address _registry
    )
        internal
        view
        returns (IDAO.Action memory)
    {
        SignerList _signerList = deployment().signerList;
        (, uint16 _minLength) = _signerList.settings();
        return _checkAction(
            _checks,
            abi.encodeCall(
                UpgradeChecks.requireSignerListSettings,
                (_signerList, EncryptionRegistry(_registry), _minLength)
            )
        );
    }

    /// @dev It has to pass now too. The DAO does not notice a call to an address without code, so with a wrong address the proposal would pass unchecked.
    function _checkAction(
        UpgradeChecks _checks,
        bytes memory _data
    )
        internal
        view
        returns (IDAO.Action memory)
    {
        Address.functionStaticCall(address(_checks), _data);
        return _action(address(_checks), _data);
    }

    /// @dev The settings go together, so this one has the minimum length of today. See _requireSettings()
    function _useRegistry(address _registry) internal view returns (IDAO.Action memory) {
        SignerList _signerList = deployment().signerList;
        (, uint16 _minLength) = _signerList.settings();
        return _action(
            address(_signerList),
            abi.encodeCall(
                SignerList.updateSettings,
                (SignerList.Settings(EncryptionRegistry(_registry), _minLength))
            )
        );
    }

    function _action(
        address _to,
        bytes memory _data
    )
        internal
        pure
        returns (IDAO.Action memory)
    {
        return IDAO.Action({ to: _to, value: 0, data: _data });
    }

    function _print(string memory _title, IDAO.Action[] memory _actions) internal view {
        console.log(_title);
        for (uint256 i = 0; i < _actions.length; i++) {
            console.log("  to", _actions[i].to);
            console.logBytes(_actions[i].data);
        }
    }
}
