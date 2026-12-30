// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { PqaiUpgradeScript } from "../../script/PqaiUpgrade.s.sol";
import { Seat, SeatLib } from "../../script/SeatReader.sol";
import { EmergencyMultisig } from "../../src/EmergencyMultisig.sol";
import { EncryptionRegistry } from "../../src/EncryptionRegistry.sol";
import { EncryptionRegistryV2 } from "../../src/EncryptionRegistryV2.sol";
import { Multisig } from "../../src/Multisig.sol";
import { OptimisticTokenVotingPlugin } from "../../src/OptimisticTokenVotingPlugin.sol";
import { SignerList } from "../../src/SignerList.sol";
import { UpgradeChecks } from "../../src/UpgradeChecks.sol";
import { StandardProposalCondition } from "../../src/conditions/StandardProposalCondition.sol";
import { VmState } from "../base/PqCouncilTest.sol";
import { DeployedEncryptionRegistry } from "../deployed/DeployedEncryptionRegistry.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";
import { Test } from "forge-std/Test.sol";

interface ISafeOwners {
    function getOwners() external view returns (address[] memory);
    function getThreshold() external view returns (uint256);
    function nonce() external view returns (uint256);
    function approveHash(bytes32 hash) external;
    function enableModule(address module) external;
    function disableModule(address prevModule, address module) external;
    function getTransactionHash(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address refundReceiver,
        uint256 nonce
    )
        external
        view
        returns (bytes32);
    function execTransaction(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures
    )
        external
        payable
        returns (bool);
}

/// @dev The node does not know what a test deploys or changes on its fork
contract ForkUpgradeScript is PqaiUpgradeScript {
    function seatOf(
        EncryptionRegistryV2 _v2,
        address _member
    )
        public
        view
        override
        returns (Seat memory)
    {
        return SeatLib.read(_v2, _member);
    }

    function askNode(bytes memory _initCode) external view returns (bytes memory) {
        return _askNode(_initCode);
    }
}

/// @dev SeatReader for a registry that is not deployed yet. This code runs on the node, so it cannot say `new`: newer versions of Foundry replace that with a cheatcode in the tests
contract NewRegistrySeatReader {
    constructor(bytes memory _registryCode, address _member) {
        address _v2;
        assembly {
            _v2 := create(0, add(_registryCode, 32), mload(_registryCode))
        }
        require(_v2 != address(0), "No registry");
        bytes memory _seat = abi.encode(SeatLib.read(EncryptionRegistryV2(_v2), _member));
        assembly {
            return(add(_seat, 32), mload(_seat))
        }
    }
}

