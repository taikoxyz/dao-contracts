// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EmergencyMultisig } from "../../src/EmergencyMultisig.sol";
import { Multisig } from "../../src/Multisig.sol";
import { OptimisticTokenVotingPlugin } from "../../src/OptimisticTokenVotingPlugin.sol";
import { SignerList } from "../../src/SignerList.sol";
import { StandardProposalCondition } from "../../src/conditions/StandardProposalCondition.sol";
import { TaikoDaoFactory } from "../../src/factory/TaikoDaoFactory.sol";
import { createProxyAndCall } from "../../src/helpers/proxy.sol";
import { EmergencyMultisigPluginSetup } from "../../src/setup/EmergencyMultisigPluginSetup.sol";
import { MultisigPluginSetup } from "../../src/setup/MultisigPluginSetup.sol";
import {
    OptimisticTokenVotingPluginSetup
} from "../../src/setup/OptimisticTokenVotingPluginSetup.sol";
import { AragonTest } from "../base/AragonTest.sol";
import { GovernanceERC20Mock } from "../mocks/GovernanceERC20Mock.sol";
import { TaikoL1Mock } from "../mocks/TaikoL1Mock.sol";
import { MockDaoFactory } from "../mocks/osx/MockDaoFactory.sol";
import { MockPluginSetupProcessor } from "../mocks/osx/MockPSP.sol";
import { MockPluginRepoRegistry } from "../mocks/osx/MockPluginRepoRegistry.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";
import { IPermissionCondition } from "@aragon/osx/core/permission/IPermissionCondition.sol";
import { DaoUnauthorized } from "@aragon/osx/core/utils/auth.sol";
import { PluginRepoFactory } from "@aragon/osx/framework/plugin/repo/PluginRepoFactory.sol";
import { PluginRepoRegistry } from "@aragon/osx/framework/plugin/repo/PluginRepoRegistry.sol";
import { PluginSetupProcessor } from "@aragon/osx/framework/plugin/setup/PluginSetupProcessor.sol";
import { GovernanceERC20 } from "@aragon/osx/token/ERC20/governance/GovernanceERC20.sol";
import {
    GovernanceWrappedERC20
} from "@aragon/osx/token/ERC20/governance/GovernanceWrappedERC20.sol";

