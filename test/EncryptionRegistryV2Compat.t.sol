// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { IEncryptionRegistryV2 } from "../src/interfaces/IEncryptionRegistryV2.sol";
import { EmergencyMultisigTest } from "./EmergencyMultisig.t.sol";
import { EncryptionRegistryTest } from "./EncryptionRegistry.t.sol";
import { MultisigTest } from "./Multisig.t.sol";
import { SignerListTest } from "./SignerList.t.sol";
import { BUILD_WITH_REGISTRY_V2 } from "./helpers/DaoBuilder.sol";
import { CouncilSeatsTest } from "./integration/CouncilSeats.t.sol";
import { CouncilSeatsInvariants } from "./invariants/CouncilSeatsInvariants.t.sol";

// The suites of the contracts that use the registry, run again with the second version in place of the first.

contract EncryptionRegistryOnV2Test is EncryptionRegistryTest {
    function setUp() public override {
        vm.etch(BUILD_WITH_REGISTRY_V2, hex"00");
        super.setUp();
    }

    function test_RunsOnTheSecondVersion() public {
        assertTrue(registry.supportsInterface(type(IEncryptionRegistryV2).interfaceId));
    }

    /// @dev An intended difference: after the fork, migrated accounts have code
    function test_ShouldRevertWhenAppointingContracts() public override {
        vm.prank(alice);
        registry.appointAgent(address(dao));
        assertEq(registry.getAppointedAgent(alice), address(dao));
    }
}

contract SignerListOnV2Test is SignerListTest {
    function setUp() public override {
        vm.etch(BUILD_WITH_REGISTRY_V2, hex"00");
        super.setUp();
        assertTrue(encryptionRegistry.supportsInterface(type(IEncryptionRegistryV2).interfaceId));
    }
}

contract MultisigOnV2Test is MultisigTest {
    function setUp() public override {
        vm.etch(BUILD_WITH_REGISTRY_V2, hex"00");
        super.setUp();
        assertTrue(encryptionRegistry.supportsInterface(type(IEncryptionRegistryV2).interfaceId));
    }
}

contract EmergencyMultisigOnV2Test is EmergencyMultisigTest {
    function setUp() public override {
        vm.etch(BUILD_WITH_REGISTRY_V2, hex"00");
        super.setUp();
        assertTrue(encryptionRegistry.supportsInterface(type(IEncryptionRegistryV2).interfaceId));
    }
}

contract CouncilSeatsOnV2Test is CouncilSeatsTest {
    function setUp() public override {
        vm.etch(BUILD_WITH_REGISTRY_V2, hex"00");
        super.setUp();
        assertTrue(registry.supportsInterface(type(IEncryptionRegistryV2).interfaceId));
    }

    /// @dev The other intended difference: whoever comes back starts again, also without a clean-up in between
    function test_AnAgentThatWasNeverDismissedStandsForTheSignerThatComesBack() public override {
        _removeSigner(david);
        _addSigner(david);
        (uint256 id, uint256 emergencyId) = _createProposals(alice);
        _assertVoter(id, emergencyId, david, david);
        _assertCannotAct(id, emergencyId, agent);

        // Until david appoints it again
        vm.prank(david);
        registry.appointAgent(agent);
        _assertVoter(id, emergencyId, david, agent);
        _assertCannotAct(id, emergencyId, david);
    }
}

contract CouncilSeatsInvariantsOnV2 is CouncilSeatsInvariants {
    function setUp() public override {
        vm.etch(BUILD_WITH_REGISTRY_V2, hex"00");
        super.setUp();
        assertTrue(registry.supportsInterface(type(IEncryptionRegistryV2).interfaceId));
    }

    /// @dev Foundry does not take the configuration of the parent
    /// forge-config: default.invariant.runs = 48
    /// forge-config: default.invariant.depth = 80
    function invariant_EachSeatHasOneVoter() public override {
        super.invariant_EachSeatHasOneVoter();
    }
}
