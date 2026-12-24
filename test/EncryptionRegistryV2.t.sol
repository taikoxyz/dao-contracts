// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EmergencyMultisig } from "../src/EmergencyMultisig.sol";
import { EncryptionRegistry, IEncryptionRegistry } from "../src/EncryptionRegistry.sol";
import { EncryptionRegistryV2 } from "../src/EncryptionRegistryV2.sol";
import { Multisig } from "../src/Multisig.sol";
import { SignerList } from "../src/SignerList.sol";
import { IEncryptionRegistryV2 } from "../src/interfaces/IEncryptionRegistryV2.sol";
import { PqCouncilTest } from "./base/PqCouncilTest.sol";
import {
    BadModulesSafeMock,
    BadSafeMock,
    BurningSafeMock,
    RevertingSafeMock,
    SafeMock,
    TwoFacedAgent,
    WalletMock
} from "./mocks/WalletMocks.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";
import { IERC165 } from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

contract RegistryHarness is EncryptionRegistryV2 {
    constructor(SignerList _signerList) EncryptionRegistryV2(_signerList) { }

    function isEip7702Delegation(bytes memory _code) external pure returns (bool) {
        return _isEip7702Delegation(_code);
    }
}

contract EncryptionRegistryV2Test is PqCouncilTest {
    // Duplicated from the contract, to be able to emit them here
    event PublicKeySet(address account, bytes32 publicKey);
    event AgentAppointed(address account, address agent);
    event PqPublicKeySet(address account, bytes publicKey);
    event PqRequired(uint64 until);
    event PqSeatApproved(address indexed member, uint64 until);

    // Deployment

    function test_Deploys() public {
        assertEq(address(v2.signerList()), address(signerList));
        assertEq(v2.dao(), address(dao));
        assertEq(v2.pqRequiredUntil(), 0);
        assertFalse(v2.isPqRequired());
        assertEq(v2.getRegisteredAccounts().length, 0);
        assertEq(v2.PQ_PUBLIC_KEY_LENGTH(), 1184);
        assertEq(v2.MAX_REQUIREMENT_PERIOD(), 365 days);
        assertTrue(v2.supportsInterface(type(IERC165).interfaceId));
        assertTrue(
            v2.supportsInterface(type(IEncryptionRegistry).interfaceId), "The SignerList checks it"
        );
        assertTrue(v2.supportsInterface(type(IEncryptionRegistryV2).interfaceId));
        assertFalse(v2.supportsInterface(0xffffffff));
    }

    function test_RevertWhen_TheSignerListIsNotValid() public {
        vm.expectRevert(IEncryptionRegistry.InvalidAddressList.selector);
        new EncryptionRegistryV2(SignerList(address(dao)));
        vm.expectRevert();
        new EncryptionRegistryV2(SignerList(wallet));
    }

    // Import

    function test_ImportsTheAccounts() public {
        for (uint256 i; i < council.length; i++) {
            (address a, bytes32 key) = v1.accounts(council[i]);
            vm.expectEmit(true, true, true, true, address(v2));
            emit AgentAppointed(council[i], a);
            vm.expectEmit(true, true, true, true, address(v2));
            emit PublicKeySet(council[i], key);
        }
        _switch();

        assertEq(abi.encode(v2.getRegisteredAccounts()), abi.encode(v1.getRegisteredAccounts()));
        for (uint256 i; i < council.length; i++) {
            assertEq(v2.accountList(i), council[i]);
            _assertSame(council[i]);
            _assertSame(voters[i]);
            assertEq(v2.pqPublicKeyOf(council[i]).length, 0);
        }
        assertEq(v2.registeredAppointerOf(agent), alice);
        assertEq(signerList.getEncryptionAgents()[0], agent);
    }

    function test_SkipsTheAccountsThatAreNotListed() public {
        _addSigner(address(0x5555));
        _removeSigner(alice);
        _switch();
        assertEq(v2.getRegisteredAccounts().length, 4);
        (address a, bytes32 key) = v2.accounts(alice);
        assertEq(a, address(0));
        assertEq(key, 0);
        assertEq(v2.registeredAppointerOf(agent), address(0), "The agent is free");
        assertFalse(signerList.isListedOrAppointedByListed(agent));
    }

    /// @dev Someone who left and came back is not on the list of the first version. The seat works, and the person registers again
    function test_AMemberThatCameBackRegistersAgain() public {
        _addSigner(address(0x5555));
        _removeSigner(alice);
        _addSigner(address(0x6666)); // cleans the list of v1
        _addSigner(alice);
        assertEq(v1.getRegisteredAccounts().length, 4);
        _switch();
        vm.roll(block.number + 1);

        uint256 id = _create();
        assertTrue(multisig.canApprove(id, alice));
        assertFalse(multisig.canApprove(id, agent));
        vm.prank(alice);
        v2.appointAgent(agent);
        assertFalse(multisig.canApprove(id, alice));
        assertTrue(multisig.canApprove(id, agent));
        assertEq(v2.getRegisteredAccounts().length, 5);
    }

    /// @dev A signer that is added in the block of the import may bring what it had before it left. If there is a clean-up in the same block, it starts again
    function test_WhatIsImportedDoesNotCountAsNew() public {
        _addSigner(address(0x5555));
        _removeSigner(alice);
        vm.roll(block.number + 1);
        _addSigner(alice);
        _switch();
        _assertRecords(alice, agent, "alice", 0);
        uint256 snap = vmState.snapshotState();
        _addSigner(address(0x6666));
        _assertRecords(alice, address(0), 0, 0);
        assertEq(v2.registeredAppointerOf(agent), address(0));
        _assertRecords(bob, address(0), bytes32(uint256(uint160(bob))), 0);

        // What she registers after the import does
        vmState.revertToState(snap);
        vm.prank(alice);
        v2.appointAgent(wallet);
        _addSigner(address(0x6666));
        _assertRecords(alice, wallet, 0, 0);
    }

    /// @dev On the deployed version, the agent only votes for itself, and the vote of Alice is locked until she changes her agent. The import unlocks it
    function test_DoesNotImportAnAgentThatIsNowAMember() public {
        _addSigner(agent);
        vm.prank(agent);
        v1.setOwnPublicKey("agent");
        vm.roll(block.number + 1);
        uint256 id = _create();
        for (uint256 i; i < 2; i++) {
            assertTrue(multisig.canApprove(id, agent));
            assertEq(multisig.canApprove(id, alice), i == 1);
            (address owner,) = signerList.resolveEncryptionAccountAtBlock(agent, block.number - 1);
            assertEq(owner, agent);
            if (i == 0) _switch();
        }
        _assertRecords(alice, address(0), 0, 0);
        _assertRecords(agent, address(0), "agent", 0);
        assertEq(v2.registeredAppointerOf(agent), address(0));
        // Alice registers again
        assertEq(v2.getRegisteredAccounts().length, 5);
        assertEq(v2.accountList(0), bob);
        vm.prank(alice);
        v2.setOwnPublicKey("mine");
        assertEq(v2.accountList(5), alice);
    }

    function test_RevertWhen_ImportingTwiceOrFromAnotherSender() public {
        for (uint256 i; i < council.length; i++) {
            vm.prank(voters[i]);
            vm.expectRevert(IEncryptionRegistryV2.OnlyDao.selector);
            v2.importAccounts(v1);
        }
        _switch();
        vm.prank(address(dao));
        vm.expectRevert(IEncryptionRegistryV2.AlreadyImported.selector);
        v2.importAccounts(v1);
    }

    /// @dev Whatever happened on the first version, as deployed or as corrected later, nobody votes for someone else after the switch
    function testFuzz_ImportsAnyState(uint256[16] calldata _seeds, bool _corrected) public {
        if (_corrected) _useCorrectedV1();
        address[7] memory who = [alice, bob, carol, erin, agent, address(0x1111), address(0x2222)];
        for (uint256 i; i < _seeds.length; i++) {
            uint256 kind = (_seeds[i] >> 16) % 6;
            address from = who[_seeds[i] % 7];
            if (kind < 2) {
                vm.prank(address(dao));
                (bool done,) = address(signerList)
                    .call(
                        kind == 0
                            ? abi.encodeCall(signerList.addSigners, (_one(from)))
                            : abi.encodeCall(signerList.removeSigners, (_one(from)))
                    );
                done;
            } else {
                vm.prank(from);
                (bool done,) = address(v1).call(_randomCall(_seeds[i], who[(_seeds[i] >> 8) % 7]));
                done;
            }
        }
        address[] memory registered = v1.getRegisteredAccounts();
        address[] memory recipients = new address[](registered.length);
        _switch();

        uint256 n;
        for (uint256 i; i < registered.length; i++) {
            if (!signerList.isListed(registered[i])) continue;
            (address itsAgent, bytes32 key) = v1.accounts(registered[i]);
            // The agent only votes for itself, and the member registers again
            if (signerList.isListed(itsAgent)) {
                _assertRecords(registered[i], address(0), 0, 0);
                continue;
            }
            _assertRecords(registered[i], itsAgent, key, 0);
            recipients[n] = itsAgent == address(0) ? registered[i] : itsAgent;
            assertEq(v2.accountList(n++), registered[i]);
        }
        assertEq(v2.getRegisteredAccounts().length, n);
        assembly {
            mstore(recipients, n)
        }
        assertEq(
            abi.encode(signerList.getEncryptionAgents()), abi.encode(recipients), "Same recipients"
        );
        for (uint256 i; i < 7; i++) {
            address appointer = v2.appointerOf(who[i]);
            if (appointer == address(0)) continue;
            assertEq(v1.appointerOf(who[i]), appointer);
            assertEq(v2.getAppointedAgent(appointer), who[i]);
            assertFalse(signerList.isListed(who[i]), "Would lock the vote of the member");
        }
    }

    // Use

    function test_RevertWhen_WritingWhileNotInUse() public {
        // Neither before nor after
        _assertNoWrites();
        _switch();
        vm.prank(bob);
        v2.setOwnPublicKey("2");
        _setRegistry(address(v1));
        _assertNoWrites();
        (, bytes32 key) = v2.accounts(bob);
        assertEq(key, "2");
    }

    function _assertNoWrites() internal {
        vm.startPrank(bob);
        vm.expectRevert(IEncryptionRegistryV2.NotInUse.selector);
        v2.appointAgent(wallet);
        vm.expectRevert(IEncryptionRegistryV2.NotInUse.selector);
        v2.setOwnPublicKey("1");
        vm.expectRevert(IEncryptionRegistryV2.NotInUse.selector);
        v2.setPqPublicKey(bob, new bytes(1184));
        vm.stopPrank();
        vm.prank(address(dao));
        vm.expectRevert(IEncryptionRegistryV2.NotInUse.selector);
        v2.requirePqUntil(uint64(block.timestamp + 1), council);
        // Ending it is always possible
        _endRequirement();
    }

    /// @dev Same calls on both versions, same results, for accounts without code
    function testFuzz_MatchesTheFirstVersion(
        uint256[12] calldata _seeds,
        bool _corrected
    )
        public
    {
        if (_corrected) _useCorrectedV1();
        _switch();
        address[6] memory who = [alice, bob, carol, agent, address(0x1111), address(0x2222)];
        for (uint256 i; i < _seeds.length; i++) {
            address from = who[_seeds[i] % 6];
            bytes memory call = _randomCall(_seeds[i], who[(_seeds[i] >> 8) % 6]);
            vm.prank(from);
            (bool ok1, bytes memory r1) = address(v1).call(call);
            vm.prank(from);
            (bool ok2, bytes memory r2) = address(v2).call(call);
            assertEq(ok1, ok2, "Must succeed or fail alike");
            assertEq(r1, r2, "Must fail for the same reason");
            for (uint256 j; j < 6; j++) {
                _assertSame(who[j]);
            }
            assertEq(abi.encode(v1.getRegisteredAccounts()), abi.encode(v2.getRegisteredAccounts()));
        }
    }

    /// @dev The registry of src/ in place of the deployed one, with the same accounts
    function _useCorrectedV1() internal {
        v1 = new EncryptionRegistry(signerList);
        _setRegistry(address(v1));
        vm.prank(alice);
        v1.appointAgent(agent);
        vm.prank(agent);
        v1.setPublicKey(alice, "alice");
        for (uint256 i = 1; i < council.length; i++) {
            vm.prank(council[i]);
            v1.setOwnPublicKey(bytes32(uint256(uint160(council[i]))));
        }
    }

    function _randomCall(uint256 _seed, address _to) internal pure returns (bytes memory) {
        uint256 kind = (_seed >> 32) % 4;
        if (kind < 2) {
            return abi.encodeCall(
                IEncryptionRegistry.appointAgent, ((_seed >> 24) % 5 == 0 ? address(0) : _to)
            );
        } else if (kind == 2) {
            return abi.encodeCall(IEncryptionRegistry.setOwnPublicKey, (bytes32(_seed)));
        }
        return abi.encodeCall(IEncryptionRegistry.setPublicKey, (_to, bytes32(_seed)));
    }

    // Agents

    function test_AppointsAccountsWithCode() public {
        _migrate(wallet);
        vm.prank(bob);
        vm.expectRevert(IEncryptionRegistry.CannotAppointContracts.selector);
        v1.appointAgent(wallet);

        _switch();
        vm.prank(bob);
        vm.expectEmit(true, true, true, true, address(v2));
        emit AgentAppointed(bob, wallet);
        v2.appointAgent(wallet);
        vm.prank(wallet);
        v2.setPublicKey(bob, "wallet");
        uint256 id = _create();
        assertFalse(multisig.canApprove(id, bob));
        vm.prank(wallet);
        multisig.approve(id, false);
        assertTrue(multisig.hasApproved(id, bob));
        assertEq(signerList.getEncryptionAgents()[1], wallet);
    }

    /// @dev Also accounts that are still to migrate, EIP-7702 delegations and wallets of any kind, while there is no requirement
    function test_AppointsAnyKindOfAccountBeforeTheRequirement() public {
        _switch();
        vm.startPrank(bob);
        v2.appointAgent(wallet);
        vm.etch(wallet, abi.encodePacked(hex"ef0100", address(v1)));
        v2.appointAgent(address(0));
        v2.appointAgent(wallet);
        assertEq(v2.getAppointedAgent(bob), wallet);
        for (uint256 i; i <= uint256(type(WalletMock.Answer).max); i++) {
            address a = address(new WalletMock(WalletMock.Answer(i)));
            v2.appointAgent(a);
            assertEq(v2.appointerOf(a), bob);
        }
        assertEq(v2.registeredAppointerOf(wallet), address(0));
    }

    function test_ReplacingTheAgentErasesTheKeys() public {
        _switch();
        vm.startPrank(agent);
        v2.setPublicKey(alice, "new");
        v2.setPqPublicKey(alice, _pqKey(1));
        vm.stopPrank();

        // The same one: nothing changes, and there is no event
        vm.recordLogs();
        vm.prank(alice);
        v2.appointAgent(agent);
        assertEq(vm.getRecordedLogs().length, 0);
        (, bytes32 key) = v2.accounts(alice);
        assertEq(key, "new");
        assertEq(v2.pqPublicKeyOf(alice), _pqKey(1));

        vm.prank(alice);
        v2.appointAgent(wallet);
        assertEq(vm.getRecordedLogs().length, 1, "One event for the change");
        (, key) = v2.accounts(alice);
        assertEq(key, 0);
        assertEq(v2.pqPublicKeyOf(alice).length, 0);
        assertEq(v2.registeredAppointerOf(agent), address(0));
        vm.prank(agent);
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        v2.setPublicKey(alice, "old agent");
        vm.prank(agent);
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        v2.setPqPublicKey(alice, _pqKey(1));

        // Someone else can appoint the old one
        vm.prank(bob);
        v2.appointAgent(agent);
        assertEq(v2.appointerOf(agent), bob);
    }

    /// @dev Zero and the member itself both remove the agent, and so the keys
    function test_RemovesTheAgent() public {
        _switch();
        address[2] memory none = [address(0), alice];
        for (uint256 i; i < 2; i++) {
            vm.prank(alice);
            v2.appointAgent(wallet);
            vm.prank(wallet);
            v2.setPqPublicKey(alice, _pqKey(2));
            vm.prank(alice);
            vm.expectEmit(true, true, true, true, address(v2));
            emit AgentAppointed(alice, address(0));
            v2.appointAgent(none[i]);
            assertEq(v2.getAppointedAgent(alice), alice);
            assertEq(v2.appointerOf(wallet), address(0));
            assertEq(v2.appointerOf(address(0)), address(0));
            assertEq(v2.pqPublicKeyOf(alice).length, 0);
        }
        vm.prank(alice);
        v2.setOwnPublicKey("mine");
        assertTrue(multisig.canApprove(_create(), alice));
    }

    function test_RevertWhen_AppointingIsNotValid() public {
        _switch();
        vm.prank(wallet);
        vm.expectRevert(IEncryptionRegistry.MustBeListed.selector);
        v2.appointAgent(bob);
        vm.startPrank(bob);
        vm.expectRevert(IEncryptionRegistry.AlreadyListed.selector);
        v2.appointAgent(carol);
        vm.expectRevert(IEncryptionRegistry.AlreadyAppointed.selector);
        v2.appointAgent(agent);
    }

    // Keys

    function test_SetsTheX25519Keys() public {
        _switch();
        vm.prank(agent);
        vm.expectEmit(true, true, true, true, address(v2));
        emit PublicKeySet(alice, "1");
        v2.setPublicKey(alice, "1");
        vm.prank(bob);
        vm.expectEmit(true, true, true, true, address(v2));
        emit PublicKeySet(bob, "2");
        v2.setOwnPublicKey("2");
        (, bytes32 key) = v2.accounts(alice);
        assertEq(key, "1");
        (, key) = v2.accounts(bob);
        assertEq(key, "2");

        vm.startPrank(alice);
        vm.expectRevert(IEncryptionRegistry.MustResetAppointedAgent.selector);
        v2.setOwnPublicKey("3");
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        v2.setPublicKey(alice, "3");
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        v2.setPublicKey(bob, "3");
        vm.stopPrank();
        vm.startPrank(wallet);
        vm.expectRevert(IEncryptionRegistry.MustBeListed.selector);
        v2.setOwnPublicKey("3");
        vm.expectRevert(IEncryptionRegistry.MustBeListed.selector);
        v2.setPublicKey(wallet, "3");
    }

    function test_StoresThePqKeyOfTheVoterOnly() public {
        _switch();
        vm.prank(agent);
        vm.expectEmit(true, true, true, true, address(v2));
        emit PqPublicKeySet(alice, _pqKey(3));
        v2.setPqPublicKey(alice, _pqKey(3));
        assertEq(v2.pqPublicKeyOf(alice), _pqKey(3));
        vm.startPrank(bob);
        v2.setPqPublicKey(bob, _pqKey(4));
        v2.setPqPublicKey(bob, _pqKey(5));
        vm.stopPrank();
        assertEq(v2.pqPublicKeyOf(bob), _pqKey(5), "It can be replaced");
        assertEq(v2.pqPublicKeyOf(alice), _pqKey(3));
        (, bytes32 key) = v2.accounts(alice);
        assertEq(key, "alice", "Both keys are kept");

        vm.prank(alice);
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        v2.setPqPublicKey(alice, _pqKey(6));
        vm.prank(agent);
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        v2.setPqPublicKey(bob, _pqKey(6));
        vm.prank(wallet);
        vm.expectRevert(IEncryptionRegistry.MustBeListed.selector);
        v2.setPqPublicKey(wallet, _pqKey(6));
    }

    function testFuzz_ThePqKeyHasOneLength(uint256 _length) public {
        _switch();
        _length = _length % 4 == 0 ? 1183 + _length % 3 : bound(_length, 0, 3000);
        bytes memory key = new bytes(_length);
        vm.prank(bob);
        if (_length != 1184) vm.expectRevert(IEncryptionRegistryV2.InvalidPqPublicKey.selector);
        v2.setPqPublicKey(bob, key);
    }

    /// @dev Any of the three writes puts a new member on the list, once
    function test_RegistersNewMembersOnce() public {
        _switch();
        address[3] memory added = [address(0x51), address(0x52), address(0x53)];
        for (uint256 i; i < 3; i++) {
            _addSigner(added[i]);
            vm.roll(block.number + 1);
            assertEq(v2.getRegisteredAccounts().length, 5 + i);
            vm.startPrank(added[i]);
            if (i == 0) v2.setOwnPublicKey("1");
            if (i == 1) v2.setPqPublicKey(added[i], _pqKey(7));
            if (i == 2) v2.appointAgent(wallet);
            assertEq(v2.accountList(5 + i), added[i]);
            if (i != 2) v2.setOwnPublicKey("2");
            if (i != 2) v2.setPqPublicKey(added[i], _pqKey(8));
            v2.appointAgent(address(0));
            vm.stopPrank();
            assertEq(v2.getRegisteredAccounts().length, 6 + i);
        }
    }

    function _pqKey(uint256 _seed) internal pure returns (bytes memory key) {
        key = new bytes(1184);
        for (uint256 i; i < 1184; i++) {
            key[i] = bytes1(uint8(i * 7 + _seed));
        }
    }

    // Changes of the members

    /// @dev Anyone can erase what the ones that left had registered
    function test_AMemberThatLeavesLosesItsRecords() public {
        _switch();
        _setAllRecords();
        uint256 open = _create();
        uint256 openEmergency = _createEmergency();
        _addSigner(address(0x5555));
        _removeSigner(alice);
        _assertRecords(alice, agent, "alice", 1);

        _expectErased(alice);
        vm.prank(address(0x1234));
        v2.removeUnused();
        _assertRecords(alice, address(0), 0, 0);
        assertEq(v2.registeredAppointerOf(agent), address(0));
        // The others keep theirs
        _assertRecords(bob, wallet, "bob", 2);
        assertEq(v2.appointerOf(wallet), bob);
        _assertRecords(carol, address(0), bytes32(uint256(uint160(carol))), 0);
        assertEq(v2.getRegisteredAccounts().length, 4);

        // The multisigs let the ones that left vote on the proposals from before. It is still one voter for the seat
        _assertCanApprove(open, openEmergency, agent, false);
        _assertCanApprove(open, openEmergency, alice, true);
        vm.roll(block.number + 1);
        _assertCanApprove(_create(), _createEmergency(), alice, false);

        vm.prank(carol);
        v2.appointAgent(agent);
        assertEq(v2.appointerOf(agent), carol);
    }

    /// @dev Also if nobody has called removeUnused()
    function test_AppointsTheAgentOfAMemberThatLeft() public {
        _switch();
        _setAllRecords();
        _addSigner(address(0x5555));
        vm.prank(carol);
        vm.expectRevert(IEncryptionRegistry.AlreadyAppointed.selector);
        v2.appointAgent(agent);

        _removeSigner(alice);
        vm.roll(block.number + 1);
        vm.startPrank(carol);
        _expectErased(alice);
        vm.expectEmit(true, true, true, true, address(v2));
        emit AgentAppointed(carol, agent);
        v2.appointAgent(agent);
        vm.stopPrank();
        _assertRecords(alice, address(0), 0, 0);
        _assertRecords(carol, agent, 0, 0);
        assertEq(v2.registeredAppointerOf(agent), carol);

        // Alice comes back, and the agent stays with Carol
        _addSigner(alice);
        vm.roll(block.number + 1);
        uint256 id = _create();
        assertTrue(multisig.canApprove(id, alice));
        assertFalse(multisig.canApprove(id, carol));
        vm.prank(agent);
        multisig.approve(id, false);
        assertTrue(multisig.hasApproved(id, carol));
        assertFalse(multisig.hasApproved(id, alice));
    }

    /// @dev The DAO removes and adds signers without telling the registry about the first. The old agent and its keys must not come back
    function test_AMemberThatComesBackStartsAgain() public {
        _switch();
        _setAllRecords();
        _addSigner(address(0x5555));
        _removeSigner(alice);
        vm.roll(block.number + 1);
        _assertRecords(alice, agent, "alice", 1);

        _expectErased(alice);
        _addSigner(alice);
        _assertRecords(alice, address(0), 0, 0);
        _assertRecords(bob, wallet, "bob", 2);
        assertEq(v2.registeredAppointerOf(agent), address(0));
        vm.roll(block.number + 1);
        _assertCanApprove(_create(), _createEmergency(), agent, false);
        _assertCanApprove(_create(), _createEmergency(), alice, true);

        // She can appoint the same one again, and nothing erases it later
        vm.prank(alice);
        v2.appointAgent(agent);
        v2.removeUnused();
        _addSigner(address(0x6666));
        _assertRecords(alice, agent, 0, 0);
        assertEq(v2.appointerOf(agent), alice);
    }

    /// @dev If a proposal removes and adds the same signer, or there are two in a block, the signer has not left. To erase its records, removeUnused() goes in between
    function test_AMemberThatIsAddedInTheSameBlockHasNotLeft() public {
        _switch();
        _setAllRecords();
        _addSigner(address(0x5555));
        _removeSigner(alice);
        _addSigner(alice);
        _assertRecords(alice, agent, "alice", 1);
        assertEq(v2.appointerOf(agent), alice);
        assertEq(v2.getRegisteredAccounts().length, 5);

        _removeSigner(alice);
        v2.removeUnused();
        _addSigner(alice);
        _assertRecords(alice, address(0), 0, 0);
        assertEq(v2.registeredAppointerOf(agent), address(0));
    }

    /// @dev Adding a signer cleans the list, and anyone else can do it too. What a new member has registered since it joined must stay
    function test_ANewMemberKeepsWhatItRegistersInTheSameBlock() public {
        _switch();
        address[4] memory added = [address(0x51), address(0x52), address(0x53), address(0x54)];
        for (uint256 i; i < 4; i++) {
            _addSigner(added[i]);
        }
        // Each kind of write counts
        vm.prank(added[0]);
        v2.appointAgent(wallet);
        vm.startPrank(wallet);
        v2.setPublicKey(added[0], "x25519");
        v2.setPqPublicKey(added[0], _pqKey(1));
        vm.stopPrank();
        vm.prank(added[1]);
        v2.appointAgent(address(0x99));
        vm.prank(added[2]);
        v2.setOwnPublicKey("own");
        vm.prank(added[3]);
        v2.setPqPublicKey(added[3], _pqKey(4));

        for (uint256 i; i < 3; i++) {
            if (i == 0) _addSigner(address(0x55));
            if (i == 1) v2.removeUnused();
            // Nor does it happen later
            if (i == 2) vm.roll(block.number + 1);
            if (i == 2) _addSigner(address(0x56));
            _assertRecords(added[0], wallet, "x25519", 1);
            _assertRecords(added[1], address(0x99), 0, 0);
            _assertRecords(added[2], address(0), "own", 0);
            _assertRecords(added[3], address(0), 0, 4);
            assertEq(v2.registeredAppointerOf(wallet), added[0]);
            assertEq(v2.getRegisteredAccounts().length, 9);
        }
        vm.roll(block.number + 1);
        (uint256 id, uint256 emergencyId) = (_create(), _createEmergency());
        _assertCanApprove(id, emergencyId, wallet, true);
        _assertCanApprove(id, emergencyId, added[0], false);
    }

    /// @dev What it registered before it left does not count as new, whenever that was
    function test_ANewMemberDoesNotKeepWhatItRegisteredBefore() public {
        _switch();
        address frank = address(0x51);
        _addSigner(frank);
        vm.prank(frank);
        v2.appointAgent(wallet);
        _removeSigner(frank);
        vm.roll(block.number + 1);
        _addSigner(frank);
        _assertRecords(frank, address(0), 0, 0);
        assertEq(v2.registeredAppointerOf(wallet), address(0));

        // Nor does it if it has left in the meantime, and someone has called removeUnused()
        vm.prank(frank);
        v2.appointAgent(wallet);
        _removeSigner(frank);
        v2.removeUnused();
        _addSigner(frank);
        _assertRecords(frank, address(0), 0, 0);
        assertEq(v2.registeredAppointerOf(wallet), address(0));
    }

    /// @dev What the documentation tells the DAO to do: the old contract does not know what happened after the rollback
    function test_AfterARollbackANewRegistryIsNeeded() public {
        _switch();
        _addSigner(address(0x5555));
        _setRegistry(address(v1));
        vm.prank(alice);
        v1.appointAgent(address(0));
        vm.roll(block.number + 1);

        _setRegistry(address(v2));
        v2.removeUnused();
        uint256 id = _create();
        assertTrue(multisig.canApprove(id, agent));
        assertFalse(multisig.canApprove(id, alice));
        vm.prank(address(dao));
        vm.expectRevert(IEncryptionRegistryV2.AlreadyImported.selector);
        v2.importAccounts(v1);

        v2 = new EncryptionRegistryV2(signerList);
        _switch();
        assertFalse(multisig.canApprove(id, agent));
        assertTrue(multisig.canApprove(id, alice));
    }

    /// @dev The SignerList accepts zero, which also stands for no agent
    function test_NobodyLosesTheKeysIfTheDaoAddsZero() public {
        _addSigner(address(0));
        _switch();
        _assertRecords(bob, address(0), bytes32(uint256(uint160(bob))), 0);
        vm.prank(bob);
        v2.setPqPublicKey(bob, _pqKey(2));
        vm.roll(block.number + 1);
        v2.removeUnused();
        _assertRecords(bob, address(0), bytes32(uint256(uint160(bob))), 2);
        assertEq(v2.appointerOf(agent), alice);
    }

    /// @dev On the deployed version Alice had no vote, and the council one less than it seemed
    function test_AnAgentThatBecomesAMemberVotesForItself() public {
        _switch();
        _setAllRecords();
        uint256 open = _create();
        uint256 openEmergency = _createEmergency();
        _expectErased(alice);
        _addSigner(agent);
        _assertRecords(alice, address(0), 0, 0);
        _assertRecords(bob, wallet, "bob", 2);
        assertEq(v2.registeredAppointerOf(agent), address(0));
        // Alice is not a recipient until she registers
        assertEq(v2.getRegisteredAccounts().length, 4);
        assertEq(signerList.getEncryptionAgents().length, 4);
        assertEq(v2.accountList(0), erin, "The last one takes her place");

        // On the proposals from before, only the first one is a member
        _assertCanApprove(open, openEmergency, alice, true);
        _assertCanApprove(open, openEmergency, agent, false);
        vm.roll(block.number + 1);
        uint256 id = _create();
        uint256 emergencyId = _createEmergency();
        _assertCanApprove(id, emergencyId, alice, true);
        _assertCanApprove(id, emergencyId, agent, true);
        vm.prank(agent);
        multisig.approve(id, false);
        assertTrue(multisig.hasApproved(id, agent));
        assertFalse(multisig.hasApproved(id, alice));

        // Alice registers without having to do anything before
        vm.startPrank(alice);
        v2.setOwnPublicKey("mine");
        v2.setPqPublicKey(alice, _pqKey(3));
        vm.stopPrank();
        _assertRecords(alice, address(0), "mine", 3);
        assertEq(v2.accountList(4), alice);

        // It does not become her agent again
        _removeSigner(agent);
        v2.removeUnused();
        vm.roll(block.number + 1);
        _assertCanApprove(_create(), _createEmergency(), alice, true);
        _assertCanApprove(_create(), _createEmergency(), agent, false);
    }

    /// @dev Whoever votes first for a seat, it counts once
    function test_ASeatApprovesOnceWhenItsVoterChanges() public {
        _switch();
        uint256 id = _create();
        uint256 emergencyId = _createEmergency();
        vm.startPrank(agent);
        multisig.approve(id, false);
        emergencyMultisig.approve(emergencyId);
        vm.stopPrank();
        _addSigner(agent);
        _assertCanApprove(id, emergencyId, alice, false);
        _assertCanApprove(id, emergencyId, agent, false);
        assertTrue(multisig.hasApproved(id, alice));
        assertTrue(emergencyMultisig.hasApproved(emergencyId, alice));

        // Someone else appoints the agent of a member that left
        _removeSigner(agent);
        vm.prank(bob);
        v2.appointAgent(agent);
        _assertCanApprove(id, emergencyId, agent, true);
        vm.prank(agent);
        multisig.approve(id, false);
        (, uint16 approvals,,,,) = multisig.getProposal(id);
        assertEq(approvals, 2);
        assertTrue(multisig.hasApproved(id, bob));
    }

    /// @dev The approval of the DAO was for a member that is post-quantum too. The seat goes on with the member, and the new one waits for the DAO
    function test_AnAgentBecomesAMemberWhileRequired() public {
        _switch();
        _migrateCouncil();
        _require(30 days);
        _addSigner(agent);
        vm.roll(block.number + 1);
        assertTrue(v2.isPqRequired());
        uint256 id = _create();
        uint256 emergencyId = _createEmergency();
        _assertCanApprove(id, emergencyId, alice, true);
        _assertCanApprove(id, emergencyId, agent, false);

        council.push(agent);
        _require(30 days);
        _assertCanApprove(id, emergencyId, agent, true);
        _assertCanApprove(id, emergencyId, alice, true);
    }

    /// @dev The SignerList only tells the registry in use
    function test_AnAgentBecomesAMemberWhileNotInUse() public {
        _switch();
        _migrateCouncil();
        _setRegistry(address(v1));
        _addSigner(agent);
        _setRegistry(address(v2));
        vm.roll(block.number + 1);
        _assertCanApprove(_create(), _createEmergency(), alice, false);
        assertFalse(v2.isPqSeat(alice));
        assertTrue(v2.isPqSeat(agent));

        v2.removeUnused();
        _assertCanApprove(_create(), _createEmergency(), alice, true);
        assertTrue(v2.isPqSeat(alice));
    }

    /// @dev The web app follows the events. There is one for each thing that is erased, and none for what was not there
    function test_ErasingTellsWhatWasThere() public {
        _switch();
        _addSigner(address(0x51));
        _addSigner(address(0x52));
        vm.startPrank(address(0x51));
        v2.setPqPublicKey(address(0x51), _pqKey(1));
        vm.stopPrank();
        vm.startPrank(address(0x52));
        v2.appointAgent(wallet);
        v2.appointAgent(address(0));
        vm.stopPrank();
        _removeSigner(address(0x51));
        _removeSigner(address(0x52));
        _removeSigner(erin);

        vm.expectEmit(true, true, true, true, address(v2));
        emit PublicKeySet(erin, 0);
        vm.expectEmit(true, true, true, true, address(v2));
        emit PqPublicKeySet(address(0x51), "");
        vm.recordLogs();
        v2.removeUnused();
        assertEq(vm.getRecordedLogs().length, 2);
        assertEq(v2.getRegisteredAccounts().length, 4);
        v2.removeUnused();
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function _expectErased(address _account) internal {
        vm.expectEmit(true, true, true, true, address(v2));
        emit AgentAppointed(_account, address(0));
        vm.expectEmit(true, true, true, true, address(v2));
        emit PublicKeySet(_account, 0);
        vm.expectEmit(true, true, true, true, address(v2));
        emit PqPublicKeySet(_account, "");
    }

    /// @dev Alice and Bob have an agent and all the keys
    function _setAllRecords() internal {
        vm.prank(bob);
        v2.appointAgent(wallet);
        vm.startPrank(wallet);
        v2.setPublicKey(bob, "bob");
        v2.setPqPublicKey(bob, _pqKey(2));
        vm.stopPrank();
        vm.prank(agent);
        v2.setPqPublicKey(alice, _pqKey(1));
        vm.roll(block.number + 1);
    }

    /// @param _pqSeed See _pqKey(). Zero for none
    function _assertRecords(
        address _account,
        address _agent,
        bytes32 _key,
        uint256 _pqSeed
    )
        internal
    {
        (address itsAgent, bytes32 key) = v2.accounts(_account);
        assertEq(itsAgent, _agent);
        assertEq(key, _key);
        assertEq(v2.pqPublicKeyOf(_account), _pqSeed == 0 ? bytes("") : _pqKey(_pqSeed));
    }

    // List of accounts

    function test_AddingSignersCleansTheList() public {
        _switch();
        _addSigner(address(0x5555));
        _removeSigner(erin);
        assertEq(v2.getRegisteredAccounts().length, 5);
        assertEq(
            signerList.getEncryptionAgents().length,
            4,
            "The payloads are not for the ones that left"
        );
        _addSigner(address(0x6666));
        assertEq(v2.getRegisteredAccounts().length, 4);
    }

    /// @dev Anyone can call it, and it only drops the ones that are not listed, with all that they had
    function testFuzz_RemovesTheUnusedAccounts(uint8 _removed, address _anyone) public {
        for (uint256 i; i < 5; i++) {
            _addSigner(address(uint160(0x51 + i)));
        }
        _switch();
        _setAllRecords();
        uint256 left;
        for (uint256 i; i < council.length; i++) {
            if (_removed & (1 << i) == 0) left++;
            else _removeSigner(council[i]);
        }
        vm.prank(_anyone);
        v2.removeUnused();
        address[] memory list = v2.getRegisteredAccounts();
        assertEq(list.length, left);
        for (uint256 i; i < list.length; i++) {
            assertTrue(signerList.isListed(list[i]));
            for (uint256 j; j < i; j++) {
                assertTrue(list[i] != list[j]);
            }
        }
        address[3] memory agents = [agent, wallet, address(0)];
        bytes32[3] memory keys = [bytes32("alice"), "bob", bytes32(uint256(uint160(carol)))];
        for (uint256 i; i < 3; i++) {
            bool gone = _removed & (1 << i) != 0;
            _assertRecords(
                council[i],
                gone ? address(0) : agents[i],
                gone ? bytes32(0) : keys[i],
                gone ? 0 : (i + 1) % 3
            );
            assertEq(v2.registeredAppointerOf(agents[i]), gone || i == 2 ? address(0) : council[i]);
        }
    }

    // What an ECDSA key controls

    function testFuzz_TellsWhichCodeKeepsTheKeyAlive(
        bytes calldata _any,
        address _target
    )
        public
    {
        RegistryHarness h = new RegistryHarness(signerList);
        assertTrue(
            h.isEip7702Delegation(abi.encodePacked(hex"ef0100", _target)), "EIP-7702 keeps it"
        );
        assertFalse(
            h.isEip7702Delegation(abi.encodePacked(hex"ef0101", _target)), "EIP-7851 retires it"
        );
        assertFalse(
            h.isEip7702Delegation(abi.encodePacked(hex"ef0100", _target, hex"00")), "Too long"
        );
        assertFalse(
            h.isEip7702Delegation(abi.encodePacked(hex"ef0100", bytes19(bytes20(_target)))),
            "Too short"
        );
        assertFalse(h.isEip7702Delegation(abi.encodePacked(hex"ee0100", _target)));
        assertFalse(h.isEip7702Delegation(abi.encodePacked(hex"ef0000", _target)));
        assertFalse(h.isEip7702Delegation(""));
        assertEq(h.isEip7702Delegation(_any), _any.length == 23 && bytes3(_any[:3]) == 0xef0100);
    }

    function test_TellsWhatEcdsaControls() public {
        assertTrue(v2.isEcdsaControlled(wallet), "No code");
        vm.etch(wallet, abi.encodePacked(hex"ef0100", address(v1)));
        assertTrue(v2.isEcdsaControlled(wallet), "An EIP-7702 delegation keeps the key");
        vm.etch(wallet, new bytes(23));
        assertFalse(v2.isEcdsaControlled(wallet), "Other code of the same length");
        _migrate(wallet);
        assertFalse(v2.isEcdsaControlled(wallet));
        for (uint256 i; i < uint256(WalletMock.Answer.NOT_AN_ARRAY); i++) {
            assertFalse(
                v2.isEcdsaControlled(address(new WalletMock(WalletMock.Answer(i)))),
                "A wallet of another kind"
            );
        }
        assertTrue(
            v2.isEcdsaControlled(address(new WalletMock(WalletMock.Answer.NOT_AN_ARRAY))),
            "Has a threshold"
        );
        assertFalse(v2.isEcdsaControlled(address(dao)));
    }

    /// @dev What says that it is a Safe, and does not return an array, is not trusted
    function test_DoesNotTrustASafeThatAnswersBadly() public {
        uint256 pq = uint160(address(emptyWallet));
        assertFalse(
            v2.isEcdsaControlled(address(new BadSafeMock(abi.encode(32, 1, pq)))), "A good answer"
        );
        assertTrue(
            v2.isEcdsaControlled(address(new RevertingSafeMock(abi.encode(32, 1, pq)))),
            "The call fails"
        );
        assertFalse(
            v2.isEcdsaControlled(address(new BadSafeMock(abi.encode(32, 0)))),
            "No owners, nobody controls it"
        );
        assertTrue(v2.isEcdsaControlled(address(new BadSafeMock(""))));
        assertTrue(v2.isEcdsaControlled(address(new BadSafeMock(abi.encode(32)))));
        assertTrue(
            v2.isEcdsaControlled(
                address(new BadSafeMock(abi.encodePacked(uint256(32), uint256(0), uint8(1))))
            )
        );
        assertTrue(
            v2.isEcdsaControlled(address(new BadSafeMock(abi.encode(64, 1, pq)))), "Another offset"
        );
        assertTrue(
            v2.isEcdsaControlled(address(new BadSafeMock(abi.encode(32, 2, pq)))), "Too long"
        );
        assertTrue(
            v2.isEcdsaControlled(address(new BadSafeMock(abi.encode(32, 0, pq)))), "Too short"
        );
        assertTrue(
            v2.isEcdsaControlled(address(new BadSafeMock(abi.encode(32, type(uint256).max, pq))))
        );
    }

    /// @dev Neither of the two calls can use up more than its part of the gas
    function test_LimitsTheGasOfTheAccounts() public {
        address burner = address(new WalletMock(WalletMock.Answer.ALL_GAS));
        uint256 before = gasleft();
        assertFalse(v2.isEcdsaControlled(burner));
        assertLt(before - gasleft(), 350_000);

        burner = address(new BurningSafeMock());
        before = gasleft();
        assertTrue(v2.isEcdsaControlled(burner));
        assertLt(before - gasleft(), 350_000);
    }

    function test_CountsTheOwnersOfASafe() public {
        address[] memory o = new address[](3);
        (o[0], o[1], o[2]) = (address(0x111), address(0x112), address(0x113));
        address safe = address(new SafeMock(o, 2));
        assertTrue(v2.isEcdsaControlled(safe));
        _migrate(o[0]);
        assertTrue(v2.isEcdsaControlled(safe), "2 owners are still enough");
        _migrate(o[1]);
        assertFalse(v2.isEcdsaControlled(safe), "1 owner is not");

        // The Safe is an owner of another one, as on the live council
        address[] memory p = new address[](2);
        (p[0], p[1]) = (safe, address(0x114));
        address parent = address(new SafeMock(p, 2));
        assertFalse(v2.isEcdsaControlled(parent));
        assertTrue(v2.isEcdsaControlled(address(new SafeMock(p, 1))));

        // Two levels are followed. Beyond that it does not trust
        assertTrue(v2.isEcdsaControlled(address(new SafeMock(_one(parent), 1))));
        assertTrue(v2.isOwnerEcdsaControlled(safe, 0));
        assertFalse(
            v2.isOwnerEcdsaControlled(wallet.code.length == 0 ? address(emptyWallet) : wallet, 0)
        );
    }

    /// @dev A module acts for the Safe without its owners. Whoever controls it, the seat waits until the member disables it or uses another account
    function test_ASafeWithModulesIsNotReady() public {
        SafeMock safe = new SafeMock(_one(address(emptyWallet)), 1);
        assertFalse(v2.isEcdsaControlled(address(safe)));
        address[2] memory modules = [address(0x111), address(emptyWallet)];
        for (uint256 i; i < 2; i++) {
            safe.setModules(_one(modules[i]));
            assertTrue(v2.isEcdsaControlled(address(safe)));
        }
        address[] memory both = new address[](2);
        (both[0], both[1]) = (modules[0], modules[1]);
        safe.setModules(both);
        assertTrue(v2.isEcdsaControlled(address(safe)));
        // Also if the Safe is an owner of another one
        address parent = address(new SafeMock(_one(address(safe)), 1));
        assertTrue(v2.isEcdsaControlled(parent));
        safe.setModules(new address[](0));
        assertFalse(v2.isEcdsaControlled(address(safe)));
        assertFalse(v2.isEcdsaControlled(parent));

        // As a member and as an agent, with the approval of the DAO
        _switch();
        _migrateCouncil();
        vm.prank(bob);
        v2.appointAgent(address(safe));
        safe.setModules(_one(modules[1]));
        assertFalse(v2.isPqSeat(bob));
        _require(30 days);
        assertFalse(v2.canVote(bob));
        assertTrue(v2.canVote(carol));
        vm.prank(carol);
        vm.expectRevert(
            abi.encodeWithSelector(IEncryptionRegistryV2.MustBePostQuantum.selector, parent)
        );
        v2.appointAgent(parent);
        safe.setModules(new address[](0));
        _require(30 days);
        assertTrue(v2.canVote(bob));
        vm.prank(carol);
        v2.appointAgent(parent);
        assertTrue(v2.canVote(carol));
    }

    /// @dev Only the exact answer of a Safe without modules is accepted
    function test_DoesNotTrustASafeThatHidesItsModules() public {
        bytes memory empty = abi.encode(64, 1, 0);
        assertFalse(_controlledWithModules(empty, false), "The answer of a Safe without modules");
        assertTrue(_controlledWithModules(empty, true), "The call fails");
        assertTrue(_controlledWithModules("", false));
        assertTrue(_controlledWithModules("", true));
        assertTrue(_controlledWithModules(abi.encode(64, 0, 0), false), "Not the end of the list");
        assertTrue(_controlledWithModules(abi.encode(64, 0x111, 0), false), "There are more");
        assertTrue(_controlledWithModules(abi.encode(64, 1, 1, 0x111), false), "One module");
        assertTrue(_controlledWithModules(abi.encode(32, 1, 0), false), "Another offset");
        assertTrue(_controlledWithModules(abi.encode(64, 1), false), "Too short");
        assertTrue(_controlledWithModules(abi.encode(64, 1, 0, 0), false), "Too long");
    }

    function _controlledWithModules(
        bytes memory _answer,
        bool _fails
    )
        internal
        returns (bool)
    {
        return v2.isEcdsaControlled(
            address(new BadModulesSafeMock(_one(address(emptyWallet)), _answer, _fails))
        );
    }

    /// @dev Compares with a model of the rule: a Safe of ECDSA accounts, migrated accounts and Safes
    function testFuzz_CountsTheOwnersOfAnySafe(
        uint256 _seed,
        uint8 _length,
        uint8 _threshold
    )
        public
    {
        uint256 n = bound(_length, 1, 12);
        uint256 threshold = bound(_threshold, 1, n);
        address[] memory owners = new address[](n);
        uint256 ecdsa;
        for (uint256 i; i < n; i++) {
            uint256 kind = (_seed >> (i * 2)) % 4;
            owners[i] = address(uint160(0x7000 + i));
            if (kind == 0) {
                ecdsa++;
            } else if (kind == 1) {
                _migrate(owners[i]);
            } else {
                // 1 of 2 or 2 of 2, with one ECDSA key
                address[] memory p = new address[](2);
                (p[0], p[1]) = (address(uint160(0x8000 + i)), address(emptyWallet));
                owners[i] = address(new SafeMock(p, kind - 1));
                if (kind == 2) ecdsa++;
            }
        }
        assertEq(v2.isEcdsaControlled(address(new SafeMock(owners, threshold))), ecdsa >= threshold);
    }

    function test_ASafeWithTooManyOwnersIsNotReady() public {
        for (uint256 n = 20; n <= 200; n += 90) {
            address[] memory o = new address[](n);
            for (uint256 i; i < n; i++) {
                o[i] = address(uint160(0x7000 + i));
                _migrate(o[i]);
            }
            address safe = address(new SafeMock(o, 1));
            vmState.cool(safe);
            // It does not matter how it fails: nobody can hide ECDSA owners behind the length of the list
            assertEq(v2.isEcdsaControlled(safe), n > 110);
        }
    }

    function test_IsPqSeat() public {
        _switch();
        assertFalse(v2.isPqSeat(bob));
        _migrate(bob);
        assertTrue(v2.isPqSeat(bob));
        // Both the member and the agent
        assertFalse(v2.isPqSeat(alice));
        _migrate(alice);
        assertFalse(v2.isPqSeat(alice));
        _migrate(agent);
        assertTrue(v2.isPqSeat(alice));
        vm.etch(alice, "");
        assertFalse(v2.isPqSeat(alice));
        _migrate(alice);
        // An agent that becomes a member only votes for itself, and Alice votes herself
        _addSigner(agent);
        assertTrue(v2.isPqSeat(alice));
        assertTrue(v2.isPqSeat(agent));
        vm.etch(agent, "");
        assertTrue(v2.isPqSeat(alice));
        assertFalse(v2.isPqSeat(agent));
    }

    // Requirement

    function test_OnlyPqSeatsVoteWhileRequired() public {
        _switch();
        uint256 open = _create();
        uint256 openEmergency = _createEmergency();
        _migrateCouncil();
        _require(30 days);
        for (uint256 i; i < council.length; i++) {
            _assertCanApprove(open, openEmergency, voters[i], true);
        }
        _assertCanApprove(open, openEmergency, alice, false);

        // An agent must have retired its key before it is appointed
        vm.startPrank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(IEncryptionRegistryV2.MustBePostQuantum.selector, wallet)
        );
        v2.appointAgent(wallet);
        vm.etch(wallet, abi.encodePacked(hex"ef0100", address(v1)));
        vm.expectRevert(
            abi.encodeWithSelector(IEncryptionRegistryV2.MustBePostQuantum.selector, wallet)
        );
        v2.appointAgent(wallet);
        address safe = address(new SafeMock(_one(address(0x111)), 1));
        vm.expectRevert(
            abi.encodeWithSelector(IEncryptionRegistryV2.MustBePostQuantum.selector, safe)
        );
        v2.appointAgent(safe);
        _migrate(wallet);
        v2.appointAgent(wallet);
        vm.stopPrank();
        _assertCanApprove(open, openEmergency, wallet, true);

        // A seat stops when its voter is not post-quantum, on open proposals too
        vm.etch(wallet, "");
        _assertCanApprove(open, openEmergency, wallet, false);
        _assertCanApprove(open, openEmergency, bob, false);
        assertEq(v2.appointerOf(wallet), address(0));
        assertEq(v2.registeredAppointerOf(wallet), bob);
        vm.startPrank(wallet);
        vm.expectRevert(
            abi.encodeWithSelector(Multisig.ApprovalCastForbidden.selector, open, wallet)
        );
        multisig.approve(open, false);
        vm.expectRevert(
            abi.encodeWithSelector(
                EmergencyMultisig.ApprovalCastForbidden.selector, openEmergency, wallet
            )
        );
        emergencyMultisig.approve(openEmergency);
        vm.expectRevert(abi.encodeWithSelector(Multisig.ProposalCreationForbidden.selector, wallet));
        multisig.createProposal("", new IDAO.Action[](0), optimisticPlugin, true);
        vm.stopPrank();
        _migrate(wallet);
        _assertCanApprove(open, openEmergency, wallet, true);

        // Or when its member is not, whatever the voter is
        vm.etch(alice, "");
        _assertCanApprove(open, openEmergency, agent, false);
        _migrate(alice);
        _assertCanApprove(open, openEmergency, agent, true);

        // Or when the member votes itself
        vm.etch(carol, "");
        _assertCanApprove(open, openEmergency, carol, false);
        assertEq(v2.getAppointedAgent(carol), address(0));
        // The payloads are encrypted for all the seats, with the key of each member. This view names the member instead of its agent meanwhile
        assertEq(signerList.getEncryptionAgents().length, 5);
    }

    /// @dev Members without a migrated account keep the emergency payloads readable for all: they can still set keys
    function test_KeysCanBeSetWhileRequired() public {
        _switch();
        _migrateCouncil();
        _require(30 days);
        vm.etch(carol, "");
        vm.prank(carol);
        v2.setPqPublicKey(carol, _pqKey(9));
        vm.prank(alice);
        v2.appointAgent(address(0));
        assertTrue(v2.canVote(alice), "Removing an agent is always possible");
    }

    function test_TheRequirementExpires() public {
        _switch();
        _migrateCouncil();
        vm.etch(erin, "");
        uint256 end = block.timestamp + 30 days;
        _require(30 days);
        assertEq(v2.pqRequiredUntil(), end);
        assertFalse(v2.canVote(erin));
        vm.warp(end - 1);
        assertTrue(v2.isPqRequired());
        assertFalse(v2.canVote(erin));
        vm.warp(end);
        assertFalse(v2.isPqRequired());
        assertTrue(v2.canVote(erin));
        vm.prank(erin);
        v2.appointAgent(wallet);
    }

    function test_TheDaoEndsTheRequirement() public {
        _switch();
        _migrateCouncil();
        vm.etch(erin, "");
        uint256 id = _create();
        _require(365 days);
        assertFalse(multisig.canApprove(id, erin));
        vm.expectEmit(true, true, true, true, address(v2));
        emit PqRequired(0);
        _endRequirement();
        assertTrue(multisig.canApprove(id, erin));

        // The members are ignored when the date is zero
        _require(365 days);
        vm.prank(address(dao));
        v2.requirePqUntil(0, council);
        assertFalse(v2.isPqRequired());

        // Also after going back to the first version. Otherwise it would be in force again on the return
        _require(365 days);
        _setRegistry(address(v1));
        _endRequirement();
        _setRegistry(address(v2));
        assertTrue(multisig.canApprove(id, erin));
    }

    /// @dev Each time that the DAO sets or ends it, also with the same date and list, and not when it fails
    function test_CountsTheRounds() public {
        _switch();
        _migrateCouncil();
        assertEq(v2.pqRound(), 0);
        _require(30 days);
        assertEq(v2.pqRound(), 1);
        _require(30 days);
        assertEq(v2.pqRound(), 2);
        _endRequirement();
        assertEq(v2.pqRound(), 3);
        _endRequirement();
        assertEq(v2.pqRound(), 4);
        vm.expectRevert(IEncryptionRegistryV2.OnlyDao.selector);
        v2.requirePqUntil(0, new address[](0));
        _expectRequireRevert(
            0, abi.encodeWithSelector(IEncryptionRegistryV2.InvalidRequirementPeriod.selector)
        );
        assertEq(v2.pqRound(), 4);
        _require(30 days);
        vm.warp(block.timestamp + 31 days);
        assertEq(v2.pqRound(), 5, "The end of the period changes nothing");
    }

    function test_EmitsTheApprovedSeats() public {
        _switch();
        _migrateCouncil();
        vm.etch(bob, "");
        uint64 until = uint64(block.timestamp + 30 days);
        vm.expectEmit(true, true, true, true, address(v2));
        emit PqRequired(until);
        address[4] memory ready = [alice, carol, david, erin];
        for (uint256 i; i < 4; i++) {
            vm.expectEmit(true, true, true, true, address(v2));
            emit PqSeatApproved(ready[i], until);
        }
        vm.recordLogs();
        _require(30 days);
        assertEq(vm.getRecordedLogs().length, 5);
        assertFalse(v2.canVote(bob));
    }

    function test_RevertWhen_TheRequirementIsNotValid() public {
        vm.expectRevert(IEncryptionRegistryV2.OnlyDao.selector);
        v2.requirePqUntil(0, council);

        _switch();
        // 4 seats are needed (minSignerListLength). The ones that are not ready, not listed or repeated do not count
        _expectNotEnough(0);
        _migrateCouncil();
        vm.etch(david, "");
        vm.etch(erin, "");
        _expectNotEnough(3);
        council.push(alice);
        council.push(bob);
        _expectNotEnough(3);
        council.push(agent);
        council.push(address(emptyWallet));
        council.push(address(0));
        _expectNotEnough(3);
        _migrate(david);
        assertEq(v2.pqRequiredUntil(), 0);

        bytes memory period =
            abi.encodeWithSelector(IEncryptionRegistryV2.InvalidRequirementPeriod.selector);
        _expectRequireRevert(0, period);
        _expectRequireRevert(365 days + 1, period);
        vm.warp(100 days);
        vm.prank(address(dao));
        vm.expectRevert(period);
        v2.requirePqUntil(1 days, council);
        _require(1);
        _require(365 days);
        assertTrue(v2.isPqRequired());
    }

    function _expectNotEnough(uint256 _ready) internal {
        _expectRequireRevert(
            1, abi.encodeWithSelector(IEncryptionRegistryV2.NotEnoughPqSeats.selector, 4, _ready)
        );
    }

    function _expectRequireRevert(uint256 _period, bytes memory _error) internal {
        vm.prank(address(dao));
        vm.expectRevert(_error);
        v2.requirePqUntil(uint64(block.timestamp + _period), council);
    }

    /// @dev Compares with a model: any list of names, with repeated ones, strangers and members in any state
    function testFuzz_ApprovesTheSeatsThatAreReady(
        uint256 _names,
        uint8 _migrated,
        uint8 _length
    )
        public
    {
        _switch();
        _migrate(agent);
        address[8] memory who =
            [alice, bob, carol, david, erin, agent, address(emptyWallet), address(0)];
        for (uint256 i; i < 5; i++) {
            // Most of the time
            if (_migrated & (1 << i) != 0 || i < 3) _migrate(who[i]);
        }
        address[] memory list = new address[](bound(_length, 0, 16));
        bool[8] memory named;
        for (uint256 i; i < list.length; i++) {
            uint256 index = (_names >> (i * 8)) % 8;
            list[i] = who[index];
            named[index] = true;
        }
        uint256 ready;
        for (uint256 i; i < 5; i++) {
            if (named[i] && who[i].code.length != 0) ready++;
        }

        vm.prank(address(dao));
        if (ready < 4) {
            vm.expectRevert(
                abi.encodeWithSelector(IEncryptionRegistryV2.NotEnoughPqSeats.selector, 4, ready)
            );
        }
        v2.requirePqUntil(uint64(block.timestamp + 1), list);
        assertEq(v2.isPqRequired(), ready >= 4);
        for (uint256 i; i < 5; i++) {
            assertEq(v2.canVote(who[i]), ready < 4 || (named[i] && who[i].code.length != 0));
        }
    }

    /// @dev Each list replaces the previous one
    function test_RenewingWithAnotherListDropsTheOthers() public {
        _switch();
        _migrateCouncil();
        _require(30 days);
        assertTrue(v2.canVote(alice));
        address[] memory list = new address[](4);
        (list[0], list[1], list[2], list[3]) = (erin, david, carol, bob);
        _requireFor(60 days, list);
        assertFalse(v2.canVote(alice));
        assertTrue(v2.canVote(bob));
        _endRequirement();
        assertTrue(v2.canVote(alice));
        list[3] = alice;
        _requireFor(60 days, list);
        assertTrue(v2.canVote(alice));
        assertFalse(v2.canVote(bob));
    }

    /// @dev Whoever breaks the ECDSA key of an account can set its post-quantum key too. Only the DAO can accept it then.
    function test_ASeatThatIsTakenOverDoesNotVote() public {
        _switch();
        _migrateCouncil();
        vm.etch(erin, "");
        uint256 id = _create();
        uint256 emergencyId = _createEmergency();
        _require(30 days);
        _migrate(erin); // not by Erin
        assertTrue(v2.isPqSeat(erin));
        _assertCanApprove(id, emergencyId, erin, false);
        address other = address(new WalletMock(WalletMock.Answer.NOTHING));
        vm.prank(erin);
        v2.appointAgent(other);
        _assertCanApprove(id, emergencyId, other, false);
        vm.prank(erin);
        v2.appointAgent(address(0));

        _require(30 days);
        _assertCanApprove(id, emergencyId, erin, true);
    }

    // Replacing members while required

    /// @dev With 5 members that are all post-quantum, too few could vote for up to a year if the requirement went on
    function test_ReplacingMembersDoesNotLockTheCouncil() public {
        _switch();
        _migrateCouncil();
        for (uint256 n = 1; n <= 5; n++) {
            uint256 snap = vmState.snapshotState();
            // Renewed once. The seats of the first time must not count again
            _require(180 days);
            _require(365 days);
            address[] memory now_ = _replaceFirst(n);

            uint256 able;
            for (uint256 i; i < 5; i++) {
                if (v2.canVote(now_[i])) able++;
            }
            // One less is still enough for both paths. The requirement stays, and the new member waits for the DAO
            assertEq(v2.isPqRequired(), n == 1);
            assertEq(able, n == 1 ? 4 : 5);

            // With the new list in the same proposal, the requirement goes on
            _requireFor(365 days, now_);
            assertTrue(v2.isPqRequired());
            for (uint256 i; i < 5; i++) {
                assertTrue(v2.canVote(now_[i]));
            }
            vmState.revertToState(snap);
        }
    }

    /// @dev Raising the minimum has the same effect as removing members
    function test_ASuspendedRequirementComesBack() public {
        _addSigner(address(0x55));
        _switch();
        _migrateCouncil();
        _require(30 days);
        vm.startPrank(address(dao));
        signerList.updateSettings(SignerList.Settings(EncryptionRegistry(address(v2)), 6));
        assertFalse(v2.isPqRequired());
        assertTrue(v2.canVote(address(0x55)));
        signerList.updateSettings(SignerList.Settings(EncryptionRegistry(address(v2)), 5));
        assertTrue(v2.isPqRequired());
        assertFalse(v2.canVote(address(0x55)));
    }

    /// @dev Otherwise a seat that the DAO approved would vote with an agent that nobody checked when the requirement resumes
    function test_AgentsAreCheckedWhileTheRequirementIsSuspended() public {
        _addSigner(address(0x55));
        _switch();
        _migrateCouncil();
        _require(30 days);
        vm.prank(address(dao));
        signerList.updateSettings(SignerList.Settings(EncryptionRegistry(address(v2)), 6));
        assertFalse(v2.isPqRequired());

        address safe = address(new SafeMock(_one(address(0x111)), 1));
        vm.startPrank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(IEncryptionRegistryV2.MustBePostQuantum.selector, wallet)
        );
        v2.appointAgent(wallet);
        vm.expectRevert(
            abi.encodeWithSelector(IEncryptionRegistryV2.MustBePostQuantum.selector, safe)
        );
        v2.appointAgent(safe);
        _migrate(wallet);
        v2.appointAgent(wallet);
        vm.stopPrank();
        // Removing an agent is always possible, and a member that is not approved votes meanwhile
        vm.prank(alice);
        v2.appointAgent(address(0));
        assertTrue(v2.canVote(address(0x55)));

        vm.prank(address(dao));
        signerList.updateSettings(SignerList.Settings(EncryptionRegistry(address(v2)), 4));
        assertTrue(v2.isPqRequired());
        uint256 id = _create(alice, new IDAO.Action[](0));
        assertTrue(multisig.canApprove(id, wallet));
        assertTrue(multisig.canApprove(id, alice));

        // The agent of a member that left is free, and it must be post-quantum too
        _addSigner(address(0x56));
        _removeSigner(bob);
        vm.etch(wallet, "");
        vm.prank(carol);
        vm.expectRevert(
            abi.encodeWithSelector(IEncryptionRegistryV2.MustBePostQuantum.selector, wallet)
        );
        v2.appointAgent(wallet);
        _addSigner(bob);

        // Not after the date
        vm.warp(v2.pqRequiredUntil());
        vm.prank(bob);
        v2.appointAgent(safe);
    }

    function _replaceFirst(uint256 _n) internal returns (address[] memory now_) {
        address[] memory added = new address[](_n);
        address[] memory removed = new address[](_n);
        now_ = council;
        for (uint256 i; i < _n; i++) {
            (added[i], removed[i]) = (address(uint160(0x51 + i)), council[i]);
            now_[i] = added[i];
            _migrate(added[i]);
        }
        vm.startPrank(address(dao));
        signerList.addSigners(added);
        signerList.removeSigners(removed);
        vm.stopPrank();
    }

    // Hostile accounts

    /// @dev Whoever executes the proposal chooses its gas. All the seats that are ready are approved, or it fails.
    function testFuzz_LittleGasDoesNotLeaveASeatOut(uint256 _gas) public {
        // The more owners, the more gas values at which the check of this seat fails and the rest of the call goes on
        address[] memory o = new address[](20);
        for (uint256 i; i < o.length; i++) {
            o[i] = address(uint160(0x7000 + i));
        }
        address safe = address(new SafeMock(o, 20));
        council.push(safe);
        voters.push(safe);
        _addSigner(safe);
        _switch();
        bytes memory code = safe.code;
        _migrateCouncil();
        vm.etch(safe, code);
        _migrate(o[0]);
        bytes memory call =
            abi.encodeCall(v2.requirePqUntil, (uint64(block.timestamp + 30 days), council));
        _gas = _gas % 2 == 0 ? bound(_gas, 100_000, 1_500_000) : bound(_gas, 1_500_000, 6_000_000);
        vmState.cool(safe);
        vm.prank(address(dao));
        (bool ok,) = address(v2).call{ gas: _gas }(call);
        if (ok) assertTrue(v2.canVote(safe));
        else assertEq(v2.pqRequiredUntil(), 0);
    }

    function test_RevertWhen_ThereIsTooLittleGas() public {
        _switch();
        _migrateCouncil();
        bytes memory call =
            abi.encodeCall(v2.requirePqUntil, (uint64(block.timestamp + 30 days), council));
        vm.prank(address(dao));
        (bool ok, bytes memory reason) = address(v2).call{ gas: 2_900_000 }(call);
        assertFalse(ok);
        assertEq(bytes4(reason), IEncryptionRegistryV2.NotEnoughGas.selector);
    }

    /// @dev Whatever gas the caller sends, a Safe of ECDSA owners does not pass for another kind of wallet
    function testFuzz_LittleGasDoesNotHideASafe(uint256 _gas) public {
        _switch();
        _migrateCouncil();
        _require(30 days);
        address safe = address(new SafeMock(_one(address(0x111)), 1));
        vmState.cool(safe);
        vm.prank(bob);
        (bool ok,) = address(v2)
        .call{ gas: bound(_gas, 30_000, 700_000) }(abi.encodeCall(v2.appointAgent, (safe)));
        assertFalse(ok);
        assertEq(v2.registeredAppointerOf(safe), address(0));
    }

    /// @dev Looks like a Safe with many owners, and each of them uses up the gas that it gets
    function _bomb() internal returns (address) {
        address[] memory o = new address[](90);
        address burner = address(new WalletMock(WalletMock.Answer.ALL_GAS));
        for (uint256 i; i < o.length; i++) {
            o[i] = burner;
        }
        return address(new SafeMock(o, 90));
    }

    function test_AMemberCannotStopTheProposal() public {
        _switch();
        _migrateCouncil();
        address bomb = _bomb();
        vm.prank(alice);
        v2.appointAgent(bomb);
        vm.prank(address(dao));
        v2.requirePqUntil{ gas: 10_000_000 }(uint64(block.timestamp + 30 days), council);
        assertFalse(v2.canVote(alice));
        for (uint256 i = 1; i < 5; i++) {
            assertTrue(v2.canVote(council[i]));
        }
    }

    /// @dev The key of one owner is broken, and turned into a contract that uses up the gas. The other owners are enough
    function test_AnOwnerCannotStopTheSeatOfItsSafe() public {
        _switch();
        _migrateCouncil();
        address bomb = _bomb();
        assertTrue(
            v2.isEcdsaControlled(address(new SafeMock(_one(bomb), 1))),
            "It counts as an owner with an ECDSA key"
        );
        for (uint256 j; j < 2; j++) {
            address[] memory o = new address[](5);
            for (uint256 i; i < 4; i++) {
                o[i] = address(emptyWallet);
            }
            o[4] = bomb;
            address safe = address(new SafeMock(o, 3 + j));
            vm.prank(council[j + 1]);
            v2.appointAgent(safe);
        }
        vm.prank(address(dao));
        v2.requirePqUntil{ gas: 10_000_000 }(uint64(block.timestamp + 30 days), council);
        for (uint256 i; i < council.length; i++) {
            assertTrue(v2.canVote(council[i]));
        }
    }

    function test_AVoteDoesNotCallTheAgent() public {
        _switch();
        _migrateCouncil();
        address a = address(new WalletMock(WalletMock.Answer.ALL_GAS));
        vm.prank(bob);
        v2.appointAgent(a);
        _require(30 days);
        uint256 id = _create();
        vm.prank(a);
        uint256 before = gasleft();
        multisig.approve(id, false);
        assertLt(before - gasleft(), 200_000);
        assertEq(signerList.getEncryptionAgents().length, 5);
    }

    /// @dev If the registry asked the agent whether it is a Safe on each vote, it could answer in a different way each time and vote for several members
    function test_AnAgentWithTwoFacesVotesOnce() public {
        _switch();
        _migrateCouncil();
        TwoFacedAgent evil = new TwoFacedAgent();
        vm.prank(alice);
        v2.appointAgent(address(evil));
        _require(30 days);
        uint256 id = _create();
        uint256 emergencyId = _createEmergency();
        assertEq(evil.vote(address(multisig), id, 4, false), 1);
        assertEq(evil.vote(address(emergencyMultisig), emergencyId, 4, true), 1);
        (, uint16 approvals,,,,) = multisig.getProposal(id);
        assertEq(approvals, 1);
        assertTrue(multisig.hasApproved(id, alice));
        assertTrue(emergencyMultisig.hasApproved(emergencyId, alice));
        for (uint256 i = 1; i < council.length; i++) {
            assertFalse(multisig.hasApproved(id, council[i]));
            assertFalse(emergencyMultisig.hasApproved(emergencyId, council[i]));
        }
    }

    /// @dev Known limit: the requirement decides who can approve from then on. What ECDSA keys approved before still counts, so the DAO has to look at the open proposals first
    function test_ApprovalsFromBeforeTheRequirementStillCount() public {
        _switch();
        IDAO.Action[] memory none = new IDAO.Action[](0);
        uint256 id = _create();
        uint256 emergencyId = _approveEmergency(none);
        for (uint256 i; i < 3; i++) {
            vm.prank(voters[i]);
            multisig.approve(id, false);
        }
        for (uint256 i = 1; i < council.length; i++) {
            _migrate(council[i]);
        }
        address[] memory named = council;
        _requireFor(30 days, named);
        assertFalse(v2.canVote(alice), "ECDSA controls her seat");
        assertTrue(multisig.canExecute(id));
        multisig.execute(id);
        emergencyMultisig.execute(emergencyId, "ipfs://", none);
    }

    /// @dev Known limit: the DAO approves an address for the whole period. Adding the member back does not need another approval
    function test_TheApprovalOfASeatSurvivesItsRemoval() public {
        _switch();
        _migrateCouncil();
        _require(30 days);
        _removeSigner(bob);
        vm.roll(block.number + 1);
        _addSigner(bob);
        assertTrue(v2.canVote(bob));
        // Until the DAO names the seats again
        address[] memory others = new address[](4);
        (others[0], others[1], others[2], others[3]) = (alice, carol, david, erin);
        _requireFor(30 days, others);
        assertFalse(v2.canVote(bob));
        // Its ECDSA key still counts against it
        _require(30 days);
        _removeSigner(bob);
        vm.roll(block.number + 1);
        vm.etch(bob, "");
        _addSigner(bob);
        assertFalse(v2.canVote(bob));
    }

    /// @dev Known limit: the approval of the DAO is not repeated. PqaiUpgradeScript.check() warns about it
    function test_AnApprovedSafeThatGoesBackToEcdsaVotesUntilTheDaoActs() public {
        _switch();
        _migrateCouncil();
        SafeMock safe = new SafeMock(_one(address(emptyWallet)), 1);
        vm.prank(bob);
        v2.appointAgent(address(safe));
        _require(30 days);
        safe.setOwner(0, address(0x111));
        assertFalse(v2.isPqSeat(bob));
        assertTrue(v2.canVote(bob));
        _require(30 days);
        assertFalse(v2.canVote(bob));
    }

    // Whole proposals

    /// @dev Proposals on both paths, before the requirement, with it and after it, with the exact number of approvals
    function test_ProposalsPassWithPqSeats() public {
        _switch();
        vm.roll(block.number + 1);
        IDAO.Action[] memory actions = new IDAO.Action[](1);
        for (uint256 i; i < 3; i++) {
            if (i == 1) {
                _migrateCouncil();
                actions[0].to = address(v2);
                actions[0].data =
                    abi.encodeCall(v2.requirePqUntil, (uint64(block.timestamp + 30 days), council));
                _passEmergency(actions);
                assertTrue(v2.isPqRequired());
            }
            actions[0].to = address(dao);
            actions[0].data = abi.encodeCall(dao.grant, (address(1), address(2), bytes32(2 * i)));
            _passEmergency(actions);
            assertTrue(dao.hasPermission(address(1), address(2), bytes32(2 * i), ""));
            actions[0].data =
                abi.encodeCall(dao.grant, (address(1), address(2), bytes32(2 * i + 1)));
            _passStandard(actions);
            assertTrue(dao.hasPermission(address(1), address(2), bytes32(2 * i + 1), ""));
            if (i == 1) {
                vm.warp(v2.pqRequiredUntil());
                vm.etch(bob, "");
                vm.etch(agent, "");
            }
        }
    }

    /// @dev The same four ECDSA keys pass an emergency proposal before the requirement, and not while it lasts. On the chain a retired key does not come back, and the registry does not rely on it: it looks at the code on each vote
    function test_EcdsaKeysPassAProposalOnlyWithoutTheRequirement() public {
        _switch();
        vm.roll(block.number + 1);
        IDAO.Action[] memory actions = new IDAO.Action[](0);
        uint256 id = _createEmergency(erin, actions);
        for (uint256 i; i < 4; i++) {
            assertTrue(v2.isEcdsaControlled(voters[i]));
            vm.prank(voters[i]);
            emergencyMultisig.approve(id);
        }
        emergencyMultisig.execute(id, "ipfs://", actions);

        _migrateCouncil();
        _require(30 days);
        id = _createEmergency(erin, actions);
        for (uint256 i; i < 4; i++) {
            vm.etch(voters[i], "");
            vm.prank(voters[i]);
            vm.expectRevert(
                abi.encodeWithSelector(
                    EmergencyMultisig.ApprovalCastForbidden.selector, id, voters[i]
                )
            );
            emergencyMultisig.approve(id);
        }
        vm.expectRevert(
            abi.encodeWithSelector(EmergencyMultisig.ProposalExecutionForbidden.selector, id)
        );
        emergencyMultisig.execute(id, "ipfs://", actions);
    }
}
