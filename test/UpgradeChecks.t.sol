// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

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
}
