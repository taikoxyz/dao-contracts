// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EmergencyMultisig } from "../../src/EmergencyMultisig.sol";
import { EncryptionRegistry } from "../../src/EncryptionRegistry.sol";
import { EncryptionRegistryV2 } from "../../src/EncryptionRegistryV2.sol";
import { Multisig } from "../../src/Multisig.sol";
import { OptimisticTokenVotingPlugin } from "../../src/OptimisticTokenVotingPlugin.sol";
import {
    SignerList,
    UPDATE_SIGNER_LIST_PERMISSION_ID,
    UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID
} from "../../src/SignerList.sol";
import { DeployedEncryptionRegistry } from "../deployed/DeployedEncryptionRegistry.sol";
import { DaoBuilder } from "../helpers/DaoBuilder.sol";
import { WalletMock } from "../mocks/WalletMocks.sol";
import { AragonTest } from "./AragonTest.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";

/// @dev Missing in this version of forge-std
interface VmState {
    function cool(address target) external;
    function snapshotState() external returns (uint256);
    function revertToState(uint256 id) external returns (bool);
}

/// @notice A DAO with the settings of the one on mainnet: 5 members, one of them with an agent, 3 approvals for the standard multisig, 4 for the emergency one, 10 + 7 days, the registry as deployed, and the DAO as the only owner.
abstract contract PqCouncilTest is AragonTest {
    VmState constant vmState = VmState(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint16 constant MIN_LENGTH = 4;
    uint32 constant DURATION = 10 days;
    uint32 constant EXIT_WINDOW = 7 days;

    DAO dao;
    OptimisticTokenVotingPlugin optimisticPlugin;
    Multisig multisig;
    EmergencyMultisig emergencyMultisig;
    SignerList signerList;
    EncryptionRegistry v1;
    EncryptionRegistryV2 v2;

    address immutable erin = address(0xe419);
    address immutable agent = address(0xa9e47);
    address immutable wallet = address(0xc0de);
    WalletMock immutable emptyWallet = new WalletMock(WalletMock.Answer.NOTHING);

    /// @dev The members, and who votes for each of them
    address[] council;
    address[] voters;

    function setUp() public virtual {
        vm.label(erin, "Erin");
        vm.label(agent, "Agent of Alice");
        vm.label(wallet, "Wallet");

        DaoBuilder _builder = new DaoBuilder().withMultisigMember(alice).withMultisigMember(bob)
            .withMultisigMember(carol).withMultisigMember(david).withMultisigMember(erin);
        (dao, optimisticPlugin, multisig, emergencyMultisig,, signerList,,) = _builder.withMinApprovals(
                3
            ).withDuration(DURATION).withTimelock(EXIT_WINDOW).withMinDuration(0).withSkipL2()
            .build();
        v1 = EncryptionRegistry(address(new DeployedEncryptionRegistry(signerList)));

        vm.startPrank(alice);
        dao.grant(address(dao), address(dao), dao.ROOT_PERMISSION_ID());
        dao.grant(address(signerList), address(dao), UPDATE_SIGNER_LIST_PERMISSION_ID);
        dao.grant(address(signerList), address(dao), UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID);
        dao.grant(
            address(emergencyMultisig),
            address(dao),
            emergencyMultisig.UPDATE_MULTISIG_SETTINGS_PERMISSION_ID()
        );
        dao.grant(
            address(multisig), address(dao), multisig.UPDATE_MULTISIG_SETTINGS_PERMISSION_ID()
        );
        dao.revoke(address(optimisticPlugin), alice, optimisticPlugin.PROPOSER_PERMISSION_ID());
        dao.revoke(address(dao), alice, dao.ROOT_PERMISSION_ID());
        v1.appointAgent(agent);
        vm.stopPrank();

        vm.startPrank(address(dao));
        signerList.updateSettings(SignerList.Settings(v1, MIN_LENGTH));
        emergencyMultisig.updateMultisigSettings(
            EmergencyMultisig.MultisigSettings({
                onlyListed: true,
                minApprovals: 4,
                signerList: signerList,
                proposalExpirationPeriod: 10 days
            })
        );
        vm.stopPrank();

        council = [alice, bob, carol, david, erin];
        voters = [agent, bob, carol, david, erin];
        vm.prank(agent);
        v1.setPublicKey(alice, "alice");
        for (uint256 i = 1; i < council.length; i++) {
            vm.prank(council[i]);
            v1.setOwnPublicKey(bytes32(uint256(uint160(council[i]))));
        }
        vm.roll(block.number + 1);
        v2 = new EncryptionRegistryV2(signerList);
    }

    // The switch

    function _switch() internal {
        vm.prank(address(dao));
        v2.importAccounts(v1);
        _setRegistry(address(v2));
    }

    function _setRegistry(address _registry) internal {
        vm.prank(address(dao));
        signerList.updateSettings(SignerList.Settings(EncryptionRegistry(_registry), MIN_LENGTH));
    }

    // The members

    /// @dev Stands for 0xef0101 || address, which this EVM rejects for now. The registry treats both alike: see testFuzz_TellsWhichCodeKeepsTheKeyAlive.
    function _migrate(address _account) internal {
        vm.etch(_account, address(emptyWallet).code);
    }

    function _migrateCouncil() internal {
        for (uint256 i; i < council.length; i++) {
            _migrate(council[i]);
            _migrate(voters[i]);
        }
    }

    function _addSigner(address _signer) internal {
        vm.prank(address(dao));
        signerList.addSigners(_one(_signer));
    }

    function _removeSigner(address _signer) internal {
        vm.prank(address(dao));
        signerList.removeSigners(_one(_signer));
    }

    function _one(address _account) internal pure returns (address[] memory list) {
        list = new address[](1);
        list[0] = _account;
    }

    // The requirement

    function _require(uint256 _period) internal {
        _requireFor(_period, council);
    }

    function _requireFor(uint256 _period, address[] memory _members) internal {
        vm.prank(address(dao));
        v2.requirePqUntil(uint64(block.timestamp + _period), _members);
    }

    function _endRequirement() internal {
        vm.prank(address(dao));
        v2.requirePqUntil(0, new address[](0));
    }

    // Proposals

    function _create(address _from, IDAO.Action[] memory _actions) internal returns (uint256) {
        vm.prank(_from);
        return multisig.createProposal("ipfs://", _actions, optimisticPlugin, false);
    }

    function _create() internal returns (uint256) {
        return _create(david, new IDAO.Action[](0));
    }

    function _createEmergency(
        address _from,
        IDAO.Action[] memory _actions
    )
        internal
        returns (uint256)
    {
        vm.prank(_from);
        return emergencyMultisig.createProposal(
            "ipfs://payload",
            keccak256("ipfs://"),
            keccak256(abi.encode(_actions)),
            optimisticPlugin,
            false
        );
    }

    function _createEmergency() internal returns (uint256) {
        return _createEmergency(david, new IDAO.Action[](0));
    }

    /// @dev Exactly the approvals that it needs, by the first voters. Then the waiting times
    function _passStandard(IDAO.Action[] memory _actions) internal {
        uint256 _pid = _approveStandard(_actions);
        vm.warp(block.timestamp + DURATION + EXIT_WINDOW - 1);
        vm.expectRevert(
            abi.encodeWithSelector(
                OptimisticTokenVotingPlugin.ProposalExecutionForbidden.selector, _pid
            )
        );
        optimisticPlugin.execute(_pid);
        vm.warp(block.timestamp + 1);
        optimisticPlugin.execute(_pid);
        vm.roll(block.number + 1);
    }

    function _approveStandard(IDAO.Action[] memory _actions) internal returns (uint256 pid) {
        uint256 _id = _create(voters[0], _actions);
        uint256 _index = optimisticPlugin.proposalCount();
        for (uint256 i; i < 3; i++) {
            vm.prank(voters[i]);
            multisig.approve(_id, i == 2);
        }
        pid = block.timestamp << 128 | (block.timestamp + DURATION) << 64 | _index;
    }

    function _passEmergency(IDAO.Action[] memory _actions) internal {
        uint256 _id = _approveEmergency(_actions);
        emergencyMultisig.execute(_id, "ipfs://", _actions);
        vm.roll(block.number + 1);
    }

    function _approveEmergency(IDAO.Action[] memory _actions) internal returns (uint256 id) {
        id = _createEmergency(voters[0], _actions);
        for (uint256 i; i < 4; i++) {
            vm.prank(voters[i]);
            emergencyMultisig.approve(id);
        }
    }

    // Assertions

    function _assertCanApprove(
        uint256 _id,
        uint256 _emergencyId,
        address _who,
        bool _expected
    )
        internal
    {
        assertEq(multisig.canApprove(_id, _who), _expected);
        assertEq(emergencyMultisig.canApprove(_emergencyId, _who), _expected);
    }

    /// @dev Both registries return the same for the given account
    function _assertSame(address _account) internal {
        (address a1, bytes32 k1) = v1.accounts(_account);
        (address a2, bytes32 k2) = v2.accounts(_account);
        assertEq(a1, a2);
        assertEq(k1, k2);
        assertEq(v1.appointerOf(_account), v2.appointerOf(_account));
        assertEq(v1.getAppointedAgent(_account), v2.getAppointedAgent(_account));
    }
}
