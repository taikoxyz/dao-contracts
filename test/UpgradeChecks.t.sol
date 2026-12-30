// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EmergencyMultisig } from "../src/EmergencyMultisig.sol";
import { EncryptionRegistry } from "../src/EncryptionRegistry.sol";
import { EncryptionRegistryV2 } from "../src/EncryptionRegistryV2.sol";
import { Multisig } from "../src/Multisig.sol";
import { SignerList } from "../src/SignerList.sol";
import { UpgradeChecks } from "../src/UpgradeChecks.sol";
import { StandardProposalCondition } from "../src/conditions/StandardProposalCondition.sol";
import { createProxyAndCall } from "../src/helpers/proxy.sol";
import { PqCouncilTest } from "./base/PqCouncilTest.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";

contract UpgradeChecksTest is PqCouncilTest {
    UpgradeChecks checks;

    function setUp() public override {
        super.setUp();
        checks = new UpgradeChecks();
    }

    function testFuzz_RequiresTheSettingsOfTheSignerList(
        bool _inUse,
        bool _expected,
        uint16 _length,
        uint16 _expectedLength
    )
        public
    {
        _length = uint16(bound(_length, 0, council.length));
        if (_expectedLength % 2 == 0) _expectedLength = _length;
        EncryptionRegistry second = EncryptionRegistry(address(v2));
        vm.prank(address(dao));
        signerList.updateSettings(SignerList.Settings(_inUse ? second : v1, _length));
        if (_inUse != _expected || _length != _expectedLength) {
            vm.expectRevert(UpgradeChecks.SignerListSettingsChanged.selector);
        }
        checks.requireSignerListSettings(signerList, _expected ? second : v1, _expectedLength);
    }

    /// @dev Neither lower nor higher. Zero is a duration that the multisig accepts, and the condition does not
    function testFuzz_RequiresTheDurationOfTheMultisig(
        uint32 _duration,
        uint64 _minimum
    )
        public
    {
        if (_minimum % 4 == 0) _minimum = _duration;
        if (_minimum % 4 == 1) _minimum = uint64(_duration) + 1;
        if (_minimum == 0) _minimum = 1;
        StandardProposalCondition condition = new StandardProposalCondition(_minimum);
        vm.prank(address(dao));
        multisig.updateMultisigSettings(
            Multisig.MultisigSettings(true, 3, _duration, signerList, 10 days)
        );
        if (_duration != _minimum) {
            vm.expectRevert(UpgradeChecks.ProposalDurationChanged.selector);
        }
        checks.requireDuration(multisig, condition);
    }

    function test_RequiresTheDurationToTheSecond() public {
        checks.requireDuration(multisig, new StandardProposalCondition(DURATION));
        for (uint64 i; i < 3; i += 2) {
            StandardProposalCondition condition = new StandardProposalCondition(DURATION - 1 + i);
            vm.expectRevert(UpgradeChecks.ProposalDurationChanged.selector);
            checks.requireDuration(multisig, condition);
        }
        vm.prank(address(dao));
        multisig.updateMultisigSettings(Multisig.MultisigSettings(true, 3, 0, signerList, 10 days));
        StandardProposalCondition lowest = new StandardProposalCondition(1);
        vm.expectRevert(UpgradeChecks.ProposalDurationChanged.selector);
        checks.requireDuration(multisig, lowest);
    }

    /// @dev Granted without a condition, and exactly this permission
    function test_RequiresThePermission() public {
        bytes32 id = optimisticPlugin.PROPOSER_PERMISSION_ID();
        address plugin = address(optimisticPlugin);
        checks.requirePermission(dao, plugin, address(multisig), id);
        checks.requirePermission(dao, plugin, address(emergencyMultisig), id);
        _expectNoPermission(plugin, alice, id);
        _expectNoPermission(address(signerList), address(multisig), id);
        _expectNoPermission(plugin, address(multisig), "ANOTHER");

        vm.startPrank(address(dao));
        dao.revoke(plugin, address(multisig), id);
        _expectNoPermission(plugin, address(multisig), id);
        dao.grantWithCondition(
            plugin, address(multisig), id, new StandardProposalCondition(DURATION)
        );
        _expectNoPermission(plugin, address(multisig), id);
        dao.revoke(plugin, address(multisig), id);
        dao.grant(plugin, address(multisig), id);
        checks.requirePermission(dao, plugin, address(multisig), id);
    }

    function _expectNoPermission(address _where, address _who, bytes32 _id) internal {
        vm.expectRevert(UpgradeChecks.PermissionChanged.selector);
        checks.requirePermission(dao, _where, _who, _id);
    }

    function testFuzz_RequiresTheRound(uint8 _calls, uint64 _round) public {
        _switch();
        _migrateCouncil();
        uint64 calls = uint64(_calls % 8);
        for (uint256 i; i < calls; i++) {
            if (i % 3 == 2) _endRequirement();
            else _require(180 days);
        }
        if (_round % 2 == 0) _round = calls;
        if (_round != calls) vm.expectRevert(UpgradeChecks.PqRequirementChanged.selector);
        checks.requirePqRound(v2, _round);
    }

    /// @dev Counts the named members that are listed, approved and still able to vote, each of them once, against the higher of both
    function testFuzz_RequiresTheSeats(
        uint256 _named,
        uint256 _repeated,
        uint256 _approved,
        uint256 _alive,
        uint256 _removed,
        uint16 _standard,
        uint16 _emergency
    )
        public
    {
        _switch();
        _migrateCouncil();
        vm.prank(address(dao));
        signerList.updateSettings(SignerList.Settings(EncryptionRegistry(address(v2)), 0));
        _requireFor(180 days, _pick(_approved));
        _standard = uint16(bound(_standard, 1, 5));
        _emergency = uint16(bound(_emergency, 1, 5));
        vm.startPrank(address(dao));
        multisig.updateMultisigSettings(
            Multisig.MultisigSettings(true, _standard, DURATION, signerList, 10 days)
        );
        emergencyMultisig.updateMultisigSettings(
            EmergencyMultisig.MultisigSettings(true, _emergency, signerList, 10 days)
        );
        // The multisigs do not let the list go below the approvals, and do not look at it afterwards
        signerList.removeSigners(_pick(_removed));
        vm.stopPrank();

        uint256 seats;
        for (uint256 i; i < 5; i++) {
            bool alive = _alive >> i & 1 == 1;
            if (alive) vm.etch(voters[i], "");
            bool counts = _approved >> i & 1 == 1 && _removed >> i & 1 == 0 && !alive;
            if (_named >> i & 1 == 1 && counts) seats++;
        }
        uint256 needed = _standard > _emergency ? _standard : _emergency;
        if (seats < needed) {
            vm.expectRevert(
                abi.encodeWithSelector(UpgradeChecks.NotEnoughSeats.selector, needed, seats)
            );
        }
        address[] memory once = _pick(_named);
        address[] memory again = _pick(_named & _repeated);
        address[] memory list = new address[](once.length + again.length);
        for (uint256 i; i < list.length; i++) {
            list[i] = i < again.length ? again[i] : once[i - again.length];
        }
        checks.requireSeats(v2, list, multisig, emergencyMultisig);
    }

    /// @dev One member for each of the lowest five bits
    function _pick(uint256 _bits) internal view returns (address[] memory list) {
        list = new address[](5);
        uint256 count;
        for (uint256 i; i < 5; i++) {
            if (_bits >> i & 1 == 1) list[count++] = council[i];
        }
        assembly {
            mstore(list, count)
        }
    }

    /// @dev Without the requirement everybody can vote, except who is not a member
    function test_RequiresMembers() public {
        _switch();
        checks.requireSeats(v2, council, multisig, emergencyMultisig);
        council[1] = wallet;
        checks.requireSeats(v2, council, multisig, emergencyMultisig);
        council[2] = agent;
        vm.expectRevert(abi.encodeWithSelector(UpgradeChecks.NotEnoughSeats.selector, 4, 3));
        checks.requireSeats(v2, council, multisig, emergencyMultisig);
    }

    /// @dev Compares the two as sets
    function testFuzz_RequiresTheMembers(
        uint256 _named,
        uint256 _repeated,
        uint256 _removed,
        bool _stranger
    )
        public
    {
        vm.startPrank(address(dao));
        signerList.updateSettings(SignerList.Settings(v1, 0));
        signerList.removeSigners(_pick(_removed));
        vm.stopPrank();
        // Otherwise they are almost never the same
        if (_named % 4 != 0) _named = ~_removed;
        _stranger = _stranger && _named % 3 == 0;

        address[] memory once = _pick(_named);
        address[] memory again = _pick(_named & _repeated);
        address[] memory list = new address[](once.length + again.length + (_stranger ? 1 : 0));
        for (uint256 i; i < once.length + again.length; i++) {
            list[i] = i < again.length ? again[i] : once[i - again.length];
        }
        if (_stranger) list[list.length - 1] = wallet;

        if (_stranger || _named & 31 != ~_removed & 31) {
            vm.expectRevert(UpgradeChecks.MembersChanged.selector);
        }
        checks.requireMembers(v2, list);
    }

    function test_RequiresExactlyTheMembers() public {
        checks.requireMembers(v2, council);

        // As many as before
        _addSigner(wallet);
        _removeSigner(erin);
        _expectOtherMembers();
        council[4] = wallet;
        checks.requireMembers(v2, council);

        // The length alone, with a repeated one
        council[4] = david;
        _expectOtherMembers();
        // An agent is not a member
        council[4] = agent;
        _expectOtherMembers();
        council.pop();
        _expectOtherMembers();
        council.push(wallet);
        checks.requireMembers(v2, council);
        council.push(david);
        checks.requireMembers(v2, council);
    }

    /// @dev It has the same members, until the list of the registry changes
    function test_RequiresTheMembersOfTheRegistry() public {
        SignerList otherList = SignerList(
            createProxyAndCall(
                address(new SignerList()), abi.encodeCall(SignerList.initialize, (dao, council))
            )
        );
        EncryptionRegistryV2 other = new EncryptionRegistryV2(otherList);
        checks.requireMembers(other, council);
        _removeSigner(erin);
        checks.requireMembers(other, council);
        _expectOtherMembers();
        council.pop();
        checks.requireMembers(v2, council);
        vm.expectRevert(UpgradeChecks.MembersChanged.selector);
        checks.requireMembers(other, council);
    }

    function _expectOtherMembers() internal {
        vm.expectRevert(UpgradeChecks.MembersChanged.selector);
        checks.requireMembers(v2, council);
    }

    // In a proposal of the DAO that waits while something changes

    /// @dev Without the check, the proposal passes and the new member cannot vote
    function test_AProposalNoticesANewMember() public {
        _switch();
        _migrateCouncil();
        bytes memory start =
            abi.encodeCall(v2.requirePqUntil, (uint64(block.timestamp + 180 days), council));
        bytes memory seats =
            abi.encodeCall(checks.requireSeats, (v2, council, multisig, emergencyMultisig));
        IDAO.Action[] memory plain = new IDAO.Action[](3);
        plain[0] = IDAO.Action(address(checks), 0, abi.encodeCall(checks.requirePqRound, (v2, 0)));
        plain[1] = IDAO.Action(address(v2), 0, start);
        plain[2] = IDAO.Action(address(checks), 0, seats);
        IDAO.Action[] memory actions = new IDAO.Action[](4);
        actions[0] = plain[0];
        actions[1] =
            IDAO.Action(address(checks), 0, abi.encodeCall(checks.requireMembers, (v2, council)));
        actions[2] = plain[1];
        actions[3] = plain[2];
        uint256 id = _approveStandard(actions);
        uint256 plainId = _approveStandard(plain);
        vm.warp(block.timestamp + DURATION + EXIT_WINDOW);
        uint256 snap = vmState.snapshotState();

        _addSigner(wallet);
        _migrate(wallet);
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 1));
        optimisticPlugin.execute(id);
        assertTrue(v2.canVote(wallet));
        optimisticPlugin.execute(plainId);
        assertFalse(v2.canVote(wallet), "It has migrated, and nobody has named it");

        // Also if another one leaves
        vmState.revertToState(snap);
        _addSigner(wallet);
        _removeSigner(erin);
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 1));
        optimisticPlugin.execute(id);

        vmState.revertToState(snap);
        optimisticPlugin.execute(id);
        assertTrue(v2.isPqRequired());
        for (uint256 i; i < council.length; i++) {
            assertTrue(v2.canVote(council[i]));
        }
    }

    /// @dev One proposal replaces a member, and leaves another one out on purpose
    function test_AProposalChecksTheMembersThatItLeaves() public {
        _switch();
        _migrateCouncil();
        _migrate(wallet);
        vm.etch(david, "");
        address[] memory added = new address[](1);
        added[0] = wallet;
        address[] memory removed = new address[](1);
        removed[0] = erin;
        address[] memory named = new address[](4);
        (named[0], named[1], named[2], named[3]) = (alice, bob, carol, wallet);
        council[4] = wallet;

        IDAO.Action[] memory actions = new IDAO.Action[](4);
        actions[0] =
            IDAO.Action(address(signerList), 0, abi.encodeCall(signerList.addSigners, (added)));
        actions[1] = IDAO.Action(
            address(signerList), 0, abi.encodeCall(signerList.removeSigners, (removed))
        );
        actions[2] =
            IDAO.Action(address(checks), 0, abi.encodeCall(checks.requireMembers, (v2, council)));
        actions[3] = IDAO.Action(
            address(v2),
            0,
            abi.encodeCall(v2.requirePqUntil, (uint64(block.timestamp + 180 days), named))
        );
        vm.roll(block.number + 1);
        _passEmergency(actions);
        assertTrue(v2.isPqRequired());
        assertTrue(v2.canVote(wallet));
        assertFalse(v2.canVote(david));
    }

    /// @dev Without the check, the older list gives the vote back to a seat that the DAO has left out
    function test_AnOlderProposalDoesNotReplaceANewerList() public {
        _switch();
        _migrateCouncil();
        _require(180 days);
        uint64 until = v2.pqRequiredUntil();
        IDAO.Action[] memory plain = new IDAO.Action[](1);
        plain[0] = IDAO.Action(address(v2), 0, abi.encodeCall(v2.requirePqUntil, (until, council)));
        IDAO.Action[] memory actions = new IDAO.Action[](2);
        actions[0] = IDAO.Action(
            address(checks), 0, abi.encodeCall(checks.requirePqRound, (v2, v2.pqRound()))
        );
        actions[1] = plain[0];
        uint256 id = _approveStandard(actions);
        uint256 plainId = _approveStandard(plain);
        vm.warp(block.timestamp + DURATION + EXIT_WINDOW);
        uint256 snap = vmState.snapshotState();

        // The same date, without Erin
        council.pop();
        vm.prank(address(dao));
        v2.requirePqUntil(until, council);
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 0));
        optimisticPlugin.execute(id);
        assertFalse(v2.canVote(erin));
        optimisticPlugin.execute(plainId);
        assertTrue(v2.canVote(erin));

        vmState.revertToState(snap);
        optimisticPlugin.execute(id);
        assertTrue(v2.isPqRequired());
    }

    /// @dev The registry accepts four seats, and the emergency path needs five approvals by then
    function test_AProposalDoesNotLeaveTooFewSeats() public {
        _switch();
        _migrateCouncil();
        council.pop();
        uint64 until = uint64(block.timestamp + 180 days);
        IDAO.Action[] memory actions = new IDAO.Action[](2);
        actions[0] =
            IDAO.Action(address(v2), 0, abi.encodeCall(v2.requirePqUntil, (until, council)));
        actions[1] = IDAO.Action(
            address(checks),
            0,
            abi.encodeCall(checks.requireSeats, (v2, council, multisig, emergencyMultisig))
        );
        vm.roll(block.number + 1);
        uint256 id = _approveEmergency(actions);
        uint256 snap = vmState.snapshotState();
        vm.prank(address(dao));
        emergencyMultisig.updateMultisigSettings(
            EmergencyMultisig.MultisigSettings(true, 5, signerList, 10 days)
        );
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 1));
        emergencyMultisig.execute(id, "ipfs://", actions);
        assertEq(v2.pqRequiredUntil(), 0);
        assertTrue(v2.canVote(erin));

        vmState.revertToState(snap);
        emergencyMultisig.execute(id, "ipfs://", actions);
        assertTrue(v2.isPqRequired());
    }

    /// @dev The registry accepts a list with a repeated member, and approves its seat once
    function test_ARepeatedMemberDoesNotAddASeat() public {
        _switch();
        _migrateCouncil();
        council[4] = council[3];
        IDAO.Action[] memory actions = new IDAO.Action[](2);
        actions[0] = IDAO.Action(
            address(v2),
            0,
            abi.encodeCall(v2.requirePqUntil, (uint64(block.timestamp + 180 days), council))
        );
        actions[1] = IDAO.Action(
            address(checks),
            0,
            abi.encodeCall(checks.requireSeats, (v2, council, multisig, emergencyMultisig))
        );
        uint256 id = _approveStandard(actions);
        vm.warp(block.timestamp + DURATION + EXIT_WINDOW);
        uint256 snap = vmState.snapshotState();
        vm.startPrank(address(dao));
        multisig.updateMultisigSettings(
            Multisig.MultisigSettings(true, 5, DURATION, signerList, 10 days)
        );
        emergencyMultisig.updateMultisigSettings(
            EmergencyMultisig.MultisigSettings(true, 5, signerList, 10 days)
        );
        vm.stopPrank();
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 1));
        optimisticPlugin.execute(id);
        assertEq(v2.pqRequiredUntil(), 0);

        // Four seats are enough for the approvals of the day of the proposal
        vmState.revertToState(snap);
        optimisticPlugin.execute(id);
        assertTrue(v2.isPqRequired());
        assertFalse(v2.canVote(erin));
    }

    function test_AProposalDoesNotGrantARevokedPermission() public {
        bytes32 id = optimisticPlugin.PROPOSER_PERMISSION_ID();
        (address plugin, address who) = (address(optimisticPlugin), address(multisig));
        StandardProposalCondition condition = new StandardProposalCondition(DURATION);
        IDAO.Action[] memory actions = new IDAO.Action[](3);
        actions[0] = IDAO.Action(
            address(checks), 0, abi.encodeCall(checks.requirePermission, (dao, plugin, who, id))
        );
        actions[1] = IDAO.Action(address(dao), 0, abi.encodeCall(dao.revoke, (plugin, who, id)));
        actions[2] = IDAO.Action(
            address(dao), 0, abi.encodeCall(dao.grantWithCondition, (plugin, who, id, condition))
        );
        uint256 pid = _approveStandard(actions);
        vm.warp(block.timestamp + DURATION + EXIT_WINDOW);
        uint256 snap = vmState.snapshotState();
        vm.prank(address(dao));
        dao.revoke(plugin, who, id);
        vm.expectRevert(abi.encodeWithSelector(DAO.ActionFailed.selector, 0));
        optimisticPlugin.execute(pid);
        bytes memory call = abi.encodeCall(
            optimisticPlugin.createProposal, ("", new IDAO.Action[](0), 0, uint64(DURATION))
        );
        assertFalse(dao.hasPermission(plugin, who, id, call));

        vmState.revertToState(snap);
        optimisticPlugin.execute(pid);
        assertTrue(dao.hasPermission(plugin, who, id, call));
        _expectNoPermission(plugin, who, id);
    }
}
