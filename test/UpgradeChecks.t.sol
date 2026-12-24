// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EmergencyMultisig } from "../src/EmergencyMultisig.sol";
import { EncryptionRegistry } from "../src/EncryptionRegistry.sol";
import { Multisig } from "../src/Multisig.sol";
import { SignerList } from "../src/SignerList.sol";
import { UpgradeChecks } from "../src/UpgradeChecks.sol";
import { StandardProposalCondition } from "../src/conditions/StandardProposalCondition.sol";
import { PqCouncilTest } from "./base/PqCouncilTest.sol";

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

    /// @dev Counts the named members that are listed, approved and still able to vote, against the higher of both
    function testFuzz_RequiresTheSeats(
        uint256 _named,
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
        checks.requireSeats(v2, _pick(_named), multisig, emergencyMultisig);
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
}
