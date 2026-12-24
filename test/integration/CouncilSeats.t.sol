// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EmergencyMultisig } from "../../src/EmergencyMultisig.sol";
import { EncryptionRegistry, IEncryptionRegistry } from "../../src/EncryptionRegistry.sol";
import { Multisig } from "../../src/Multisig.sol";
import { OptimisticTokenVotingPlugin } from "../../src/OptimisticTokenVotingPlugin.sol";
import {
    SignerList,
    UPDATE_SIGNER_LIST_PERMISSION_ID,
    UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID
} from "../../src/SignerList.sol";
import { AragonTest } from "../base/AragonTest.sol";
import { DaoBuilder } from "../helpers/DaoBuilder.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";

/// @notice Who votes for each seat of the council, on both multisigs, when signers leave, come back
/// or appoint someone else
contract CouncilSeatsTest is AragonTest {
    DAO dao;
    OptimisticTokenVotingPlugin optimisticPlugin;
    Multisig multisig;
    EmergencyMultisig emergencyMultisig;
    SignerList signerList;
    EncryptionRegistry registry;

    address immutable agent = address(0xa9e47);
    address immutable otherAgent = address(0xa9e48);

    function setUp() public virtual {
        // As on a real chain, where the timestamp is far greater than the block number
        vm.warp(1_700_000_000);
        vm.roll(20_000_000);

        DaoBuilder builder = new DaoBuilder().withMultisigMember(alice).withMultisigMember(bob)
            .withMultisigMember(carol).withMultisigMember(david);
        (dao, optimisticPlugin, multisig, emergencyMultisig,, signerList, registry,) =
            builder.withMinApprovals(3).withMinDuration(0).build();

        // alice manages the signers, as the DAO would
        vm.startPrank(alice);
        dao.grant(address(signerList), alice, UPDATE_SIGNER_LIST_PERMISSION_ID);
        dao.grant(address(signerList), alice, UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID);
        signerList.updateSettings(SignerList.Settings(registry, 3));
        vm.stopPrank();

        // david is a seat with an agent
        vm.prank(david);
        registry.appointAgent(agent);
        vm.prank(agent);
        registry.setPublicKey(david, "david");
        vm.roll(block.number + 1);
    }

    // The agent that a signer dismissed

    function test_ADismissedAgentHasNoSeatAfterTheSignerLeavesAndComesBack() public {
        _removeSigner(david);
        // Anyone can clean the list, the agent included
        vm.prank(agent);
        registry.removeUnused();
        _addSigner(david);

        // david is back without an agent, and appoints another one
        (uint256 id, uint256 emergencyId) = _createProposals(alice);
        _assertVoter(id, emergencyId, david, david);
        _assertCannotAct(id, emergencyId, agent);

        vm.prank(david);
        registry.appointAgent(otherAgent);
        _assertVoter(id, emergencyId, david, otherAgent);
        _assertCannotAct(id, emergencyId, agent);
        _assertCannotAct(id, emergencyId, david);

        // And none at all
        vm.prank(david);
        registry.appointAgent(david);
        _assertVoter(id, emergencyId, david, david);
        _assertCannotAct(id, emergencyId, agent);
        _assertCannotAct(id, emergencyId, otherAgent);

        // Only david's vote counts for his seat
        vm.startPrank(david);
        multisig.approve(id, false);
        emergencyMultisig.approve(emergencyId);
        vm.stopPrank();
        assertTrue(multisig.hasApproved(id, david));
        assertTrue(emergencyMultisig.hasApproved(emergencyId, david));
        assertFalse(multisig.hasApproved(id, agent));
        assertFalse(emergencyMultisig.hasApproved(emergencyId, agent));
    }

    /// @dev What a proposal does to make a signer register again
    function test_ASignerThatIsRemovedCleanedAndAddedBackAtOnceRegistersAgain() public {
        vm.startPrank(alice);
        signerList.removeSigners(_one(david));
        registry.removeUnused();
        signerList.addSigners(_one(david));
        vm.stopPrank();
        vm.roll(block.number + 1);

        (address itsAgent, bytes32 publicKey) = registry.accounts(david);
        assertEq(itsAgent, address(0));
        assertEq(publicKey, bytes32(0));
        assertEq(registry.appointerOf(agent), address(0));
        assertEq(signerList.getEncryptionAgents().length, 0);

        (uint256 id, uint256 emergencyId) = _createProposals(alice);
        _assertVoter(id, emergencyId, david, david);
        _assertCannotAct(id, emergencyId, agent);
    }

    /// @dev Without a clean-up in between, nothing changes for the signer that comes back
    function test_AnAgentThatWasNeverDismissedStandsForTheSignerThatComesBack() public virtual {
        _removeSigner(david);
        _addSigner(david);

        (uint256 id, uint256 emergencyId) = _createProposals(alice);
        _assertVoter(id, emergencyId, david, agent);
        _assertCannotAct(id, emergencyId, david);

        // Until david replaces it
        vm.prank(david);
        registry.appointAgent(otherAgent);
        _assertVoter(id, emergencyId, david, otherAgent);
        _assertCannotAct(id, emergencyId, agent);
        vm.prank(agent);
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        registry.setPublicKey(david, "again");
    }

    function test_TheAgentOfASignerThatLeftCanStandForAnotherOne() public {
        _removeSigner(david);
        vm.prank(bob);
        registry.appointAgent(agent);
        _addSigner(address(0x5555));

        (uint256 id, uint256 emergencyId) = _createProposals(alice);
        _assertVoter(id, emergencyId, bob, agent);
        _assertCannotAct(id, emergencyId, bob);
        _assertCannotAct(id, emergencyId, david);

        vm.prank(agent);
        multisig.approve(id, false);
        assertTrue(multisig.hasApproved(id, bob));
        assertFalse(multisig.hasApproved(id, david));
    }

    /// @dev It has the effect of a clean-up for the signer that left, without one
    function test_TheAgentThatAnotherOneAppointsNoLongerVotesForTheSignerThatLeft() public {
        (uint256 id, uint256 emergencyId) = _createProposals(alice);
        _removeSigner(david);
        assertTrue(multisig.canApprove(id, agent), "It still votes for david");
        assertTrue(emergencyMultisig.canApprove(emergencyId, agent), "It still votes for david");
        _assertCannotApprove(id, emergencyId, david);

        // On the proposals from before, the agent now votes for bob, and david for himself
        vm.prank(bob);
        registry.appointAgent(agent);
        _assertVoter(id, emergencyId, bob, agent);
        _assertCannotApprove(id, emergencyId, bob);
        vm.startPrank(agent);
        multisig.approve(id, false);
        emergencyMultisig.approve(emergencyId);
        vm.stopPrank();
        assertTrue(multisig.hasApproved(id, bob));
        assertFalse(multisig.hasApproved(id, david));
        assertFalse(emergencyMultisig.hasApproved(emergencyId, david));
        assertTrue(multisig.canApprove(id, david));
        assertTrue(emergencyMultisig.canApprove(emergencyId, david));

        // david comes back with nothing registered
        _addSigner(david);
        (address itsAgent, bytes32 publicKey) = registry.accounts(david);
        assertEq(itsAgent, address(0));
        assertEq(publicKey, bytes32(0));
        (id, emergencyId) = _createProposals(alice);
        _assertVoter(id, emergencyId, david, david);
        _assertVoter(id, emergencyId, bob, agent);
    }

    function test_ProposalsFromBeforeASignerLeftKeepTheirVotes() public {
        // The agent approves for david, and david leaves
        (uint256 id, uint256 emergencyId) = _createProposals(alice);
        vm.startPrank(agent);
        multisig.approve(id, false);
        emergencyMultisig.approve(emergencyId);
        vm.stopPrank();
        _addSigner(address(0x5555));
        _removeSigner(david);
        registry.removeUnused();

        // The vote of the seat was cast: it stays, and it cannot be cast again
        assertTrue(multisig.hasApproved(id, david));
        assertTrue(emergencyMultisig.hasApproved(emergencyId, david));
        _assertCannotApprove(id, emergencyId, david);
        _assertCannotApprove(id, emergencyId, agent);

        // On a proposal that the seat had not voted, david himself still can, and the agent cannot
        _addSigner(david);
        vm.prank(david);
        registry.appointAgent(otherAgent);
        (id, emergencyId) = _createProposals(alice);
        _removeSigner(david);
        registry.removeUnused();
        _assertCannotApprove(id, emergencyId, otherAgent);
        assertTrue(multisig.canApprove(id, david), "Listed when the proposal was created");
        assertTrue(emergencyMultisig.canApprove(emergencyId, david));
    }

    // The agent that becomes a signer

    function test_AnAgentThatBecomesASignerVotesForItselfAndTheSeatIsNotLost() public {
        // An open proposal, that the seat has not voted yet
        (uint256 openId, uint256 openEmergencyId) = _createProposals(alice);
        _assertVoter(openId, openEmergencyId, david, agent);

        _addSigner(agent);

        // david's seat is his own again, also on the open proposal
        assertEq(registry.getAppointedAgent(david), david);
        assertTrue(multisig.canApprove(openId, david));
        assertTrue(emergencyMultisig.canApprove(openEmergencyId, david));
        _assertCannotApprove(openId, openEmergencyId, agent);

        // Five signers, five votes
        (uint256 id, uint256 emergencyId) = _createProposals(alice);
        address[5] memory signers = [alice, bob, carol, david, agent];
        for (uint256 i; i < signers.length; i++) {
            assertTrue(multisig.canApprove(id, signers[i]), "Cannot approve");
            assertTrue(emergencyMultisig.canApprove(emergencyId, signers[i]), "Cannot approve");
            vm.startPrank(signers[i]);
            multisig.approve(id, false);
            emergencyMultisig.approve(emergencyId);
            vm.stopPrank();
            assertTrue(multisig.hasApproved(id, signers[i]));
            assertTrue(emergencyMultisig.hasApproved(emergencyId, signers[i]));
            _assertCannotApprove(id, emergencyId, signers[i]);
        }
        (, uint16 approvals,,,,) = multisig.getProposal(id);
        assertEq(approvals, 5);

        // The recipients of the emergency payloads: each signer that registered, once
        assertEq(signerList.getEncryptionAgents().length, 0, "david has to register again");
        vm.prank(david);
        registry.setOwnPublicKey("mine");
        address[] memory recipients = signerList.getEncryptionAgents();
        assertEq(recipients.length, 1);
        assertEq(recipients[0], david);
    }

    function test_AnAgentThatWasASignerDoesNotGetTheSeatBack() public {
        _addSigner(agent);
        _removeSigner(agent);
        registry.removeUnused();

        (uint256 id, uint256 emergencyId) = _createProposals(alice);
        _assertVoter(id, emergencyId, david, david);
        _assertCannotAct(id, emergencyId, agent);

        // david can appoint it again if he wants to
        vm.prank(david);
        registry.appointAgent(agent);
        _assertVoter(id, emergencyId, david, agent);
    }

    /// @dev The payload was encrypted for the agent, and the vote of the seat is needed. The agent shows the actions to david, who can compare them with the hash of the proposal
    function test_AnOpenEmergencyProposalPassesAfterAnAgentBecomesASigner() public {
        vm.startPrank(alice);
        dao.grant(
            address(emergencyMultisig),
            alice,
            emergencyMultisig.UPDATE_MULTISIG_SETTINGS_PERMISSION_ID()
        );
        // Everyone has to approve
        emergencyMultisig.updateMultisigSettings(
            EmergencyMultisig.MultisigSettings({
                onlyListed: true,
                minApprovals: 4,
                signerList: signerList,
                proposalExpirationPeriod: 10 days
            })
        );
        vm.stopPrank();
        vm.roll(block.number + 1);

        IDAO.Action[] memory actions = new IDAO.Action[](0);
        bytes32 hash = emergencyMultisig.hashActions(actions);
        vm.prank(alice);
        uint256 id = emergencyMultisig.createProposal(
            "ipfs://payload", keccak256("ipfs://"), hash, optimisticPlugin, false
        );
        for (uint256 i; i < 3; i++) {
            vm.prank([alice, bob, carol][i]);
            emergencyMultisig.approve(id);
        }
        _addSigner(agent);

        // The former agent was not a signer when the proposal was created. Its vote does not count for anyone
        assertFalse(emergencyMultisig.canExecute(id));
        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(EmergencyMultisig.ApprovalCastForbidden.selector, id, agent)
        );
        emergencyMultisig.approve(id);

        // david does, and executes the actions that the agent has shown him
        uint256 relayed = optimisticPlugin.proposalCount();
        vm.startPrank(david);
        emergencyMultisig.approve(id);
        emergencyMultisig.execute(id, "ipfs://", actions);
        vm.stopPrank();
        assertEq(optimisticPlugin.proposalCount(), relayed + 1, "Relayed and executed");
    }

    function test_AnEmergencyProposalPassesWithTheVotesOfAllTheSeatsAfterAnAgentBecomesASigner()
        public
    {
        _addSigner(agent);
        vm.startPrank(alice);
        signerList.updateSettings(SignerList.Settings(registry, 5));
        dao.grant(
            address(emergencyMultisig),
            alice,
            emergencyMultisig.UPDATE_MULTISIG_SETTINGS_PERMISSION_ID()
        );
        // Everyone has to approve
        emergencyMultisig.updateMultisigSettings(
            EmergencyMultisig.MultisigSettings({
                onlyListed: true,
                minApprovals: 5,
                signerList: signerList,
                proposalExpirationPeriod: 10 days
            })
        );
        vm.stopPrank();
        vm.roll(block.number + 1);

        IDAO.Action[] memory actions = new IDAO.Action[](0);
        bytes32 actionsHash = emergencyMultisig.hashActions(actions);
        vm.prank(alice);
        uint256 emergencyId = emergencyMultisig.createProposal(
            "ipfs://payload", keccak256("ipfs://"), actionsHash, optimisticPlugin, false
        );
        address[5] memory signers = [alice, bob, carol, david, agent];
        for (uint256 i; i < signers.length; i++) {
            assertFalse(emergencyMultisig.canExecute(emergencyId));
            vm.prank(signers[i]);
            emergencyMultisig.approve(emergencyId);
        }
        assertTrue(emergencyMultisig.canExecute(emergencyId));
        uint256 relayed = optimisticPlugin.proposalCount();
        emergencyMultisig.execute(emergencyId, "ipfs://", actions);
        assertEq(optimisticPlugin.proposalCount(), relayed + 1, "Relayed and executed");
        assertFalse(emergencyMultisig.canExecute(emergencyId));
    }

    // A new registry

    /// @dev The registry cannot be upgraded. A new one takes its place in the settings of the
    /// SignerList, and the signers register on it
    function test_TheCouncilSwitchesToANewRegistry() public {
        (uint256 id, uint256 emergencyId) = _createProposals(alice);
        vm.startPrank(agent);
        multisig.approve(id, false);
        emergencyMultisig.approve(emergencyId);
        vm.stopPrank();

        EncryptionRegistry newRegistry = new EncryptionRegistry(signerList);
        vm.prank(alice);
        signerList.updateSettings(SignerList.Settings(newRegistry, 3));
        vm.roll(block.number + 1);

        // The votes that were cast stay, and cannot be cast again
        assertTrue(multisig.hasApproved(id, david));
        assertTrue(emergencyMultisig.hasApproved(emergencyId, david));
        _assertCannotApprove(id, emergencyId, david);
        _assertCannotApprove(id, emergencyId, agent);

        // Nothing is registered on the new one: each signer votes for itself
        assertEq(signerList.getEncryptionAgents().length, 0);
        (id, emergencyId) = _createProposals(alice);
        _assertVoter(id, emergencyId, david, david);
        _assertCannotAct(id, emergencyId, agent);

        // Until it appoints an agent there
        vm.prank(david);
        newRegistry.appointAgent(agent);
        vm.prank(agent);
        newRegistry.setPublicKey(david, "david");
        _assertVoter(id, emergencyId, david, agent);
        _assertCannotAct(id, emergencyId, david);
        assertEq(signerList.getEncryptionAgents()[0], agent);

        // The SignerList cleans the registry that it uses
        _removeSigner(david);
        _addSigner(address(0x5555));
        assertEq(newRegistry.appointerOf(agent), address(0));
        assertEq(registry.appointerOf(agent), david, "The first one is left as it was");
    }

    // Helpers

    function _addSigner(address _signer) internal {
        vm.prank(alice);
        signerList.addSigners(_one(_signer));
        vm.roll(block.number + 1);
    }

    function _removeSigner(address _signer) internal {
        vm.prank(alice);
        signerList.removeSigners(_one(_signer));
        vm.roll(block.number + 1);
    }

    function _one(address _account) internal pure returns (address[] memory list) {
        list = new address[](1);
        list[0] = _account;
    }

    function _createProposals(address _from) internal returns (uint256 id, uint256 emergencyId) {
        IDAO.Action[] memory actions = new IDAO.Action[](0);
        vm.startPrank(_from);
        id = multisig.createProposal("ipfs://", actions, optimisticPlugin, false);
        emergencyId = emergencyMultisig.createProposal(
            "ipfs://payload",
            keccak256("ipfs://"),
            emergencyMultisig.hashActions(actions),
            optimisticPlugin,
            false
        );
        vm.stopPrank();
    }

    /// @dev The given voter, and nobody else, casts the vote of the seat
    function _assertVoter(
        uint256 _id,
        uint256 _emergencyId,
        address _seat,
        address _voter
    )
        internal
    {
        (address owner, address voter) =
            signerList.resolveEncryptionAccountAtBlock(_voter, block.number - 1);
        assertEq(owner, _seat, "It votes for another seat");
        assertEq(voter, _voter, "It does not vote");
        assertTrue(multisig.canApprove(_id, _voter));
        assertTrue(emergencyMultisig.canApprove(_emergencyId, _voter));
        assertTrue(signerList.isListedOrAppointedByListed(_voter));
    }

    function _assertCannotApprove(
        uint256 _id,
        uint256 _emergencyId,
        address _who
    )
        internal
    {
        assertFalse(multisig.canApprove(_id, _who), "It can approve");
        assertFalse(emergencyMultisig.canApprove(_emergencyId, _who), "It can approve");
        vm.startPrank(_who);
        vm.expectRevert(abi.encodeWithSelector(Multisig.ApprovalCastForbidden.selector, _id, _who));
        multisig.approve(_id, false);
        vm.expectRevert(
            abi.encodeWithSelector(
                EmergencyMultisig.ApprovalCastForbidden.selector, _emergencyId, _who
            )
        );
        emergencyMultisig.approve(_emergencyId);
        vm.stopPrank();
    }

    /// @dev It can neither approve nor create proposals, unless it is a listed signer
    function _assertCannotAct(uint256 _id, uint256 _emergencyId, address _who) internal {
        _assertCannotApprove(_id, _emergencyId, _who);
        if (signerList.isListed(_who)) return;

        assertFalse(signerList.isListedOrAppointedByListed(_who), "It can create proposals");
        IDAO.Action[] memory actions = new IDAO.Action[](0);
        vm.startPrank(_who);
        vm.expectRevert(abi.encodeWithSelector(Multisig.ProposalCreationForbidden.selector, _who));
        multisig.createProposal("ipfs://", actions, optimisticPlugin, false);
        vm.expectRevert(
            abi.encodeWithSelector(EmergencyMultisig.ProposalCreationForbidden.selector, _who)
        );
        emergencyMultisig.createProposal(
            "ipfs://payload", bytes32(0), bytes32(0), optimisticPlugin, false
        );
        vm.stopPrank();
    }
}