/// @notice Runs the DAO proposals of the upgrade on the live contracts, with the live settings and people. Skipped unless it runs with --fork-url <mainnet>: see `make test-fork`.
contract PqaiUpgradeMainnetForkTest is Test {
    VmState constant vmState = VmState(address(uint160(uint256(keccak256("hevm cheat code")))));

    DAO constant dao = DAO(payable(0x9CDf589C941ee81D75F34d3755671d614f7cf261));
    Multisig constant multisig = Multisig(0xD7dA1C25E915438720692bC55eb3a7170cA90321);
    EmergencyMultisig constant emergencyMultisig =
        EmergencyMultisig(0x2AffADEb2ef5e1F2a7F58964ee191F1e88317ECd);
    OptimisticTokenVotingPlugin constant optimistic =
        OptimisticTokenVotingPlugin(0x989E348275b659d36f8751ea1c10D146211650BE);
    SignerList constant signerList = SignerList(0x0F95E6968EC1B28c794CF1aD99609431de5179c2);
    EncryptionRegistry constant v1 = EncryptionRegistry(0x2eFDb93a3B87b930E553d504db67Ee41c69C42d1);
    bytes32 constant PROPOSER = keccak256("PROPOSER_PERMISSION");

    address[] members;
    address[] none;
    address[] voters;
    EncryptionRegistryV2 v2;
    StandardProposalCondition condition;
    UpgradeChecks checks;

    function setUp() public {
        if (block.chainid != 1) {
            // `make test-fork` must not pass without testing anything
            require(!vm.envOr("TEST_FORK", false), "RPC_URL is not a mainnet endpoint");
            vm.skip(true);
            return;
        }
        members = v1.getRegisteredAccounts();
        for (uint256 i; i < members.length; i++) {
            voters.push(v1.getAppointedAgent(members[i]));
        }
        assertEq(
            members.length,
            signerList.addresslistLength(),
            "Every member must have registered a key"
        );
        (v2, condition, checks) = new ForkUpgradeScript().deploy();
    }

    /// @notice The local tests start from a copy of the live registry. Only the hash of the sources differs
    function test_TheLocalTestsUseTheLiveRegistry() public {
        bytes memory copy = address(new DeployedEncryptionRegistry(signerList)).code;
        assertEq(_withoutMetadata(copy), _withoutMetadata(address(v1).code));
    }

    /// @dev The last two bytes are the length of the metadata
    function _withoutMetadata(bytes memory _code) internal pure returns (bytes memory code) {
        uint256 size =
            uint256(uint8(_code[_code.length - 2])) * 256 + uint8(_code[_code.length - 1]);
        code = new bytes(_code.length - size - 2);
        for (uint256 i; i < code.length; i++) {
            code[i] = _code[i];
        }
    }

    /// @notice Proposal 1 through the standard path: 3 approvals, the veto period and the exit window.
    function test_Proposal1_StandardPath() public {
        IDAO.Action[] memory actions = _proposal1();
        uint256 pid = _passStandard(actions);
        _assertUntouched(address(v1));
        optimistic.execute(pid);
        _assertUntouched(address(v2));

        // The next one passes under the condition
        IDAO.Action[] memory next = new IDAO.Action[](1);
        next[0] = IDAO.Action(
            address(dao), 0, abi.encodeCall(dao.grant, (address(1), address(2), "NEXT"))
        );
        vm.roll(block.number + 1);
        optimistic.execute(_passStandard(next));
        assertTrue(dao.hasPermission(address(1), address(2), "NEXT", ""));
    }

    /// @notice The node gives the same answer about each seat as the EVM of the test.
    function test_TheNodeReadsTheSeats() public {
        ForkUpgradeScript script = new ForkUpgradeScript();
        bytes memory registry =
            abi.encodePacked(type(EncryptionRegistryV2).creationCode, abi.encode(signerList));
        for (uint256 i; i <= members.length; i++) {
            // A contract that is not a Safe stands for an account that has migrated
            address member = i < members.length ? members[i] : address(dao);
            bytes memory answer = script.askNode(
                abi.encodePacked(
                    type(NewRegistrySeatReader).creationCode, abi.encode(registry, member)
                )
            );
            assertEq(answer, abi.encode(script.seatOf(v2, member)));
            assertEq(abi.decode(answer, (Seat)).ready, i == members.length);
        }

        // A node that fails does not say that a seat is not ready. This registry is only on the fork
        PqaiUpgradeScript live = new PqaiUpgradeScript();
        vm.expectRevert();
        live.isReady(v2, members[0]);
    }

    /// @notice Proposal 1 through the emergency path: 4 approvals, no waiting. Votes on open proposals go on.
    function test_Proposal1_EmergencyPath() public {
        uint256 inFlight = _create(voters[4], new IDAO.Action[](0));
        vm.prank(voters[0]);
        multisig.approve(inFlight, false);
        _passEmergency(_proposal1());
        (, uint256 unregistered) = new ForkUpgradeScript().check(v2, condition, members);
        assertEq(unregistered, 0, "Everybody has a key today");
        _assertUntouched(address(v2));
        for (uint256 i = 1; i < 3; i++) {
            vm.prank(voters[i]);
            multisig.approve(inFlight, i == 2);
        }
        (bool executed,,,,,) = multisig.getProposal(inFlight);
        assertTrue(executed);
    }

    /// @notice Today the condition is there but not in force. After proposal 1, it is.
    function test_Proposal1_EnforcesTheMinimumDuration() public {
        bytes memory short =
            abi.encodeCall(optimistic.createProposal, ("", new IDAO.Action[](0), 0, 1 hours));
        vm.startPrank(address(multisig));
        (bool ok,) = address(optimistic).call(short);
        assertTrue(ok, "Mainnet accepts one hour today");
        vm.stopPrank();

        _passEmergency(_proposal1());
        vm.startPrank(address(multisig));
        (ok,) = address(optimistic).call(short);
        assertFalse(ok);
        (ok,) = address(optimistic)
            .call(abi.encodeCall(optimistic.createProposal, ("", new IDAO.Action[](0), 0, 10 days)));
        assertTrue(ok);
        vm.stopPrank();
        assertTrue(dao.hasPermission(address(optimistic), address(emergencyMultisig), PROPOSER, ""));
    }

    /// @notice Proposal 2, when the members, the voters and enough owners of each Safe have retired the ECDSA keys.
    function test_Proposal2_RequiresPqSeats() public {
        _passEmergency(_proposal1());
        for (uint256 i; i < members.length; i++) {
            assertTrue(v2.isEcdsaControlled(members[i]), "ECDSA controls the whole council today");
            assertTrue(v2.isEcdsaControlled(voters[i]));
        }
        uint64 until = uint64(block.timestamp + 180 days);
        IDAO.Action[] memory actions = new IDAO.Action[](1);
        actions[0] =
            IDAO.Action(address(v2), 0, abi.encodeCall(v2.requirePqUntil, (until, members)));

        // Too early: the script does not make the proposal, and the action reverts
        PqaiUpgradeScript script = new ForkUpgradeScript();
        vm.expectRevert("A member is not ready");
        script.proposal2(v2, checks, until, members, none);
        uint256 id = _approveEmergency(actions);
        vm.expectRevert();
        emergencyMultisig.execute(id, "ipfs://", actions);

        for (uint256 i; i < members.length; i++) {
            _migrate(voters[i]);
            if (members[i] != voters[i]) _migrateSafe(members[i]);
            assertTrue(v2.isPqSeat(members[i]));
        }
        actions = script.proposal2(v2, checks, until, members, none);
        assertEq(actions.length, 4);
        script.printProposal2(v2, checks, until, members, none);
        vm.roll(block.number + 1);
        _passEmergency(actions);
        assertEq(v2.pqRequiredUntil(), until);
        assertTrue(v2.isPqRequired());
        script.check(v2, condition, members);

        // The council works, on both paths
        vm.roll(block.number + 1);
        _passEmergency(new IDAO.Action[](0));
        optimistic.execute(_passStandard(new IDAO.Action[](0)));

        // A voter with a live ECDSA key does not count
        uint256 open = _create(voters[1], new IDAO.Action[](0));
        vm.etch(voters[0], "");
        assertFalse(multisig.canApprove(open, voters[0]));
        assertTrue(multisig.canApprove(open, voters[1]));

        // The DAO can end it, with the seats that are left
        actions = new ForkUpgradeScript().proposal2(v2, checks, 0, new address[](0), none);
        (voters[0], voters[4]) = (voters[4], voters[0]);
        _passEmergency(actions);
        assertTrue(multisig.canApprove(open, voters[4]));
    }

    /// @notice What the live DAO decides while a proposal waits is not undone when someone executes it later.
    function test_AProposalThatIsOutOfDateDoesNotPass() public {
        PqaiUpgradeScript script = new ForkUpgradeScript();
        assertEq(script.longestWait(), 14 days + 10 days + 7 days + 2 days);
        uint256 pid = _passStandard(_proposal1());
        uint256 snap = vmState.snapshotState();
        vm.prank(address(dao));
        dao.revoke(address(optimistic), address(multisig), PROPOSER);
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 2));
        optimistic.execute(pid);
        assertFalse(dao.hasPermission(address(optimistic), address(multisig), PROPOSER, ""));
        vmState.revertToState(snap);
        optimistic.execute(pid);
        vm.roll(block.number + 1);

        for (uint256 i; i < members.length; i++) {
            _migrate(voters[i]);
            if (members[i] != voters[i]) _migrateSafe(members[i]);
        }
        uint64 until = uint64(block.timestamp + 180 days);
        uint256 older = _passStandard(script.proposal2(v2, checks, until, members, none));
        address left = members[4];
        members.pop();
        IDAO.Action[] memory four = script.proposal2(v2, checks, until, members, _list(left));
        snap = vmState.snapshotState();
        // A newer list with the same date
        _passEmergency(four);
        assertFalse(v2.canVote(left));
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 0));
        optimistic.execute(older);
        assertFalse(v2.canVote(left));
        vmState.revertToState(snap);

        // A new member, which nobody has named
        address[] memory added = _list(address(uint160(0xadded0000)));
        vm.prank(address(dao));
        signerList.addSigners(added);
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 1));
        optimistic.execute(older);
        assertTrue(v2.canVote(added[0]));
        vmState.revertToState(snap);

        // Four seats, and then the emergency path needs five approvals
        uint256 id = _approveEmergency(four);
        (,,, uint32 expiration) = emergencyMultisig.multisigSettings();
        vm.prank(address(dao));
        emergencyMultisig.updateMultisigSettings(
            EmergencyMultisig.MultisigSettings(true, 5, signerList, expiration)
        );
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 3));
        emergencyMultisig.execute(id, "ipfs://", four);
        optimistic.execute(older);
        assertTrue(v2.isPqRequired(), "With the fifth seat it is enough");
    }

    /// @notice Owners that have retired the ECDSA key confirm with approveHash(). Each live Safe appoints a delegate that has code.
    function test_SafesWithMigratedOwnersAppointDelegatesWithCode() public {
        _passEmergency(_proposal1());
        uint256 safes;
        for (uint256 i; i < members.length; i++) {
            if (members[i] == voters[i]) continue;
            safes++;
            address delegate = address(uint160(0xde1e9a7e0000 + i));
            _migrate(delegate);
            _execSafe(members[i], address(v2), abi.encodeCall(v2.appointAgent, (delegate)));
            assertEq(v2.getAppointedAgent(members[i]), delegate);
            assertTrue(v2.isPqSeat(members[i]), "Every owner that signed has migrated");
            voters[i] = delegate;
        }
        assertEq(safes, 3);
        vm.roll(block.number + 1);
        _passEmergency(new IDAO.Action[](0));
    }

    /// @notice A module can act for a Safe without its owners. The live Safes have none.
    function test_ALiveSafeWithAModuleIsNotReady() public {
        uint256 safes;
        for (uint256 i; i < members.length; i++) {
            if (members[i].code.length < 2) continue;
            safes++;
            _migrateSafe(members[i]);
            assertFalse(v2.isEcdsaControlled(members[i]), "No modules today");
            vm.prank(members[i]);
            ISafeOwners(members[i]).enableModule(address(0x111));
            assertTrue(v2.isEcdsaControlled(members[i]));
            vm.prank(members[i]);
            ISafeOwners(members[i]).disableModule(address(1), address(0x111));
            assertFalse(v2.isEcdsaControlled(members[i]));
        }
        assertEq(safes, 3);
    }

    /// @notice The way back: the first registry still has the data of today.
    function test_Rollback() public {
        _passEmergency(_proposal1());
        vm.roll(block.number + 1);
        PqaiUpgradeScript script = new ForkUpgradeScript();
        (address[] memory otherVoters, address[] memory otherKeys) = script.differences(v2, members);
        assertEq(otherVoters.length, 0);
        assertEq(otherKeys.length, 0);
        script.printRollback(v2, checks, members);
        _passEmergency(script.rollback(v2, checks));
        vm.roll(block.number + 1);
        _assertUntouched(address(v1));
        _passEmergency(new IDAO.Action[](0));
    }

    /// @notice The DAO replaces members while the requirement is on. The council can always vote afterwards.
    function test_ReplacingMembersWhileRequired() public {
        _passEmergency(_proposal1());
        for (uint256 i; i < members.length; i++) {
            _migrate(voters[i]);
            if (members[i] != voters[i]) _migrateSafe(members[i]);
        }
        PqaiUpgradeScript script = new ForkUpgradeScript();
        uint64 until = uint64(block.timestamp + 180 days);
        _passEmergency(script.proposal2(v2, checks, until, members, none));
        vm.roll(block.number + 1);

        // Two new members, which are post-quantum accounts, take the place of two others
        address[] memory added = new address[](2);
        address[] memory removed = new address[](2);
        for (uint256 i; i < 2; i++) {
            added[i] = address(uint160(0xadded0000 + i));
            _migrate(added[i]);
            (removed[i], members[i], voters[i]) = (members[i], added[i], added[i]);
        }
        IDAO.Action[] memory actions = new IDAO.Action[](3);
        actions[0] =
            IDAO.Action(address(signerList), 0, abi.encodeCall(signerList.addSigners, (added)));
        actions[1] = IDAO.Action(
            address(signerList), 0, abi.encodeCall(signerList.removeSigners, (removed))
        );
        actions[2] =
            IDAO.Action(address(v2), 0, abi.encodeCall(v2.requirePqUntil, (until, members)));
        uint256 snap = vmState.snapshotState();
        (voters[0], voters[1]) = (_oldVoter(removed[0]), _oldVoter(removed[1]));

        // With the new list in the same proposal, the requirement goes on
        _passEmergency(actions);
        (voters[0], voters[1]) = (added[0], added[1]);
        vm.roll(block.number + 1);
        assertTrue(v2.isPqRequired());
        script.check(v2, condition, members);
        _passEmergency(new IDAO.Action[](0));

        // Without it, the requirement is suspended instead of blocking the emergency path
        vmState.revertToState(snap);
        assembly {
            mstore(actions, 2)
        }
        (voters[0], voters[1]) = (_oldVoter(removed[0]), _oldVoter(removed[1]));
        _passEmergency(actions);
        (voters[0], voters[1]) = (added[0], added[1]);
        vm.roll(block.number + 1);
        assertFalse(v2.isPqRequired());
        script.check(v2, condition, members);
        _passEmergency(new IDAO.Action[](0));
    }

    /// @dev The agent of one member becomes a member too, and another one leaves and comes back
    function test_NoAgentStaysWhenTheMembersChange() public {
        _passEmergency(_proposal1());
        vm.roll(block.number + 1);
        uint256[] memory withAgent = new uint256[](members.length);
        uint256 n;
        for (uint256 i; i < members.length; i++) {
            if (voters[i] != members[i]) withAgent[n++] = i;
        }
        (uint256 a, uint256 b) = (withAgent[0], withAgent[1]);
        (address agentA, address agentB, address left) = (voters[a], voters[b], members[b]);

        IDAO.Action[] memory actions = new IDAO.Action[](2);
        actions[0] = IDAO.Action(
            address(signerList), 0, abi.encodeCall(signerList.addSigners, (_list(agentA)))
        );
        actions[1] = IDAO.Action(
            address(signerList), 0, abi.encodeCall(signerList.removeSigners, (_list(left)))
        );
        _passEmergency(actions);
        vm.roll(block.number + 1);
        assertEq(v2.registeredAppointerOf(agentB), left, "Nothing has told the registry yet");
        (voters[a], members[b], voters[b]) = (members[a], agentA, agentA);

        actions = new IDAO.Action[](1);
        actions[0] = IDAO.Action(
            address(signerList), 0, abi.encodeCall(signerList.addSigners, (_list(left)))
        );
        _passEmergency(actions);
        vm.roll(block.number + 1);
        assertEq(v2.registeredAppointerOf(agentA), address(0));
        assertEq(v2.registeredAppointerOf(agentB), address(0));
        members.push(left);
        voters.push(left);
        uint256 id = _create(members[a], new IDAO.Action[](0));
        for (uint256 i; i < members.length; i++) {
            assertTrue(signerList.isListed(members[i]));
            assertTrue(multisig.canApprove(id, voters[i]));
            (address owner,) =
                signerList.resolveEncryptionAccountAtBlock(voters[i], block.number - 1);
            assertEq(owner, members[i]);
        }
        assertFalse(multisig.canApprove(id, agentB));
        assertEq(signerList.addresslistLength(), members.length);
    }

    function _list(address _account) internal pure returns (address[] memory list) {
        list = new address[](1);
        list[0] = _account;
    }

    /// @notice Gas of Multisig.approve() by each voter: with the first registry, with the new one, and while post-quantum seats are required.
    function test_GasOfAVote() public {
        uint256 id = _create(voters[0], new IDAO.Action[](0));
        vm.roll(block.number + 1);
        uint256[5] memory today = _measureVotes(id);
        _passEmergency(_proposal1());
        uint256[5] memory switched = _measureVotes(id);
        for (uint256 i; i < members.length; i++) {
            _migrate(voters[i]);
            if (members[i] != voters[i]) _migrateSafe(members[i]);
        }
        _passEmergency(
            new ForkUpgradeScript()
                .proposal2(v2, checks, uint64(block.timestamp + 180 days), members, none)
        );
        uint256[5] memory required = _measureVotes(id);
        for (uint256 i; i < members.length; i++) {
            emit log_named_address("member", members[i]);
            emit log_named_uint("  today   ", today[i]);
            emit log_named_uint("  switched", switched[i]);
            emit log_named_uint("  required", required[i]);
            assertLt(required[i], 300_000);
        }
    }

    // Helpers

    function _oldVoter(address _member) internal view returns (address agent) {
        (agent,) = v1.accounts(_member);
        if (agent == address(0)) agent = _member;
    }

    /// @dev Each call on its own state and with cold storage
    function _measureVotes(uint256 _id) internal returns (uint256[5] memory gas) {
        for (uint256 i; i < members.length; i++) {
            uint256 snap = vmState.snapshotState();
            _cool();
            vm.prank(voters[i]);
            uint256 before = gasleft();
            multisig.approve(_id, false);
            gas[i] = before - gasleft();
            vmState.revertToState(snap);
        }
    }

    function _cool() internal {
        address[5] memory list =
            [address(multisig), address(signerList), address(v1), address(v2), address(dao)];
        for (uint256 i; i < 5; i++) {
            vmState.cool(list[i]);
            vmState.cool(members[i]);
        }
    }

    function _proposal1() internal returns (IDAO.Action[] memory) {
        return new ForkUpgradeScript().proposal1(v2, condition, checks);
    }

    function _assertUntouched(address _registry) internal {
        (EncryptionRegistry current, uint16 minLength) = signerList.settings();
        assertEq(address(current), _registry);
        assertEq(minLength, 4);
        assertEq(abi.encode(current.getRegisteredAccounts()), abi.encode(members));
        address[] memory recipients = signerList.getEncryptionAgents();
        for (uint256 i; i < members.length; i++) {
            assertEq(recipients[i], voters[i]);
            assertEq(current.getAppointedAgent(members[i]), voters[i]);
            (, bytes32 key) = current.accounts(members[i]);
            (, bytes32 oldKey) = v1.accounts(members[i]);
            assertEq(key, oldKey);
            assertTrue(signerList.isListedOrAppointedByListed(voters[i]));
            (address owner, address agent) =
                signerList.resolveEncryptionAccountAtBlock(voters[i], block.number - 1);
            assertEq(owner, members[i]);
            assertEq(agent, voters[i]);
        }
    }

    /// @dev Any code that is not an EIP-7702 delegation. This EVM does not know 0xef0101 yet.
    function _migrate(address _account) internal {
        vm.etch(_account, hex"00");
    }

    function _migrateSafe(address _safe) internal {
        address[] memory owners = ISafeOwners(_safe).getOwners();
        for (uint256 i; i < owners.length && v2.isEcdsaControlled(_safe); i++) {
            if (owners[i].code.length < 2) _migrate(owners[i]);
        }
    }

    /// @dev Migrates as many owners as the threshold asks for, and has them confirm. The owner that is a Safe is left out.
    function _execSafe(address _safe, address _to, bytes memory _data) internal {
        ISafeOwners safe = ISafeOwners(_safe);
        bytes32 hash = safe.getTransactionHash(
            _to, 0, _data, 0, 0, 0, 0, address(0), address(0), safe.nonce()
        );
        address[] memory owners = safe.getOwners();
        address last;
        bytes memory signatures;
        for (uint256 n = safe.getThreshold(); n > 0; n--) {
            // The Safe wants the owners in ascending order
            address next = address(type(uint160).max);
            for (uint256 i; i < owners.length; i++) {
                if (owners[i] > last && owners[i] < next && owners[i].code.length < 2) {
                    next = owners[i];
                }
            }
            _migrate(next);
            vm.prank(next);
            safe.approveHash(hash);
            signatures = abi.encodePacked(signatures, uint256(uint160(next)), uint256(0), uint8(1));
            last = next;
        }
        safe.execTransaction(_to, 0, _data, 0, 0, 0, 0, address(0), payable(address(0)), signatures);
    }

    function _create(address _from, IDAO.Action[] memory _actions) internal returns (uint256) {
        vm.prank(_from);
        return multisig.createProposal("ipfs://", _actions, optimistic, false);
    }

    function _passStandard(IDAO.Action[] memory _actions) internal returns (uint256 pid) {
        uint256 id = _create(voters[0], _actions);
        uint256 index = optimistic.proposalCount();
        for (uint256 i; i < 3; i++) {
            vm.prank(voters[i]);
            multisig.approve(id, i == 2);
        }
        (,, uint32 duration,,) = multisig.multisigSettings();
        pid = uint256(block.timestamp) << 128 | (block.timestamp + duration) << 64 | index;
        vm.warp(block.timestamp + duration + 7 days - 1);
        vm.expectRevert(
            abi.encodeWithSelector(
                OptimisticTokenVotingPlugin.ProposalExecutionForbidden.selector, pid
            )
        );
        optimistic.execute(pid);
        vm.warp(block.timestamp + 1);
        vm.roll(block.number + 1);
    }

    function _approveEmergency(IDAO.Action[] memory _actions) internal returns (uint256 id) {
        vm.prank(voters[0]);
        id = emergencyMultisig.createProposal(
            "ipfs://payload",
            keccak256("ipfs://"),
            keccak256(abi.encode(_actions)),
            optimistic,
            true
        );
        for (uint256 i = 1; i < 4; i++) {
            vm.prank(voters[i]);
            emergencyMultisig.approve(id);
        }
    }

    function _passEmergency(IDAO.Action[] memory _actions) internal {
        emergencyMultisig.execute(_approveEmergency(_actions), "ipfs://", _actions);
    }
}