/// @notice The two paths of a proposal, from the multisigs to the DAO, on a DAO that the factory
/// deployed: what the standard multisig relays waits for the veto period and the timelock, and only
/// the emergency multisig gets an immediate execution.
contract GovernanceLifecycleTest is AragonTest {
    uint32 constant STD_DURATION = 10 days;
    uint32 constant TIMELOCK = 7 days;
    bytes32 constant PROPOSER_PERMISSION_ID = keccak256("PROPOSER_PERMISSION");

    DAO dao;
    Multisig multisig;
    EmergencyMultisig emergencyMultisig;
    OptimisticTokenVotingPlugin plugin;
    SignerList signerList;
    GovernanceERC20Mock token;

    address immutable erin = address(0xe419);
    // 90%, 9% and 1% of the voting power. The veto needs 10%
    address immutable whale = address(0x9000);
    address immutable holder = address(0x0900);
    address immutable smallHolder = address(0x0100);
    address immutable receiver = address(0x7777);

    function setUp() public {
        // As on a real chain, where the timestamp is far greater than the block number
        vm.warp(1_700_000_000);
        vm.roll(20_000_000);

        TaikoDaoFactory factory = new TaikoDaoFactory(_settings());
        factory.deployOnce();
        TaikoDaoFactory.Deployment memory deployment = factory.getDeployment();
        dao = deployment.dao;
        multisig = deployment.multisigPlugin;
        emergencyMultisig = deployment.emergencyMultisigPlugin;
        plugin = deployment.optimisticTokenVotingPlugin;
        signerList = deployment.signerList;

        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
    }

    // The permission of each multisig

    function test_TheStandardMultisigIsBoundByTheMinimumDuration() public {
        assertFalse(_canPropose(address(multisig), 0), "Immediate execution");
        assertFalse(_canPropose(address(multisig), 1), "No time to veto");
        assertFalse(_canPropose(address(multisig), STD_DURATION - 1), "Below the minimum");
        assertTrue(_canPropose(address(multisig), STD_DURATION), "At the minimum");
        assertTrue(_canPropose(address(multisig), STD_DURATION + 1), "Above the minimum");
        assertFalse(
            dao.hasPermission(address(plugin), address(multisig), PROPOSER_PERMISSION_ID, ""),
            "Not for another call"
        );
    }

    function test_TheEmergencyMultisigCanProposeWithAnyDuration() public {
        assertTrue(_canPropose(address(emergencyMultisig), 0));
        assertTrue(_canPropose(address(emergencyMultisig), STD_DURATION));
        assertTrue(
            dao.hasPermission(
                address(plugin), address(emergencyMultisig), PROPOSER_PERMISSION_ID, ""
            )
        );
    }

    function test_NobodyElseCanPropose() public {
        IDAO.Action[] memory actions = _mintAction();
        address[4] memory others = [alice, whale, address(dao), address(this)];
        for (uint256 i; i < others.length; i++) {
            assertFalse(_canPropose(others[i], 0));
            assertFalse(_canPropose(others[i], STD_DURATION));
            vm.prank(others[i]);
            _expectUnauthorized(others[i]);
            plugin.createProposal("ipfs://", actions, 0, STD_DURATION);
        }
    }

    // Standard proposals

    function test_AStandardProposalWaitsForTheVetoPeriodAndTheTimelock() public {
        uint256 proposalId = _relayStandardProposal();
        (, uint64 startDate, uint64 endDate) = plugin.parseProposalId(proposalId);
        assertEq(endDate - startDate, STD_DURATION);
        assertEq(token.balanceOf(receiver), 0, "Nothing is executed when it is relayed");

        // A veto below the threshold does not stop it
        vm.prank(holder);
        plugin.veto(proposalId);
        assertFalse(plugin.isMinVetoRatioReached(proposalId));

        // Not during the veto period
        _expectCannotExecute(proposalId);
        vm.warp(endDate - 1);
        assertTrue(plugin.canVeto(proposalId, smallHolder));
        _expectCannotExecute(proposalId);

        // Not during the timelock, when nobody can veto any more
        vm.warp(endDate);
        assertFalse(plugin.canVeto(proposalId, smallHolder));
        _expectCannotExecute(proposalId);
        vm.warp(endDate + TIMELOCK - 1);
        _expectCannotExecute(proposalId);

        // Anyone can execute it afterwards, once
        vm.warp(endDate + TIMELOCK);
        assertTrue(plugin.canExecute(proposalId));
        vm.prank(receiver);
        plugin.execute(proposalId);
        assertEq(token.balanceOf(receiver), 1 ether);
        _expectCannotExecute(proposalId);
    }

    function test_AStandardProposalIsDefeatedByTheVeto() public {
        uint256 proposalId = _relayStandardProposal();
        (,, uint64 endDate) = plugin.parseProposalId(proposalId);

        // 9% and then 1%: the threshold is reached
        vm.prank(holder);
        plugin.veto(proposalId);
        assertFalse(plugin.isMinVetoRatioReached(proposalId));
        vm.prank(smallHolder);
        plugin.veto(proposalId);
        assertTrue(plugin.isMinVetoRatioReached(proposalId));

        vm.warp(endDate + TIMELOCK);
        _expectCannotExecute(proposalId);
        vm.warp(endDate + 365 days);
        _expectCannotExecute(proposalId);
        assertEq(token.balanceOf(receiver), 0);
    }

    function test_VotingPowerThatArrivesAfterTheProposalDoesNotVeto() public {
        address latecomer = address(0x1a7e);
        uint256 proposalId = _relayStandardProposal();

        // The whole supply again, delegated after the proposal was relayed
        token.mintAndDelegate(latecomer, 100 ether);
        vm.warp(block.timestamp + 1 days);
        assertFalse(plugin.canVeto(proposalId, latecomer));
        vm.prank(latecomer);
        vm.expectRevert(
            abi.encodeWithSelector(
                OptimisticTokenVotingPlugin.ProposalVetoingForbidden.selector, proposalId, latecomer
            )
        );
        plugin.veto(proposalId);
    }

    // The standard multisig with a shorter duration than the minimum

    function test_TheStandardMultisigCannotRelayWithAShorterDuration() public {
        uint32[3] memory tooShort = [0, 1, STD_DURATION - 1];
        for (uint256 i; i < tooShort.length; i++) {
            _setRelayDuration(tooShort[i]);
            uint256 id = _createStandardProposal();

            // The last approval cannot relay it
            vm.prank(carol);
            _expectUnauthorized(address(multisig));
            multisig.approve(id, true);

            // Nor anyone, once it has the approvals
            vm.prank(carol);
            multisig.approve(id, false);
            assertTrue(multisig.canExecute(id));
            _expectUnauthorized(address(multisig));
            multisig.execute(id);

            assertEq(plugin.proposalCount(), 0, "Nothing reaches the plugin");
            assertEq(token.balanceOf(receiver), 0, "Nothing reaches the DAO");
        }

        // With the minimum, the proposal that was waiting is relayed
        _setRelayDuration(STD_DURATION);
        multisig.execute(2);
        assertEq(plugin.proposalCount(), 1);
        assertEq(token.balanceOf(receiver), 0, "It waits for the veto period and the timelock");
    }

    function test_TheDaoChangesTheMinimumDurationWithANewCondition() public {
        // Lowering the duration of the multisig is not enough
        _setRelayDuration(5 days);
        uint256 id = _createStandardProposal();
        vm.prank(carol);
        _expectUnauthorized(address(multisig));
        multisig.approve(id, true);

        // The DAO replaces the condition. Granting with a condition reverts while the permission
        // is granted with another one, so it revokes first
        IPermissionCondition condition = new StandardProposalCondition(5 days);
        vm.startPrank(address(dao));
        dao.revoke(address(plugin), address(multisig), PROPOSER_PERMISSION_ID);
        dao.grantWithCondition(
            address(plugin), address(multisig), PROPOSER_PERMISSION_ID, condition
        );
        vm.stopPrank();

        assertFalse(_canPropose(address(multisig), 0));
        assertFalse(_canPropose(address(multisig), 5 days - 1));
        assertTrue(_canPropose(address(multisig), 5 days));

        vm.prank(carol);
        multisig.approve(id, true);
        (, uint64 startDate, uint64 endDate) = plugin.parseProposalId(plugin.proposalIds(0));
        assertEq(endDate - startDate, 5 days);
        assertEq(token.balanceOf(receiver), 0);
    }

    // Emergency proposals

    function test_AnEmergencyProposalIsExecutedAtOnce() public {
        IDAO.Action[] memory actions = _mintAction();
        bytes32 actionsHash = emergencyMultisig.hashActions(actions);
        vm.prank(alice);
        uint256 id = emergencyMultisig.createProposal(
            "ipfs://payload", keccak256("ipfs://"), actionsHash, plugin, true
        );
        address[3] memory others = [bob, carol, david];
        for (uint256 i; i < others.length; i++) {
            assertFalse(emergencyMultisig.canExecute(id), "It needs 4 approvals");
            vm.prank(others[i]);
            emergencyMultisig.approve(id);
        }
        assertTrue(emergencyMultisig.canExecute(id));
        assertEq(token.balanceOf(receiver), 0);

        // Anyone who knows the actions relays it, and the DAO executes them in the same call
        vm.prank(receiver);
        emergencyMultisig.execute(id, "ipfs://", actions);
        assertEq(token.balanceOf(receiver), 1 ether);

        uint256 proposalId = plugin.proposalIds(0);
        (bool open, bool executed,,,,,) = plugin.getProposal(proposalId);
        assertFalse(open);
        assertTrue(executed);
        assertFalse(plugin.canVeto(proposalId, whale), "No veto on an emergency proposal");
        _expectCannotExecute(proposalId);
    }

    function test_AnEmergencyProposalNeedsItsApprovals() public {
        IDAO.Action[] memory actions = _mintAction();
        bytes32 actionsHash = emergencyMultisig.hashActions(actions);
        vm.prank(alice);
        uint256 id = emergencyMultisig.createProposal(
            "ipfs://payload", keccak256("ipfs://"), actionsHash, plugin, true
        );
        vm.prank(bob);
        emergencyMultisig.approve(id);
        vm.prank(carol);
        emergencyMultisig.approve(id);

        // The approvals of the standard multisig are not enough here
        vm.expectRevert(
            abi.encodeWithSelector(EmergencyMultisig.ProposalExecutionForbidden.selector, id)
        );
        emergencyMultisig.execute(id, "ipfs://", actions);
        assertEq(plugin.proposalCount(), 0);
        assertEq(token.balanceOf(receiver), 0);
    }

    // Helpers

    function _settings() internal returns (TaikoDaoFactory.DeploymentSettings memory s) {
        DAO tempMgmtDao = DAO(
            payable(createProxyAndCall(
                    address(DAO_BASE),
                    abi.encodeCall(DAO.initialize, ("", address(this), address(0x0), ""))
                ))
        );
        token = new GovernanceERC20Mock(address(tempMgmtDao));
        token.mintAndDelegate(whale, 90 ether);
        token.mintAndDelegate(holder, 9 ether);
        token.mintAndDelegate(smallHolder, 1 ether);

        s.multisigMembers = new address[](5);
        s.multisigMembers[0] = alice;
        s.multisigMembers[1] = bob;
        s.multisigMembers[2] = carol;
        s.multisigMembers[3] = david;
        s.multisigMembers[4] = erin;

        s.multisigPluginSetup = new MultisigPluginSetup();
        s.emergencyMultisigPluginSetup = new EmergencyMultisigPluginSetup();
        s.optimisticTokenVotingPluginSetup = new OptimisticTokenVotingPluginSetup(
            new GovernanceERC20(
                tempMgmtDao,
                "",
                "",
                GovernanceERC20.MintSettings({
                    receivers: new address[](0), amounts: new uint256[](0)
                })
            ),
            new GovernanceWrappedERC20(token, "", "")
        );

        address[] memory setups = new address[](3);
        // In reverse order: the mock takes them from the end
        setups[2] = address(s.multisigPluginSetup);
        setups[1] = address(s.emergencyMultisigPluginSetup);
        setups[0] = address(s.optimisticTokenVotingPluginSetup);
        MockPluginSetupProcessor psp = new MockPluginSetupProcessor(setups);

        s.tokenAddress = token;
        s.taikoL1ContractAddress = address(new TaikoL1Mock());
        s.taikoBridgeAddress = taikoBridge;
        s.timelockPeriod = TIMELOCK;
        s.l2InactivityPeriod = 10 minutes;
        s.l2AggregationGracePeriod = 2 days;
        s.skipL2 = true;
        s.minVetoRatio = 100_000;
        s.minStdProposalDuration = STD_DURATION;
        s.minStdApprovals = 3;
        s.minEmergencyApprovals = 4;
        s.osxDaoFactory = address(new MockDaoFactory(psp));
        s.pluginSetupProcessor = PluginSetupProcessor(address(psp));
        s.pluginRepoFactory =
            new PluginRepoFactory(PluginRepoRegistry(address(new MockPluginRepoRegistry())));
        s.multisigExpirationPeriod = 14 days;
        s.stdMultisigEnsDomain = "multisig";
        s.emergencyMultisigEnsDomain = "eMultisig";
        s.optimisticTokenVotingEnsDomain = "optimistic";
    }

    /// @dev The DAO mints one token of the test token for the receiver
    function _mintAction() internal view returns (IDAO.Action[] memory actions) {
        actions = new IDAO.Action[](1);
        actions[0] = IDAO.Action({
            to: address(token), value: 0, data: abi.encodeCall(token.mintTo, (receiver, 1 ether))
        });
    }

    /// @dev Created by alice, with her approval and the one of bob
    function _createStandardProposal() internal returns (uint256 id) {
        IDAO.Action[] memory actions = _mintAction();
        vm.prank(alice);
        id = multisig.createProposal("ipfs://", actions, plugin, true);
        vm.prank(bob);
        multisig.approve(id, false);
    }

    function _relayStandardProposal() internal returns (uint256 proposalId) {
        uint256 id = _createStandardProposal();
        vm.prank(carol);
        multisig.approve(id, true);
        proposalId = plugin.proposalIds(plugin.proposalCount() - 1);
    }

    function _setRelayDuration(uint32 _duration) internal {
        vm.prank(address(dao));
        multisig.updateMultisigSettings(
            Multisig.MultisigSettings({
                onlyListed: true,
                minApprovals: 3,
                destinationProposalDuration: _duration,
                signerList: signerList,
                proposalExpirationPeriod: 14 days
            })
        );
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
    }

    function _canPropose(address _who, uint64 _duration) internal view returns (bool) {
        IDAO.Action[] memory actions = new IDAO.Action[](0);
        return dao.hasPermission(
            address(plugin),
            _who,
            PROPOSER_PERMISSION_ID,
            abi.encodeCall(plugin.createProposal, ("ipfs://", actions, 0, _duration))
        );
    }

    function _expectUnauthorized(address _who) internal {
        vm.expectRevert(
            abi.encodeWithSelector(
                DaoUnauthorized.selector,
                address(dao),
                address(plugin),
                _who,
                PROPOSER_PERMISSION_ID
            )
        );
    }

    function _expectCannotExecute(uint256 _proposalId) internal {
        assertFalse(plugin.canExecute(_proposalId));
        vm.expectRevert(
            abi.encodeWithSelector(
                OptimisticTokenVotingPlugin.ProposalExecutionForbidden.selector, _proposalId
            )
        );
        plugin.execute(_proposalId);
    }
}
