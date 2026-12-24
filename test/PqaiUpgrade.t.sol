// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { PqaiUpgradeScript } from "../script/PqaiUpgrade.s.sol";
import { EncryptionRegistry } from "../src/EncryptionRegistry.sol";
import { EncryptionRegistryV2 } from "../src/EncryptionRegistryV2.sol";
import { Multisig } from "../src/Multisig.sol";
import { SignerList } from "../src/SignerList.sol";
import { UpgradeChecks } from "../src/UpgradeChecks.sol";
import { StandardProposalCondition } from "../src/conditions/StandardProposalCondition.sol";
import { IEncryptionRegistry } from "../src/interfaces/IEncryptionRegistry.sol";
import { IEncryptionRegistryV2 } from "../src/interfaces/IEncryptionRegistryV2.sol";
import { PqCouncilTest } from "./base/PqCouncilTest.sol";
import { SafeMock } from "./mocks/WalletMocks.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";
import { PermissionManager } from "@aragon/osx/core/permission/PermissionManager.sol";

/// @dev The script as it is, on the DAO of the test
contract LocalUpgradeScript is PqaiUpgradeScript {
    Deployment internal local;

    constructor(Deployment memory _local) {
        local = _local;
    }

    function deployment() public view override returns (Deployment memory) {
        return local;
    }
}

