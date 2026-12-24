// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

// The other console of this version of forge-std prints nothing when there is a number
import { EmergencyMultisig } from "../src/EmergencyMultisig.sol";
import { EncryptionRegistry } from "../src/EncryptionRegistry.sol";
import { EncryptionRegistryV2 } from "../src/EncryptionRegistryV2.sol";
import { Multisig } from "../src/Multisig.sol";
import { OptimisticTokenVotingPlugin } from "../src/OptimisticTokenVotingPlugin.sol";
import { SignerList } from "../src/SignerList.sol";
import { StandardProposalCondition } from "../src/conditions/StandardProposalCondition.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";
import { Script, console2 as console } from "forge-std/Script.sol";

/// @notice Deploys the contracts of the upgrade, prints the actions of each DAO proposal and checks the result. It only needs a deployer with gas: nothing changes on the DAO until its proposals are executed.
/// @dev forge script script/PqaiUpgrade.s.sol --rpc-url $RPC_URL --broadcast --verify (plus the signer flags)
///      forge script script/PqaiUpgrade.s.sol --rpc-url $RPC_URL --sig "check(address,address,address[])" <registry> <condition> "[<member>,...]"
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
        (EncryptionRegistryV2 _v2, StandardProposalCondition _condition) = deploy();
        vm.stopBroadcast();

        console.log("EncryptionRegistryV2", address(_v2));
        console.log("StandardProposalCondition", address(_condition));
        console.log("Members that have to register again:", unregistered(deployment().registryV1));
        _print("Proposal 1", proposal1(_v2, _condition));
        _print("Rollback of the registry", rollback(_v2));
    }

    function deploy()
        public
        returns (EncryptionRegistryV2 v2_, StandardProposalCondition condition_)
    {
        Deployment memory _d = deployment();
        v2_ = new EncryptionRegistryV2(_d.signerList);
        (,, uint32 _duration,,) = _d.multisig.multisigSettings();
        condition_ = new StandardProposalCondition(_duration);
    }

    /// @notice Switches the registry and puts the minimum duration of the standard proposals in force. In this order.
    function proposal1(
        EncryptionRegistryV2 _v2,
        StandardProposalCondition _condition
    )
        public
        view
        returns (IDAO.Action[] memory actions_)
    {
        Deployment memory _d = deployment();
        address _plugin = address(_d.optimisticPlugin);
        address _multisig = address(_d.multisig);

        actions_ = new IDAO.Action[](4);
        actions_[0] = _action(
            address(_v2), abi.encodeCall(EncryptionRegistryV2.importAccounts, (_d.registryV1))
        );
        actions_[1] = _useRegistry(address(_v2));
        // Granting with a condition reverts while there is a grant without one
        actions_[2] =
            _action(address(_d.dao), abi.encodeCall(_d.dao.revoke, (_plugin, _multisig, PROPOSER)));
        actions_[3] = _action(
            address(_d.dao),
            abi.encodeCall(_d.dao.grantWithCondition, (_plugin, _multisig, PROPOSER, _condition))
        );
    }

    /// @notice Starts or extends the requirement of post-quantum seats for the given members. Zero and an empty list end it.
    /// @dev Review the new key or wallet of each member and agent before: isPqSeat() does not see them.
    /// A member that has not migrated must not be named. Whoever breaks its key before the execution could migrate it, and the DAO would approve the seat. The registry only ensures minSignerListLength seats, so the approvals of both multisigs are compared here too. If the same proposal changes these settings, compare them by hand.
    function proposal2(
        EncryptionRegistryV2 _v2,
        uint64 _until,
        address[] memory _members
    )
        public
        view
        returns (IDAO.Action[] memory actions_)
    {
        _requireDistinct(_members);
        for (uint256 i = 0; i < _members.length; i++) {
            require(_v2.isPqSeat(_members[i]), "A member is not ready");
        }
        if (_until != 0) {
            require(_members.length >= _seatsNeeded(deployment()), "Too few members");
        }

        actions_ = new IDAO.Action[](1);
        actions_[0] = _action(
            address(_v2), abi.encodeCall(EncryptionRegistryV2.requirePqUntil, (_until, _members))
        );
    }

    /// @notice forge script ... --sig "printProposal2(address,uint64,address[])" <registry> <until> "[<member>,...]"
    function printProposal2(
        EncryptionRegistryV2 _v2,
        uint64 _until,
        address[] memory _members
    )
        external
        view
    {
        _print("Proposal 2", proposal2(_v2, _until, _members));
        // Everybody can vote after the end
        if (_until == 0) return;

        SignerList _signerList = deployment().signerList;
        for (uint256 i = 0; i < _members.length; i++) {
            // Only right if a previous action of the same proposal adds it
            if (!_signerList.isListed(_members[i])) {
                console.log("WARNING: not a member yet:", _members[i]);
            }
        }
        (address[] memory _missing, uint256 _unknown) = unnamed(_v2, _members);
        for (uint256 i = 0; i < _missing.length; i++) {
            console.log("WARNING: could not vote any more:", _missing[i]);
        }
        if (_unknown != 0) {
            console.log("WARNING: could not vote any more, and not registered:", _unknown);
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

    /// @notice Goes back to the first registry, with the data that it holds by then. It also ends the requirement, which would otherwise be in force again if the DAO returned to this registry.
    function rollback(EncryptionRegistryV2 _v2)
        public
        view
        returns (IDAO.Action[] memory actions_)
    {
        actions_ = new IDAO.Action[](2);
        actions_[0] = proposal2(_v2, 0, new address[](0))[0];
        actions_[1] = _useRegistry(address(deployment().registryV1));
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
        _requireDistinct(_members);
        for (uint256 i = 0; i < _members.length; i++) {
            require(_d.signerList.isListed(_members[i]), "Not a member");
        }
        require(_members.length == _d.signerList.addresslistLength(), "A member is missing");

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
            _printSeat(_v2, _members[i]);
            if (_v2.isPqSeat(_members[i])) {
                ready_++;
            } else if (_required && _v2.canVote(_members[i])) {
                console.log("  WARNING: approved, and ECDSA controls it again");
            }
        }
        console.log("Seats ready for proposal 2:", ready_, "needed:", _seatsNeeded(_d));
        unregistered_ = unregistered(EncryptionRegistry(address(_v2)));
        console.log("Members that have to register:", unregistered_);
    }

    function _printSeat(EncryptionRegistryV2 _v2, address _member) internal view {
        (address _agent, bytes32 _key) = _v2.accounts(_member);
        address _voter = _agent == address(0) ? _member : _agent;
        console.log("Member", _member, "voter", _voter);
        console.log("  ECDSA controls the member:", _v2.isEcdsaControlled(_member));
        console.log("  ECDSA controls the voter: ", _v2.isEcdsaControlled(_voter));
        console.log(
            "  X25519 key:", _key != 0, "ML-KEM key:", _v2.pqPublicKeyOf(_member).length != 0
        );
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