/// @notice Runs the proposals that the script makes, with a DAO like the one on mainnet. See test/fork for the live one.
contract PqaiUpgradeTest is PqCouncilTest {
    bytes32 constant PROPOSER = keccak256("PROPOSER_PERMISSION");

    PqaiUpgradeScript script;
    StandardProposalCondition condition;
    UpgradeChecks checks;

    function setUp() public override {
        super.setUp();
        script = new LocalUpgradeScript(
            PqaiUpgradeScript.Deployment(
                dao, multisig, emergencyMultisig, optimisticPlugin, signerList, v1
            )
        );
        (v2, condition, checks) = script.deploy();
    }

    function _proposal1() internal view returns (IDAO.Action[] memory) {
        return script.proposal1(v2, condition, checks);
    }

    function _proposal2(uint256 _period) internal view returns (IDAO.Action[] memory) {
        return script.proposal2(v2, uint64(block.timestamp + _period), council);
    }

    function _assertRegistry(address _registry) internal {
        (EncryptionRegistry current, uint16 minLength) = signerList.settings();
        assertEq(address(current), _registry);
        assertEq(minLength, MIN_LENGTH);
        address[] memory recipients = signerList.getEncryptionAgents();
        assertEq(recipients.length, council.length);
        for (uint256 i; i < council.length; i++) {
            assertEq(recipients[i], voters[i]);
            _assertSame(council[i]);
            _assertSame(voters[i]);
        }
    }

    // Proposal 1

    function test_Proposal1_HasSixActionsWithoutValue() public {
        IDAO.Action[] memory actions = _proposal1();
        assertEq(actions.length, 6);
        address[6] memory to = [
            address(checks),
            address(checks),
            address(v2),
            address(signerList),
            address(dao),
            address(dao)
        ];
        bytes4[6] memory selectors = [
            UpgradeChecks.requireSignerListSettings.selector,
            UpgradeChecks.requireDuration.selector,
            EncryptionRegistryV2.importAccounts.selector,
            SignerList.updateSettings.selector,
            PermissionManager.revoke.selector,
            PermissionManager.grantWithCondition.selector
        ];
        for (uint256 i; i < 6; i++) {
            assertEq(actions[i].to, to[i]);
            assertEq(actions[i].value, 0);
            assertEq(bytes4(actions[i].data), selectors[i]);
        }
    }

    function test_Proposal1_StandardPath() public {
        IDAO.Action[] memory actions = _proposal1();
        assertEq(v2.getRegisteredAccounts().length, 0);
        _passStandard(actions);
        _assertRegistry(address(v2));
        script.check(v2, condition, council);
        // The next ones pass on both paths, under the condition
        _passStandard(new IDAO.Action[](0));
        _passEmergency(new IDAO.Action[](0));
    }

    /// @dev Proposals that were open before keep their approvals, and the voters go on without doing anything
    function test_Proposal1_EmergencyPath() public {
        uint256 id = _create();
        uint256 emergencyId = _createEmergency();
        vm.prank(agent);
        multisig.approve(id, false);
        vm.prank(agent);
        emergencyMultisig.approve(emergencyId);

        _passEmergency(_proposal1());
        _assertRegistry(address(v2));
        script.check(v2, condition, council);

        assertFalse(multisig.canApprove(id, agent), "It has voted");
        for (uint256 i = 1; i < 3; i++) {
            vm.prank(voters[i]);
            multisig.approve(id, true);
        }
        (bool executed, uint16 approvals,,,,) = multisig.getProposal(id);
        assertTrue(executed);
        assertEq(approvals, 3);
        for (uint256 i = 1; i < 4; i++) {
            vm.prank(voters[i]);
            emergencyMultisig.approve(emergencyId);
        }
        emergencyMultisig.execute(emergencyId, "ipfs://", new IDAO.Action[](0));
    }

    /// @dev The import reads the first registry when the proposal is executed, not when it is created
    function test_Proposal1_CopiesTheStateOfTheDay() public {
        uint256 pid = _approveStandard(_proposal1());
        vm.warp(block.timestamp + DURATION + EXIT_WINDOW);
        vm.prank(bob);
        v1.appointAgent(wallet);
        vm.prank(wallet);
        v1.setPublicKey(bob, "late");
        optimisticPlugin.execute(pid);
        voters[1] = wallet;
        _assertRegistry(address(v2));
        (, bytes32 key) = v2.accounts(bob);
        assertEq(key, "late");
    }

    /// @dev If one action fails, none has effect
    function test_Proposal1_IsAtomic() public {
        vm.prank(address(dao));
        dao.revoke(
            address(signerList), address(dao), keccak256("UPDATE_SIGNER_LIST_SETTINGS_PERMISSION")
        );
        IDAO.Action[] memory actions = _proposal1();
        uint256 id = _approveEmergency(actions);
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 3));
        emergencyMultisig.execute(id, "ipfs://", actions);
        assertEq(v2.getRegisteredAccounts().length, 0);
        _assertRegistryIsV1();
    }

    function _assertRegistryIsV1() internal {
        (EncryptionRegistry current,) = signerList.settings();
        assertEq(address(current), address(v1));
        assertTrue(_canPropose(address(multisig), 1), "The permission is as before");
    }

    function test_RevertWhen_Proposal1_IsExecutedTwice() public {
        IDAO.Action[] memory actions = _proposal1();
        _passEmergency(actions);
        vm.roll(block.number + 1);
        uint256 id = _approveEmergency(actions);
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 0));
        emergencyMultisig.execute(id, "ipfs://", actions);
        _assertRegistry(address(v2));
    }

    /// @dev The DAO does not notice a call to an address without code, so a wrong address would leave out the checks
    function test_RevertWhen_TheChecksAreAnotherAddress() public {
        address[3] memory wrong = [address(0), address(0xc0de1e55), address(v2)];
        for (uint256 i; i < wrong.length; i++) {
            bytes memory reason =
                wrong[i] == address(v2) ? bytes("") : bytes("Address: call to non-contract");
            _expectRevert(reason);
            script.proposal1(v2, condition, UpgradeChecks(wrong[i]));
        }
        _passEmergency(_proposal1());
        for (uint256 i; i < wrong.length; i++) {
            bytes memory reason =
                wrong[i] == address(v2) ? bytes("") : bytes("Address: call to non-contract");
            _expectRevert(reason);
            script.rollback(v2, UpgradeChecks(wrong[i]));
            _expectRevert(reason);
            script.printRollback(v2, UpgradeChecks(wrong[i]), council);
        }
        _passRollback();
        _assertRegistry(address(v1));
    }

    function _expectRevert(bytes memory _reason) internal {
        if (_reason.length == 0) vm.expectRevert();
        else vm.expectRevert(_reason);
    }

    /// @dev What would not pass is not even made
    function test_RevertWhen_TheProposalsAreMadeAtTheWrongTime() public {
        vm.expectRevert(UpgradeChecks.SignerListSettingsChanged.selector);
        script.rollback(v2, checks);
        for (uint32 i; i < 3; i += 2) {
            _setDuration(DURATION - 1 days + i * 1 days);
            vm.expectRevert(UpgradeChecks.ProposalDurationChanged.selector);
            script.proposal1(v2, condition, checks);
        }
        _setDuration(DURATION);
        _passEmergency(_proposal1());
        vm.expectRevert(UpgradeChecks.SignerListSettingsChanged.selector);
        script.proposal1(v2, condition, checks);
        _passRollback();
        vm.expectRevert(UpgradeChecks.SignerListSettingsChanged.selector);
        script.rollback(v2, checks);
    }

    /// @dev The action that switches the registry sets the minimum length too. What the DAO changes while the proposal is pending must not be undone
    function test_RevertWhen_TheSettingsChangeBeforeTheExecution() public {
        IDAO.Action[] memory actions = _proposal1();
        uint256 id = _approveEmergency(actions);
        _setSettings(address(v1), MIN_LENGTH - 1);
        _assertStopped(id, actions, 0);
        // Another registry in the meantime: the import would read the wrong one
        _setSettings(address(new EncryptionRegistry(signerList)), MIN_LENGTH);
        _assertStopped(id, actions, 0);

        // With the settings of before, or made again with the new ones, it passes
        _setSettings(address(v1), MIN_LENGTH);
        uint256 snap = vmState.snapshotState();
        emergencyMultisig.execute(id, "ipfs://", actions);
        _assertRegistry(address(v2));
        vmState.revertToState(snap);
        _setSettings(address(v1), MIN_LENGTH - 1);
        _passEmergency(_proposal1());
        _assertSettings(address(v2), MIN_LENGTH - 1);

        // The same for the rollback
        vm.roll(block.number + 1);
        actions = script.rollback(v2, checks);
        id = _approveEmergency(actions);
        _setSettings(address(v2), MIN_LENGTH);
        _assertStopped(id, actions, 0);
        _setSettings(address(v1), MIN_LENGTH - 1);
        _assertStopped(id, actions, 0);
        _setSettings(address(v2), MIN_LENGTH);
        _passEmergency(script.rollback(v2, checks));
        _assertSettings(address(v1), MIN_LENGTH);
    }

    /// @dev The condition has the duration of the day on which it was deployed. With a shorter one, the standard multisig could not create proposals. With a longer one, it would have a lower minimum than the DAO wants
    function test_RevertWhen_TheDurationChangesBeforeTheExecution() public {
        IDAO.Action[] memory actions = _proposal1();
        uint256 id = _approveStandard(actions);
        vm.warp(block.timestamp + DURATION + EXIT_WINDOW);
        for (uint32 i; i < 3; i += 2) {
            _setDuration(DURATION - 1 days + i * 1 days);
            vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 1));
            optimisticPlugin.execute(id);
        }
        _assertRegistryIsV1();
        uint256 snap = vmState.snapshotState();
        _setDuration(DURATION);
        optimisticPlugin.execute(id);
        _assertRegistry(address(v2));
        vmState.revertToState(snap);

        // Made again, with a condition for the new duration
        (v2, condition, checks) = script.deploy();
        _passEmergency(_proposal1());
        _assertRegistry(address(v2));
        script.check(v2, condition, council);
    }

    function _setSettings(address _registry, uint16 _minLength) internal {
        vm.prank(address(dao));
        signerList.updateSettings(SignerList.Settings(EncryptionRegistry(_registry), _minLength));
    }

    function _assertSettings(address _registry, uint16 _minLength) internal {
        (EncryptionRegistry current, uint16 minLength) = signerList.settings();
        assertEq(address(current), _registry);
        assertEq(minLength, _minLength);
    }

    /// @dev By the given action, and nothing changes
    function _assertStopped(
        uint256 _id,
        IDAO.Action[] memory _actions,
        uint256 _index
    )
        internal
    {
        (EncryptionRegistry registry, uint16 minLength) = signerList.settings();
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, _index));
        emergencyMultisig.execute(_id, "ipfs://", _actions);
        _assertSettings(address(registry), minLength);
    }

    /// @dev Why the plain grant is revoked before
    function test_RevertWhen_Proposal1_DoesNotRevokeFirst() public {
        IDAO.Action[] memory actions = _proposal1();
        actions[4] = actions[3];
        uint256 id = _approveEmergency(actions);
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 5));
        emergencyMultisig.execute(id, "ipfs://", actions);
    }

    // Minimum duration

    function _canPropose(address _who, uint64 _duration) internal view returns (bool) {
        return dao.hasPermission(address(optimisticPlugin), _who, PROPOSER, _createCall(_duration));
    }

    function _createCall(uint64 _duration) internal view returns (bytes memory) {
        return
            abi.encodeCall(
                optimisticPlugin.createProposal, ("", new IDAO.Action[](0), 0, _duration)
            );
    }

    function testFuzz_Proposal1_EnforcesTheMinimumDuration(uint64 _duration) public {
        _duration = uint64(bound(_duration, 0, 3650 days));
        vm.prank(address(multisig));
        (bool ok,) = address(optimisticPlugin).call(_createCall(_duration));
        assertTrue(ok, "Any duration before the proposal");

        _passEmergency(_proposal1());
        assertEq(_canPropose(address(multisig), _duration), _duration >= DURATION);
        vm.prank(address(multisig));
        (ok,) = address(optimisticPlugin).call(_createCall(_duration));
        assertEq(ok, _duration >= DURATION);
        vm.prank(address(emergencyMultisig));
        (ok,) = address(optimisticPlugin).call(_createCall(_duration));
        assertTrue(ok, "The emergency path has no minimum");
        assertFalse(_canPropose(alice, DURATION));
        assertFalse(
            dao.hasPermission(address(optimisticPlugin), address(multisig), PROPOSER, ""),
            "Only this function"
        );
    }

    /// @dev The settings of the multisig cannot go below the condition any more
    function test_Proposal1_TheSettingsCannotShortenTheProposals() public {
        _passEmergency(_proposal1());
        _setDuration(DURATION - 1);
        uint256 id = _create();
        for (uint256 i; i < 3; i++) {
            vm.prank(voters[i]);
            multisig.approve(id, false);
        }
        vm.expectRevert(
            abi.encodeWithSignature(
                "DaoUnauthorized(address,address,address,bytes32)",
                address(dao),
                address(optimisticPlugin),
                address(multisig),
                PROPOSER
            )
        );
        multisig.execute(id);
        _setDuration(DURATION + 1);
        multisig.execute(id);
    }

    function _setDuration(uint32 _duration) internal {
        vm.prank(address(dao));
        multisig.updateMultisigSettings(
            Multisig.MultisigSettings(true, 3, _duration, signerList, 10 days)
        );
        vm.roll(block.number + 1);
    }

    // Afterwards

    /// @dev The whole plan: switch, migrate, require, replace a member, renew, and end
    function test_TheWholePlan() public {
        _passStandard(_proposal1());

        // Not before the accounts have migrated
        vm.expectRevert("A member is not ready");
        _proposal2(180 days);
        _migrateCouncil();
        // The members move to new delegates that have code
        address safe = address(new SafeMock(_one(address(emptyWallet)), 1));
        vm.prank(bob);
        v2.appointAgent(safe);
        vm.prank(safe);
        v2.setPublicKey(bob, "safe");
        voters[1] = safe;
        _passStandard(_proposal2(180 days));
        assertTrue(v2.isPqRequired());
        script.check(v2, condition, council);
        _passEmergency(new IDAO.Action[](0));

        // Erin leaves and Frank comes, in one proposal with the new list
        address frank = address(0xf4a2c);
        _migrate(frank);
        council[4] = frank;
        IDAO.Action[] memory actions = new IDAO.Action[](3);
        actions[0] = IDAO.Action(
            address(signerList), 0, abi.encodeCall(signerList.addSigners, (_one(frank)))
        );
        actions[1] = IDAO.Action(
            address(signerList), 0, abi.encodeCall(signerList.removeSigners, (_one(erin)))
        );
        actions[2] = _proposal2(200 days)[0];
        _passStandard(actions);
        voters = [frank, david, carol, safe];
        _passEmergency(new IDAO.Action[](0));
        uint256 id = _create();
        assertFalse(multisig.canApprove(id, erin));
        script.check(v2, condition, council);

        // Renewed, and forgotten
        _passStandard(_proposal2(180 days));
        vm.warp(v2.pqRequiredUntil());
        assertFalse(v2.isPqRequired());
        vm.etch(frank, "");
        _passStandard(new IDAO.Action[](0));
        script.check(v2, condition, council);
    }

    function test_Rollback() public {
        _passEmergency(_proposal1());
        _migrateCouncil();
        _passEmergency(_proposal2(365 days));
        vm.etch(erin, "");
        assertFalse(v2.canVote(erin));
        _passEmergency(script.rollback(v2, checks));
        assertFalse(v2.isPqRequired());
        _assertRegistry(address(v1));
        assertTrue(multisig.canApprove(_create(), erin));
        _passStandard(new IDAO.Action[](0));

        // And back again. The data is there, and nothing is required
        vm.prank(erin);
        v1.setOwnPublicKey("while on v1");
        _setRegistry(address(v2));
        vm.roll(block.number + 1);
        assertTrue(multisig.canApprove(_create(), erin));
        (, bytes32 key) = v2.accounts(erin);
        assertEq(key, bytes32(uint256(uint160(erin))));
    }

    /// @dev Alice has an agent, carol and david vote themselves. What they change on the second registry is not on the first one
    function test_TheRollbackTellsWhatTheFirstRegistryDoesNotKnow() public {
        _passEmergency(_proposal1());
        _assertDifferences("", "");
        address newAgent = address(0xa9e48);

        // Alice replaces her agent, perhaps because its key has leaked
        vm.prank(alice);
        v2.appointAgent(newAgent);
        _assertDifferences(abi.encode(alice), abi.encode(alice));
        vm.prank(newAgent);
        v2.setPublicKey(alice, "new");
        _assertDifferences(abi.encode(alice), abi.encode(alice));
        // Carol only changes her key
        vm.prank(carol);
        v2.setOwnPublicKey("new");
        _assertDifferences(abi.encode(alice), abi.encode(alice, carol));
        // David appoints someone
        vm.prank(david);
        v2.appointAgent(wallet);
        _assertDifferences(abi.encode(alice, david), abi.encode(alice, carol, david));
        script.printRollback(v2, checks, council);

        // Why it matters: without doing anything, the old agent votes again
        (voters[0], voters[3]) = (newAgent, wallet);
        uint256 snap = vmState.snapshotState();
        vm.roll(block.number + 1);
        _passRollback();
        _assertVotes(agent, true);
        _assertVotes(newAgent, false);
        _assertVotes(david, true);
        _assertVotes(wallet, false);
        vmState.revertToState(snap);

        // They correct it on the first registry, while the second one is in use
        vm.prank(alice);
        v1.appointAgent(newAgent);
        _assertDifferences(abi.encode(david), abi.encode(alice, carol, david));
        vm.prank(newAgent);
        v1.setPublicKey(alice, "new");
        vm.prank(carol);
        v1.setOwnPublicKey("new");
        vm.prank(david);
        v1.appointAgent(wallet);
        _assertDifferences("", "");
        script.printRollback(v2, checks, council);
        vm.roll(block.number + 1);
        _passRollback();
        _assertVotes(agent, false);
        _assertVotes(newAgent, true);
        _assertVotes(david, false);
        _assertVotes(wallet, true);
    }

    /// @dev The second registry has cleared the agent of Alice, and the first one has it. She can correct it there because nobody has called removeUnused() on it. The script cannot tell, so it always prints when to deploy a new registry instead
    function test_TheRollbackTellsWhoLeftAndCameBack() public {
        _passEmergency(_proposal1());
        _removeSigner(alice);
        vm.roll(block.number + 1);
        _addSigner(alice);
        vm.roll(block.number + 1);
        _assertVotes(alice, true);
        _assertDifferences(abi.encode(alice), abi.encode(alice));
        script.printRollback(v2, checks, council);

        uint256 snap = vmState.snapshotState();
        voters[0] = alice;
        _passRollback();
        _assertVotes(alice, false);
        _assertVotes(agent, true);
        vmState.revertToState(snap);

        vm.startPrank(alice);
        v1.appointAgent(alice);
        v1.setOwnPublicKey("mine");
        v2.setOwnPublicKey("mine");
        vm.stopPrank();
        _assertDifferences("", "");
        script.printRollback(v2, checks, council);
        voters[0] = alice;
        _passRollback();
        _assertVotes(alice, true);
        _assertVotes(agent, false);
    }

    /// @dev The agent of Alice becomes a member. On the first registry it would still be her agent, and only vote for itself
    function test_TheRollbackTellsWhoWouldHaveNoVote() public {
        _passEmergency(_proposal1());
        _addSigner(agent);
        council.push(agent);
        vm.roll(block.number + 1);
        _assertDifferences(abi.encode(alice), abi.encode(alice));
        assertEq(script.voterOn(EncryptionRegistry(address(v2)), alice), alice);
        assertEq(script.voterOn(v1, alice), address(0), "Nobody");
        script.printRollback(v2, checks, council);

        uint256 snap = vmState.snapshotState();
        voters[0] = alice;
        _passRollback();
        _assertVotes(alice, false);
        _assertVotes(agent, true);
        vmState.revertToState(snap);

        vm.prank(alice);
        v1.appointAgent(alice);
        _assertDifferences("", "");
        voters[0] = alice;
        _passRollback();
        _assertVotes(alice, true);
        _assertVotes(agent, true);
    }

    /// @dev The first registry rejects an agent with code. The member removes the old one there, and votes itself
    function test_TheRollbackWithAnAgentThatHasCode() public {
        _passEmergency(_proposal1());
        _migrate(wallet);
        vm.prank(alice);
        v2.appointAgent(wallet);
        vm.startPrank(alice);
        vm.expectRevert(IEncryptionRegistry.CannotAppointContracts.selector);
        v1.appointAgent(wallet);
        v1.appointAgent(alice);
        vm.stopPrank();
        // It is still another voter, and no longer the old agent
        _assertDifferences(abi.encode(alice), "");
        vm.roll(block.number + 1);
        voters[0] = wallet;
        _passRollback();
        _assertVotes(alice, true);
        _assertVotes(agent, false);
        _assertVotes(wallet, false);
    }

    /// @dev An incomplete list would hide a difference
    function test_RevertWhen_TheRollbackDoesNotGetAllTheMembers() public {
        _passEmergency(_proposal1());
        council.pop();
        vm.expectRevert("A member is missing");
        script.printRollback(v2, checks, council);
        council.push(david);
        vm.expectRevert("A member is repeated");
        script.printRollback(v2, checks, council);
        council[4] = wallet;
        vm.expectRevert("Not a member");
        script.printRollback(v2, checks, council);
    }

    function _passRollback() internal {
        _passEmergency(script.rollback(v2, checks));
        vm.roll(block.number + 1);
    }

    /// @dev On both multisigs, on new proposals
    function _assertVotes(address _who, bool _can) internal {
        IDAO.Action[] memory none = new IDAO.Action[](0);
        _assertCanApprove(_create(bob, none), _createEmergency(bob, none), _who, _can);
    }

    /// @dev Each expected list is the encoding of its addresses
    function _assertDifferences(bytes memory _voters, bytes memory _keys) internal {
        (address[] memory differentVoters, address[] memory differentKeys) =
            script.differences(v2, council);
        assertEq(abi.encodePacked(differentVoters), _voters);
        assertEq(abi.encodePacked(differentKeys), _keys);
    }

    // Tools

    function test_DeploysWithTheLiveSettings() public {
        assertEq(address(v2.signerList()), address(signerList));
        assertEq(v2.dao(), address(dao));
        assertTrue(condition.isGranted(address(0), address(0), 0, _createCall(DURATION)));
        assertFalse(condition.isGranted(address(0), address(0), 0, _createCall(DURATION - 1)));
    }

    function test_CountsTheMembersThatAreNotRegistered() public {
        assertEq(script.unregistered(v1), 0);
        _addSigner(address(0x51));
        assertEq(script.unregistered(v1), 1);
        _removeSigner(address(0x51));
        assertEq(script.unregistered(v1), 0);
        // Registered and not listed
        _removeSigner(erin);
        assertEq(script.unregistered(v1), 0);
        assertEq(v1.getRegisteredAccounts().length, 5);
        // Left, was cleaned, and came back
        _addSigner(address(0x51));
        _addSigner(erin);
        assertEq(script.unregistered(v1), 2);
        // The import leaves out the agent and the key of Alice
        _addSigner(agent);
        assertEq(script.unregistered(v1), 4);
        _passEmergency(_proposal1());
        (address itsAgent, bytes32 key) = v2.accounts(alice);
        assertEq(itsAgent, address(0));
        assertEq(key, 0);

        // Nothing changes until someone can encrypt for her
        council.push(address(0x51));
        council.push(agent);
        _assertUnregistered(4);
        vm.startPrank(alice);
        v2.setPqPublicKey(alice, new bytes(1184));
        _assertUnregistered(4);
        vm.startPrank(alice);
        v2.appointAgent(wallet);
        _assertUnregistered(4);
        vm.startPrank(wallet);
        v2.setPublicKey(alice, "alice");
        _assertUnregistered(3);
        // Nor does it count if her agent is a member, which only votes for itself
        _setRegistry(address(v1));
        _addSigner(wallet);
        _setRegistry(address(v2));
        council.push(wallet);
        _assertUnregistered(5);
    }

    function _assertUnregistered(uint256 _expected) internal {
        vm.stopPrank();
        (, uint256 unregistered) = script.check(v2, condition, council);
        assertEq(unregistered, _expected);
        assertEq(script.unregistered(EncryptionRegistry(address(v2))), _expected);
    }

    function test_Proposal2_OnlyNamesSeatsThatAreReady() public {
        _passEmergency(_proposal1());
        _migrateCouncil();
        IDAO.Action[] memory actions = _proposal2(30 days);
        assertEq(actions.length, 1);
        assertEq(actions[0].to, address(v2));
        assertEq(
            actions[0].data,
            abi.encodeCall(v2.requirePqUntil, (uint64(block.timestamp + 30 days), council))
        );
        script.printProposal2(v2, uint64(block.timestamp + 30 days), council);
        for (uint256 i; i < council.length; i++) {
            bytes memory code = council[i].code;
            vm.etch(council[i], "");
            vm.expectRevert("A member is not ready");
            _proposal2(30 days);
            vm.etch(council[i], code);
        }
    }

    /// @dev The registry skips these names, and a seat could be left out without anyone noticing
    function test_Proposal2_TellsWhoIsLeftOut() public {
        _passEmergency(_proposal1());
        _migrateCouncil();
        _assertUnnamed(0, 0);
        (address[] memory missing, uint256 unknown) = script.unnamed(v2, new address[](0));
        assertEq(abi.encode(missing), abi.encode(council));
        assertEq(unknown, 0);

        council[4] = address(emptyWallet);
        council[1] = agent;
        (missing,) = script.unnamed(v2, council);
        _assertUnnamed(2, 0);
        assertEq(missing[0], bob);
        assertEq(missing[1], erin);
        script.printProposal2(v2, uint64(block.timestamp + 30 days), council);
        // The ones that left do not count
        _removeSigner(erin);
        _assertUnnamed(1, 0);
        // The registry does not know the ones that have not registered. They would lose the vote all the same
        _addSigner(address(0x51));
        _addSigner(address(0x52));
        _assertUnnamed(1, 2);
        council.push(address(0x52));
        _assertUnnamed(1, 1);
        council.pop();

        council[4] = council[0];
        vm.expectRevert("A member is repeated");
        _proposal2(30 days);
    }

    function _assertUnnamed(uint256 _known, uint256 _unknown) internal {
        (address[] memory missing, uint256 unknown) = script.unnamed(v2, council);
        assertEq(missing.length, _known);
        assertEq(unknown, _unknown);
    }

    /// @dev Ending the requirement takes the vote from nobody, so it does not look for members that are left out
    function test_Proposal2_EndsWithoutWarnings() public {
        _passEmergency(_proposal1());
        _migrateCouncil();
        council.pop();
        _passEmergency(_proposal2(30 days));
        assertFalse(v2.canVote(erin));

        _passEmergency(script.proposal2(v2, 0, new address[](0)));
        assertTrue(v2.canVote(erin));

        vm.expectCall(address(signerList), "", 0);
        script.printProposal2(v2, 0, new address[](0));
    }

    /// @dev The registry asks for minSignerListLength seats, also if the multisigs need fewer approvals
    function test_RevertWhen_Proposal2_HasFewerMembersThanTheRegistryNeeds() public {
        _passEmergency(_proposal1());
        _migrateCouncil();
        vm.prank(address(dao));
        signerList.updateSettings(SignerList.Settings(EncryptionRegistry(address(v2)), 5));
        IDAO.Action[] memory actions = _proposal2(30 days);
        council.pop();
        vm.expectRevert("Too few members");
        _proposal2(30 days);
        vm.prank(address(dao));
        vm.expectRevert(
            abi.encodeWithSelector(IEncryptionRegistryV2.NotEnoughPqSeats.selector, 5, 4)
        );
        v2.requirePqUntil(uint64(block.timestamp + 30 days), council);
        // It can always be ended
        council.pop();
        script.proposal2(v2, 0, council);
        _passEmergency(actions);
        assertTrue(v2.isPqRequired());
    }

    /// @dev Three seats are enough for the registry if the DAO lowers minSignerListLength, and not for the emergency path
    function test_RevertWhen_Proposal2_HasTooFewMembers() public {
        _passEmergency(_proposal1());
        _migrateCouncil();
        vm.prank(address(dao));
        signerList.updateSettings(SignerList.Settings(EncryptionRegistry(address(v2)), 3));
        script.check(v2, condition, council);
        council.pop();
        _proposal2(30 days);
        council.pop();
        assertTrue(council.length == 3);
        vm.expectRevert("Too few members");
        _proposal2(30 days);
    }

    function test_CheckRevertsUnlessProposal1IsInForce() public {
        vm.expectRevert("The SignerList uses another registry");
        script.check(v2, condition, council);
        _passEmergency(_proposal1());
        script.check(v2, condition, council);

        StandardProposalCondition other = new StandardProposalCondition(DURATION + 1);
        vm.expectRevert("Unexpected condition");
        script.check(v2, other, council);

        _setDuration(DURATION - 1);
        vm.expectRevert("The multisig cannot create proposals");
        script.check(v2, condition, council);
        _setDuration(DURATION + 1);
        vm.expectRevert("The condition is not in force");
        script.check(v2, condition, council);
        _setDuration(DURATION);

        vm.startPrank(address(dao));
        dao.revoke(address(optimisticPlugin), address(multisig), PROPOSER);
        dao.grant(address(optimisticPlugin), address(multisig), PROPOSER);
        vm.expectRevert("The condition is not in force");
        script.check(v2, condition, council);
        dao.revoke(address(optimisticPlugin), address(emergencyMultisig), PROPOSER);
        vm.expectRevert("Emergency path lost");
        script.check(v2, condition, council);
    }

    /// @dev A member can vote without having registered anything, so its seat counts too
    function test_CheckCountsTheSeatsThatAreNotRegistered() public {
        _passEmergency(_proposal1());
        address[2] memory added = [address(0x51), address(0x52)];
        for (uint256 i; i < 2; i++) {
            _addSigner(added[i]);
            council.push(added[i]);
            voters.push(added[i]);
        }
        (uint256 ready, uint256 unregistered) = script.check(v2, condition, council);
        assertEq(ready, 0);
        assertEq(unregistered, 2);
        _migrate(added[0]);
        _migrate(carol);
        (ready, unregistered) = script.check(v2, condition, council);
        assertEq(ready, 2);
        assertEq(unregistered, 2);
        _migrateCouncil();
        _passEmergency(_proposal2(30 days));
        (ready,) = script.check(v2, condition, council);
        assertEq(ready, 7);
        voters = [added[0], added[1], bob, carol];
        _passEmergency(new IDAO.Action[](0));
    }

    /// @dev A member that is left out must not go unnoticed
    function test_RevertWhen_CheckDoesNotGetAllTheMembers() public {
        _passEmergency(_proposal1());
        _addSigner(address(0x51));
        vm.expectRevert("A member is missing");
        script.check(v2, condition, council);
        council.push(erin);
        vm.expectRevert("A member is repeated");
        script.check(v2, condition, council);
        council[5] = address(0x52);
        vm.expectRevert("Not a member");
        script.check(v2, condition, council);
        council[5] = address(0x51);
        script.check(v2, condition, council);
    }

    /// @dev Removed members, a suspended requirement and a Safe that went back to ECDSA only give warnings
    function test_CheckWorksInAnyState() public {
        _passEmergency(_proposal1());
        SafeMock safe = new SafeMock(_one(address(emptyWallet)), 1);
        vm.prank(bob);
        v2.appointAgent(address(safe));
        _migrate(alice);
        _migrate(agent);
        for (uint256 i = 1; i < 5; i++) {
            _migrate(council[i]);
        }
        _require(30 days);
        safe.setOwner(0, address(0x111));
        script.check(v2, condition, council);
        _removeSigner(erin);
        council.pop();
        script.check(v2, condition, council);
        _addSigner(address(0x51));
        _addSigner(address(0x52));
        _removeSigner(david);
        council[3] = address(0x51);
        council.push(address(0x52));
        assertFalse(v2.isPqRequired());
        script.check(v2, condition, council);
    }

    function test_RevertWhen_TheScriptRunsOnAnotherNetwork() public {
        PqaiUpgradeScript mainnet = new PqaiUpgradeScript();
        vm.expectRevert("The DAO is not on this network");
        mainnet.run();
    }

    function test_TheScriptRuns() public {
        script.run();
        _assertRegistryIsV1();
    }
}
