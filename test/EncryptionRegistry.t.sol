// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EncryptionRegistry, IEncryptionRegistry } from "../src/EncryptionRegistry.sol";
import { Multisig } from "../src/Multisig.sol";
import { SignerList } from "../src/SignerList.sol";
import {
    SignerList,
    UPDATE_SIGNER_LIST_PERMISSION_ID,
    UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID
} from "../src/SignerList.sol";
import { AragonTest } from "./base/AragonTest.sol";
import { DaoBuilder } from "./helpers/DaoBuilder.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { Addresslist } from "@aragon/osx/plugins/utils/Addresslist.sol";
import { Address } from "@openzeppelin/contracts/utils/Address.sol";
import { Vm } from "forge-std/Vm.sol";

contract EncryptionRegistryTest is AragonTest {
    EncryptionRegistry registry;
    DaoBuilder builder;
    DAO dao;
    Multisig multisig;

    // Events/errors to be tested here (duplicate)
    event PublicKeySet(address member, bytes32 publicKey);
    event AgentAppointed(address member, address appointedAgent);

    /// @dev What someone who follows the events knows about each account
    mapping(address => address) eventAgent;
    mapping(address => bytes32) eventKey;

    function setUp() public virtual {
        builder = new DaoBuilder();
        (dao,, multisig,,,, registry,) = builder.withMultisigMember(alice).withMultisigMember(bob)
            .withMultisigMember(carol).withMultisigMember(david).build();
    }

    function test_ShouldAppointWallets() public {
        address addrValue;
        bytes32 bytesValue;

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Alice
        vm.startPrank(alice);
        registry.appointAgent(address(0x1234000000000000000000000000000000000000));

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(bytesValue, 0);
        assertEq(addrValue, address(0x1234000000000000000000000000000000000000));

        // Bob
        vm.startPrank(bob);
        registry.appointAgent(address(0x0000567800000000000000000000000000000000));

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(bytesValue, 0);
        assertEq(addrValue, address(0x1234000000000000000000000000000000000000));
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(bytesValue, 0);
        assertEq(addrValue, address(0x0000567800000000000000000000000000000000));

        // Carol
        vm.startPrank(carol);
        registry.appointAgent(address(0x0000000090aB0000000000000000000000000000));

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(bytesValue, 0);
        assertEq(addrValue, address(0x1234000000000000000000000000000000000000));
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(bytesValue, 0);
        assertEq(addrValue, address(0x0000567800000000000000000000000000000000));
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(bytesValue, 0);
        assertEq(addrValue, address(0x0000000090aB0000000000000000000000000000));

        // David
        vm.startPrank(david);
        registry.appointAgent(address(0x000000000000cdEf000000000000000000000000));

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(bytesValue, 0);
        assertEq(addrValue, address(0x1234000000000000000000000000000000000000));
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(bytesValue, 0);
        assertEq(addrValue, address(0x0000567800000000000000000000000000000000));
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(bytesValue, 0);
        assertEq(addrValue, address(0x0000000090aB0000000000000000000000000000));
        (addrValue, bytesValue) = registry.accounts(david);
        assertEq(bytesValue, 0);
        assertEq(addrValue, address(0x000000000000cdEf000000000000000000000000));
    }

    function test_ShouldRegisterOwnPublicKeys() public {
        address addrValue;
        bytes32 bytesValue;

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Alice
        vm.startPrank(alice);
        registry.setOwnPublicKey(0x1234000000000000000000000000000000000000000000000000000000000000);

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);

        // Bob
        vm.startPrank(bob);
        registry.setOwnPublicKey(0x0000567800000000000000000000000000000000000000000000000000000000);

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000567800000000000000000000000000000000000000000000000000000000);

        // Carol
        vm.startPrank(carol);
        registry.setOwnPublicKey(0x0000000090ab0000000000000000000000000000000000000000000000000000);

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000567800000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000090ab0000000000000000000000000000000000000000000000000000);

        // David
        vm.startPrank(david);
        registry.setOwnPublicKey(0x000000000000cdef000000000000000000000000000000000000000000000000);

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000567800000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000090ab0000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(david);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x000000000000cdef000000000000000000000000000000000000000000000000);
    }

    function testFuzz_ShouldRegisterMemberPublicKeys(address appointedAgent) public {
        if (skipAppointedWallet(appointedAgent)) return;

        address addrValue;
        bytes32 bytesValue;

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Alice
        vm.startPrank(alice);
        registry.appointAgent(appointedAgent);
        vm.startPrank(appointedAgent);
        registry.setPublicKey(
            alice, 0x1234000000000000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);

        // Bob
        vm.startPrank(bob);
        registry.appointAgent(address(uint160(appointedAgent) + 10));
        vm.startPrank(address(uint160(appointedAgent) + 10));
        registry.setPublicKey(
            bob, 0x0000567800000000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(uint160(appointedAgent) + 10));
        assertEq(bytesValue, 0x0000567800000000000000000000000000000000000000000000000000000000);

        // Carol
        vm.startPrank(carol);
        registry.appointAgent(address(uint160(appointedAgent) + 20));
        vm.startPrank(address(uint160(appointedAgent) + 20));
        registry.setPublicKey(
            carol, 0x0000000090ab0000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(uint160(appointedAgent) + 10));
        assertEq(bytesValue, 0x0000567800000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(addrValue, address(uint160(appointedAgent) + 20));
        assertEq(bytesValue, 0x0000000090ab0000000000000000000000000000000000000000000000000000);

        // David
        vm.startPrank(david);
        registry.appointAgent(address(uint160(appointedAgent) + 30));
        vm.startPrank(address(uint160(appointedAgent) + 30));
        registry.setPublicKey(
            david, 0x000000000000cdef000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(uint160(appointedAgent) + 10));
        assertEq(bytesValue, 0x0000567800000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(addrValue, address(uint160(appointedAgent) + 20));
        assertEq(bytesValue, 0x0000000090ab0000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(david);
        assertEq(addrValue, address(uint160(appointedAgent) + 30));
        assertEq(bytesValue, 0x000000000000cdef000000000000000000000000000000000000000000000000);
    }

    function testFuzz_ShouldClearPublicKeyAfterAppointing(address appointedAgent) public {
        if (skipAppointedWallet(appointedAgent)) return;

        address addrValue;
        bytes32 bytesValue;

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Alice
        vm.startPrank(alice);
        registry.setOwnPublicKey(0x1234000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);

        registry.appointAgent(appointedAgent);

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Bob
        vm.startPrank(bob);
        registry.setOwnPublicKey(0x0000567800000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(bytesValue, 0x0000567800000000000000000000000000000000000000000000000000000000);

        registry.appointAgent(address(uint160(appointedAgent) + 10));

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(uint160(appointedAgent) + 10));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Carol
        vm.startPrank(carol);
        registry.setOwnPublicKey(0x0000000090ab0000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(bytesValue, 0x0000000090ab0000000000000000000000000000000000000000000000000000);

        registry.appointAgent(address(uint160(appointedAgent) + 20));

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(uint160(appointedAgent) + 10));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(addrValue, address(uint160(appointedAgent) + 20));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // David
        vm.startPrank(david);
        registry.setOwnPublicKey(0x000000000000cdef000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(david);
        assertEq(bytesValue, 0x000000000000cdef000000000000000000000000000000000000000000000000);

        registry.appointAgent(address(uint160(appointedAgent) + 30));

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(uint160(appointedAgent) + 10));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(addrValue, address(uint160(appointedAgent) + 20));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(david);
        assertEq(addrValue, address(uint160(appointedAgent) + 30));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
    }

    function test_ShouldRevertWhenAppointingContracts() public virtual {
        address addrValue;
        bytes32 bytesValue;

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        vm.startPrank(alice);

        // OK
        registry.appointAgent(address(0x1234));
        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0x1234));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // OK
        registry.appointAgent(address(0x1111));
        registry.appointAgent(address(0x2222));
        registry.appointAgent(address(0x3333));

        // KO
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.CannotAppointContracts.selector));
        registry.appointAgent(address(dao));
        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0x3333));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // KO
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.CannotAppointContracts.selector));
        registry.appointAgent(address(multisig));
        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0x3333));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // KO
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.CannotAppointContracts.selector));
        registry.appointAgent(address(registry));
        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0x3333));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
    }

    function test_shouldAllowToAppointBackAndForth() public {
        address addrValue;
        bytes32 bytesValue;

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        vm.startPrank(alice);

        // Neutral
        registry.appointAgent(address(0x0));

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0x0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Repeated appointments
        registry.appointAgent(address(0x1234));
        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0x1234));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        registry.appointAgent(address(0x1234));
        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0x1234));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Bob
        registry.appointAgent(address(0x1111));
        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0x1111));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        registry.appointAgent(address(0x1111));
        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0x1111));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        registry.appointAgent(address(0x1111));
        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0x1111));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // More
        registry.appointAgent(address(0x2222));
        registry.appointAgent(address(0x2222));
        registry.appointAgent(address(0x2222));

        registry.appointAgent(address(0x3333));
        registry.appointAgent(address(0x3333));
        registry.appointAgent(address(0x3333));

        // OK again
        registry.appointAgent(address(0x1234));
        registry.appointAgent(address(0x1111));
        registry.appointAgent(address(0x2222));
        registry.appointAgent(address(0x3333));
    }

    function test_getRegisteredAccountsOnlyReturnsAddressesOnce() public {
        (address ad1,) = getWallet("wallet 1");
        (address ad2,) = getWallet("wallet 2");
        (address ad3,) = getWallet("wallet 3");

        assertEq(registry.getRegisteredAccounts().length, 0);

        vm.startPrank(alice);

        // No appointment
        registry.appointAgent(address(0x0));
        assertEq(registry.getRegisteredAccounts().length, 0, "Incorrect count");

        // Appoint + define pubKey's
        registry.appointAgent(ad1);
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        vm.startPrank(ad1);
        registry.setPublicKey(
            alice, hex"cdeef70d62f3a538739fb51629eeca7d7cd4852b26a5b469f16af187fdbc7152"
        );
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        vm.startPrank(alice);
        registry.appointAgent(ad2);
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        vm.startPrank(ad2);
        registry.setPublicKey(
            alice, hex"00eef70d62f3a538739fb51629eeca7d7cd4852b26a5b469f16af187fdbc7152"
        );
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        vm.startPrank(alice);
        registry.appointAgent(ad3);
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        vm.startPrank(ad3);
        registry.setPublicKey(
            alice, hex"0000f70d62f3a538739fb51629eeca7d7cd4852b26a5b469f16af187fdbc7152"
        );
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        // Appoint self back
        vm.startPrank(alice);
        registry.appointAgent(address(0));
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        // Set own public key
        registry.setOwnPublicKey(
            hex"1deef70d62f3a538739fb51629eeca7d7cd4852b26a5b469f16af187fdbc7152"
        );
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        // Appoint + define pubKey's (2)
        registry.appointAgent(ad1);
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        vm.startPrank(ad1);
        registry.setPublicKey(
            alice, hex"cdeef70d62f3a538739fb51629eeca7d7cd4852b26a5b469f16af187fdbc7152"
        );
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        // Appoint self back
        vm.startPrank(alice);
        registry.appointAgent(address(0));
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        // BOB

        vm.startPrank(bob);

        // No appointment
        registry.appointAgent(address(0x0));
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect count");

        // Appoint + define pubKey's
        registry.appointAgent(ad1);
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect count");

        vm.startPrank(ad1);
        registry.setPublicKey(
            bob, hex"cdeef70d00000038739fb51629eeca7d7cd4852b26a5b469f16af187fdbc7152"
        );
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect count");

        vm.startPrank(bob);
        registry.appointAgent(ad2);
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect count");

        vm.startPrank(ad2);
        registry.setPublicKey(
            bob, hex"00eef70d00000038739fb51629eeca7d7cd4852b26a5b469f16af187fdbc7152"
        );
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect count");

        vm.startPrank(bob);
        registry.appointAgent(ad3);
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect count");

        vm.startPrank(ad3);
        registry.setPublicKey(
            bob, hex"0000f70d00000038739fb51629eeca7d7cd4852b26a5b469f16af187fdbc7152"
        );
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect count");

        // Appoint self back
        vm.startPrank(bob);
        registry.appointAgent(address(0));
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect count");

        // Set own public key
        registry.setOwnPublicKey(
            hex"1deef70d00000038739fb51629eeca7d7cd4852b26a5b469f16af187fdbc7152"
        );
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect count");

        // Appoint + define pubKey's (2)
        registry.appointAgent(ad1);
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect count");

        vm.startPrank(ad1);
        registry.setPublicKey(
            bob, hex"cdeef70d00000038739fb51629eeca7d7cd4852b26a5b469f16af187fdbc7152"
        );
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect count");
    }

    function test_shouldRevertIfAppointingAnotherSigner() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.AlreadyListed.selector));
        registry.appointAgent(bob);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.AlreadyListed.selector));
        registry.appointAgent(carol);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.AlreadyListed.selector));
        registry.appointAgent(david);

        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.AlreadyListed.selector));
        registry.appointAgent(alice);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.AlreadyListed.selector));
        registry.appointAgent(carol);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.AlreadyListed.selector));
        registry.appointAgent(david);

        // ok
        registry.appointAgent(address(0x5555));
    }

    function test_shouldRevertWhenAlreadyAppointed() public {
        vm.startPrank(alice);
        registry.appointAgent(address(0x1234));

        vm.startPrank(bob);
        registry.appointAgent(address(0x2345));

        // Fail
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.AlreadyAppointed.selector));
        registry.appointAgent(address(0x2345));

        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.AlreadyAppointed.selector));
        registry.appointAgent(address(0x1234));

        // ok
        registry.appointAgent(address(0x5555));
    }

    function testFuzz_AppointShouldRevertIfNotListed(address appointedAgent) public {
        if (Address.isContract(appointedAgent)) return;
        // Avoid fuzz tests overflowing
        if (uint160(appointedAgent) > type(uint160).max - 10) return;

        SignerList signerList;
        address addrValue;
        bytes32 bytesValue;

        // Only Alice
        (,, multisig,,, signerList, registry,) = new DaoBuilder().withMultisigMember(alice).build();
        if (signerList.isListed(appointedAgent)) return;

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // OK

        // Alice
        vm.startPrank(alice);
        assertEq(signerList.isListed(alice), true);
        registry.setOwnPublicKey(0x5678000000000000000000000000000000000000000000000000000000000000);

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x5678000000000000000000000000000000000000000000000000000000000000);

        // Appoint self
        registry.appointAgent(appointedAgent);
        vm.startPrank(appointedAgent);
        registry.setPublicKey(
            alice, 0x1234000000000000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);

        // NOT OK

        // Bob
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeListed.selector));
        registry.appointAgent(address(uint160(appointedAgent) + 10));
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeListed.selector));
        registry.setOwnPublicKey(0x0000567800000000000000000000000000000000000000000000000000000000);
        vm.startPrank(address(uint160(appointedAgent) + 10));
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeListed.selector));
        registry.setPublicKey(
            bob, 0x1234000000000000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Carol
        vm.startPrank(carol);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeListed.selector));
        registry.appointAgent(address(uint160(appointedAgent) + 20));
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeListed.selector));
        registry.setOwnPublicKey(0x0000567800000000000000000000000000000000000000000000000000000000);
        vm.startPrank(address(uint160(appointedAgent) + 20));
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeListed.selector));
        registry.setPublicKey(
            carol, 0x1234000000000000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // David
        vm.startPrank(david);
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeListed.selector));
        registry.appointAgent(address(uint160(appointedAgent) + 30));
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeListed.selector));
        registry.setOwnPublicKey(0x0000567800000000000000000000000000000000000000000000000000000000);
        vm.startPrank(address(uint160(appointedAgent) + 30));
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeListed.selector));
        registry.setPublicKey(
            david, 0x1234000000000000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(carol);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
        (addrValue, bytesValue) = registry.accounts(david);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);
    }

    function testFuzz_ShouldRevertOnSetPublicKeyIfNotAppointed(address appointedAgent) public {
        if (skipAppointedWallet(appointedAgent)) return;

        address addrValue;
        bytes32 bytesValue;

        // Alice
        vm.startPrank(alice);

        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeAppointed.selector));
        registry.setPublicKey(
            alice, 0x0000567800000000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        registry.appointAgent(appointedAgent);

        // Appointed
        vm.startPrank(appointedAgent);
        registry.setPublicKey(
            alice, 0x0000567800000000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x0000567800000000000000000000000000000000000000000000000000000000);

        // Bob
        vm.startPrank(bob);

        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.MustBeAppointed.selector));
        registry.setPublicKey(
            bob, 0x0000567800000000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        registry.appointAgent(address(uint160(appointedAgent) + 10));

        // Appointed
        vm.startPrank(address(uint160(appointedAgent) + 10));
        registry.setPublicKey(
            bob, 0x0000567800000000000000000000000000000000000000000000000000000000
        );

        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(uint160(appointedAgent) + 10));
        assertEq(bytesValue, 0x0000567800000000000000000000000000000000000000000000000000000000);
    }

    function testFuzz_ShouldRevertOnSetOwnPublicKeyIfOwnerIsAppointing(address appointedAgent)
        public
    {
        if (skipAppointedWallet(appointedAgent)) return;

        address addrValue;
        bytes32 bytesValue;

        // Alice
        vm.startPrank(alice);
        registry.appointAgent(appointedAgent);
        vm.expectRevert(
            abi.encodeWithSelector(IEncryptionRegistry.MustResetAppointedAgent.selector)
        );
        registry.setOwnPublicKey(0x0000567800000000000000000000000000000000000000000000000000000000);

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Appointed
        registry.appointAgent(alice);
        registry.setOwnPublicKey(0x0000567800000000000000000000000000000000000000000000000000000000);

        (addrValue, bytesValue) = registry.accounts(alice);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x0000567800000000000000000000000000000000000000000000000000000000);

        // Bob
        vm.startPrank(bob);
        registry.appointAgent(appointedAgent);
        vm.expectRevert(
            abi.encodeWithSelector(IEncryptionRegistry.MustResetAppointedAgent.selector)
        );
        registry.setOwnPublicKey(0x1234000000000000000000000000000000000000000000000000000000000000);

        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, appointedAgent);
        assertEq(bytesValue, 0x0000000000000000000000000000000000000000000000000000000000000000);

        // Appointed
        registry.appointAgent(bob);
        registry.setOwnPublicKey(0x1234000000000000000000000000000000000000000000000000000000000000);

        (addrValue, bytesValue) = registry.accounts(bob);
        assertEq(addrValue, address(0));
        assertEq(bytesValue, 0x1234000000000000000000000000000000000000000000000000000000000000);
    }

    function test_ShouldEmitPublicKeyDefinedEvents() public {
        // For itself
        vm.startPrank(alice);
        vm.expectEmit();
        emit PublicKeySet(alice, 0x000000000000cdef000000000000000000000000000000000000000000000000);
        registry.setOwnPublicKey(0x000000000000cdef000000000000000000000000000000000000000000000000);

        vm.startPrank(bob);
        vm.expectEmit();
        emit PublicKeySet(bob, 0x0000000090ab0000000000000000000000000000000000000000000000000000);
        registry.setOwnPublicKey(0x0000000090ab0000000000000000000000000000000000000000000000000000);

        vm.startPrank(carol);
        vm.expectEmit();
        emit PublicKeySet(carol, 0x0000567800000000000000000000000000000000000000000000000000000000);
        registry.setOwnPublicKey(0x0000567800000000000000000000000000000000000000000000000000000000);

        vm.startPrank(david);
        vm.expectEmit();
        emit PublicKeySet(david, 0x1234000000000000000000000000000000000000000000000000000000000000);
        registry.setOwnPublicKey(0x1234000000000000000000000000000000000000000000000000000000000000);

        // As the appointee
        vm.startPrank(alice);
        registry.appointAgent(alice); // Self
        vm.expectEmit();
        emit PublicKeySet(alice, 0x0000000000000000cdef00000000000000000000000000000000000000000000);
        registry.setOwnPublicKey(0x0000000000000000cdef00000000000000000000000000000000000000000000);

        vm.startPrank(bob);
        registry.appointAgent(bob); // Self
        vm.expectEmit();
        emit PublicKeySet(bob, 0x00000000000090ab000000000000000000000000000000000000000000000000);
        registry.setOwnPublicKey(0x00000000000090ab000000000000000000000000000000000000000000000000);

        vm.startPrank(carol);
        registry.appointAgent(carol); // Self
        vm.expectEmit();
        emit PublicKeySet(carol, 0x0000000056780000000000000000000000000000000000000000000000000000);
        registry.setOwnPublicKey(0x0000000056780000000000000000000000000000000000000000000000000000);

        vm.startPrank(david);
        registry.appointAgent(david); // Self
        vm.expectEmit();
        emit PublicKeySet(david, 0x0000123400000000000000000000000000000000000000000000000000000000);
        registry.setOwnPublicKey(0x0000123400000000000000000000000000000000000000000000000000000000);
    }

    function test_RegisteredAddressShouldHaveTheRightLength() public {
        assertEq(registry.getRegisteredAccounts().length, 0, "Incorrect length");

        // Set public key first

        // Alice
        vm.startPrank(alice);
        registry.setOwnPublicKey(bytes32(uint256(1234)));
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect length");
        registry.appointAgent(address(0x1234));
        assertEq(registry.getRegisteredAccounts().length, 1, "Incorrect length");

        // Bob
        vm.startPrank(bob);
        registry.setOwnPublicKey(bytes32(uint256(2345)));
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect length");
        registry.appointAgent(address(0x5678));
        assertEq(registry.getRegisteredAccounts().length, 2, "Incorrect length");

        // Appoint first

        // Carol
        vm.startPrank(carol);
        registry.appointAgent(address(0x90ab));
        assertEq(registry.getRegisteredAccounts().length, 3, "Incorrect length");
        registry.appointAgent(address(0x6666));
        vm.startPrank(address(0x6666));
        registry.setPublicKey(carol, bytes32(uint256(3456)));
        assertEq(registry.getRegisteredAccounts().length, 3, "Incorrect length");

        // David
        vm.startPrank(david);
        registry.appointAgent(address(0xcdef));
        assertEq(registry.getRegisteredAccounts().length, 4, "Incorrect length");
        registry.appointAgent(address(0x7777));
        vm.startPrank(address(0x7777));
        registry.setPublicKey(david, bytes32(uint256(4567)));
        assertEq(registry.getRegisteredAccounts().length, 4, "Incorrect length");
    }

    function test_ShouldEnumerateRegisteredAddresses() public {
        // Set public key first

        // Alice
        vm.startPrank(alice);
        registry.setOwnPublicKey(bytes32(uint256(1234)));
        assertEq(registry.accountList(0), alice);
        registry.appointAgent(address(0x1234));
        assertEq(registry.accountList(0), alice);

        // Bob
        vm.startPrank(bob);
        registry.setOwnPublicKey(bytes32(uint256(2345)));
        assertEq(registry.accountList(1), bob);
        registry.appointAgent(address(0x5678));
        assertEq(registry.accountList(1), bob);

        // Appoint first

        // Carol
        vm.startPrank(carol);
        registry.appointAgent(address(0x90ab));
        assertEq(registry.accountList(2), carol);
        registry.appointAgent(address(0x6666));
        vm.startPrank(address(0x6666));
        registry.setPublicKey(carol, bytes32(uint256(3456)));
        assertEq(registry.accountList(2), carol);

        // David
        vm.startPrank(david);
        registry.appointAgent(address(0xcdef));
        assertEq(registry.accountList(3), david);
        registry.appointAgent(address(0x7777));
        vm.startPrank(address(0x7777));
        registry.setPublicKey(david, bytes32(uint256(4567)));
        assertEq(registry.accountList(3), david);

        assertEq(registry.getRegisteredAccounts().length, 4, "Incorrect length");

        assertEq(registry.accountList(0), alice);
        assertEq(registry.accountList(1), bob);
        assertEq(registry.accountList(2), carol);
        assertEq(registry.accountList(3), david);
    }

    function test_ShouldLoadTheRegisteredAddresses() public {
        // Set public key first

        // Alice
        vm.startPrank(alice);
        registry.setOwnPublicKey(bytes32(uint256(1234)));
        assertEq(registry.accountList(0), alice);
        registry.appointAgent(address(0x1234));
        assertEq(registry.accountList(0), alice);

        // Bob
        vm.startPrank(bob);
        registry.setOwnPublicKey(bytes32(uint256(2345)));
        assertEq(registry.accountList(1), bob);
        registry.appointAgent(address(0x5678));
        assertEq(registry.accountList(1), bob);

        // Appoint first

        // Carol
        vm.startPrank(carol);
        registry.appointAgent(address(0x90ab));
        assertEq(registry.accountList(2), carol);
        registry.appointAgent(address(0x6666));
        vm.startPrank(address(0x6666));
        registry.setPublicKey(carol, bytes32(uint256(3456)));
        assertEq(registry.accountList(2), carol);

        // David
        vm.startPrank(david);
        registry.appointAgent(address(0xcdef));
        assertEq(registry.accountList(3), david);
        registry.appointAgent(address(0x7777));
        vm.startPrank(address(0x7777));
        registry.setPublicKey(david, bytes32(uint256(4567)));
        assertEq(registry.accountList(3), david);

        address[] memory addresses = registry.getRegisteredAccounts();
        assertEq(addresses.length, 4);
        assertEq(addresses[0], alice);
        assertEq(addresses[1], bob);
        assertEq(addresses[2], carol);
        assertEq(addresses[3], david);
    }

    function test_TheConstructorShouldRevertIfInvalidAddressList() public {
        // Fail
        vm.expectRevert(abi.encodeWithSelector(IEncryptionRegistry.InvalidAddressList.selector));
        new EncryptionRegistry(Addresslist(address(this)));

        // OK
        (,, multisig,,,,,) = new DaoBuilder().withMultisigMember(alice).build();
    }

    function test_ShouldRemoveUnusedAddresses() public {
        SignerList signerList;
        (dao,,,,, signerList, registry,) = new DaoBuilder().withMultisigMember(alice)
            .withMultisigMember(bob).withMultisigMember(carol).withMultisigMember(david).build();

        vm.startPrank(alice);
        dao.grant(address(signerList), alice, UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID);
        dao.grant(address(signerList), alice, UPDATE_SIGNER_LIST_PERMISSION_ID);

        // All are a signer
        vm.startPrank(alice);
        registry.setOwnPublicKey(bytes32(uint256(1)));
        vm.startPrank(bob);
        registry.setOwnPublicKey(bytes32(uint256(2)));
        vm.startPrank(carol);
        registry.setOwnPublicKey(bytes32(uint256(3)));
        vm.startPrank(david);
        registry.setOwnPublicKey(bytes32(uint256(4)));

        // Add more
        address[] memory _signers = new address[](2);
        _signers[0] = address(0x1234);
        _signers[1] = address(0x2345);
        vm.startPrank(alice);
        signerList.addSigners(_signers);

        // New signers
        vm.startPrank(address(0x1234));
        registry.setOwnPublicKey(bytes32(uint256(5)));
        vm.startPrank(address(0x2345));
        registry.setOwnPublicKey(bytes32(uint256(6)));

        vm.assertEq(registry.accountList(0), alice);
        vm.assertEq(registry.accountList(1), bob);
        vm.assertEq(registry.accountList(2), carol);
        vm.assertEq(registry.accountList(3), david);
        vm.assertEq(registry.accountList(4), address(0x1234));
        vm.assertEq(registry.accountList(5), address(0x2345));

        // Clean
        vm.startPrank(alice);
        signerList.removeSigners(_signers);
        registry.removeUnused();

        vm.assertEq(registry.accountList(0), alice);
        vm.assertEq(registry.accountList(1), bob);
        vm.assertEq(registry.accountList(2), carol);
        vm.assertEq(registry.accountList(3), david);
        vm.expectRevert();
        vm.assertEq(registry.accountList(4), address(0));
        vm.expectRevert();
        vm.assertEq(registry.accountList(5), address(0));
    }

    // Signers that leave, and agents that become signers

    address constant AGENT_1 = address(0x1111000000000000000000000000000000001111);
    address constant AGENT_2 = address(0x2222000000000000000000000000000000002222);

    /// @dev A council whose signers can be removed down to one, managed by alice
    function _newCouncil() internal returns (SignerList signerList) {
        (dao,, multisig,,, signerList, registry,) = new DaoBuilder().withMultisigMember(alice)
            .withMultisigMember(bob).withMultisigMember(carol).withMultisigMember(david).build();

        vm.startPrank(alice);
        dao.grant(address(signerList), alice, UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID);
        dao.grant(address(signerList), alice, UPDATE_SIGNER_LIST_PERMISSION_ID);
        signerList.updateSettings(SignerList.Settings(registry, 1));
        vm.stopPrank();
    }

    function _one(address _account) internal pure returns (address[] memory list) {
        list = new address[](1);
        list[0] = _account;
    }

    function _assertForgotten(address _account) internal {
        (address agent, bytes32 publicKey) = registry.accounts(_account);
        assertEq(agent, address(0), "It still has an agent");
        assertEq(publicKey, bytes32(0), "It still has a public key");
        assertEq(registry.getAppointedAgent(_account), _account);
    }

    function test_removeUnusedShouldForgetTheAccountsThatAreNoLongerListed() public {
        SignerList signerList = _newCouncil();

        // accountList: david (agent and key), carol (key), bob (agent), alice (key)
        vm.prank(david);
        registry.appointAgent(AGENT_1);
        vm.prank(AGENT_1);
        registry.setPublicKey(david, bytes32(uint256(4)));
        vm.prank(carol);
        registry.setOwnPublicKey(bytes32(uint256(3)));
        vm.prank(bob);
        registry.appointAgent(AGENT_2);
        vm.prank(alice);
        registry.setOwnPublicKey(bytes32(uint256(1)));

        address[] memory leaving = new address[](3);
        (leaving[0], leaving[1], leaving[2]) = (david, carol, bob);
        vm.prank(alice);
        signerList.removeSigners(leaving);

        // Nothing changes until the list is cleaned
        assertEq(registry.getRegisteredAccounts().length, 4);
        assertEq(registry.appointerOf(AGENT_1), david);
        assertEq(registry.appointerOf(AGENT_2), bob);

        // Anyone can clean it
        vm.expectEmit(true, true, true, true, address(registry));
        emit AgentAppointed(david, address(0));
        vm.expectEmit(true, true, true, true, address(registry));
        emit PublicKeySet(david, bytes32(0));
        vm.expectEmit(true, true, true, true, address(registry));
        emit PublicKeySet(carol, bytes32(0));
        vm.expectEmit(true, true, true, true, address(registry));
        emit AgentAppointed(bob, address(0));
        vm.prank(address(0x9999));
        registry.removeUnused();

        _assertForgotten(david);
        _assertForgotten(carol);
        _assertForgotten(bob);
        assertEq(registry.appointerOf(AGENT_1), address(0), "The agent of david is free");
        assertEq(registry.appointerOf(AGENT_2), address(0), "The agent of bob is free");

        // The listed signers keep what they registered
        address[] memory registered = registry.getRegisteredAccounts();
        assertEq(registered.length, 1);
        assertEq(registered[0], alice);
        (, bytes32 publicKey) = registry.accounts(alice);
        assertEq(publicKey, bytes32(uint256(1)));

        // Nothing is left to clean
        vm.recordLogs();
        registry.removeUnused();
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function test_ShouldAppointTheAgentOfASignerThatLeft() public {
        SignerList signerList = _newCouncil();

        vm.prank(david);
        registry.appointAgent(AGENT_1);
        vm.prank(AGENT_1);
        registry.setPublicKey(david, bytes32(uint256(4)));

        // While david is listed, the agent is his
        vm.prank(bob);
        vm.expectRevert(IEncryptionRegistry.AlreadyAppointed.selector);
        registry.appointAgent(AGENT_1);

        vm.prank(alice);
        signerList.removeSigners(_one(david));

        // david can no longer release the agent himself
        vm.prank(david);
        vm.expectRevert(IEncryptionRegistry.MustBeListed.selector);
        registry.appointAgent(david);

        // The agent is free for the listed signers, also before the list is cleaned
        vm.expectEmit(true, true, true, true, address(registry));
        emit AgentAppointed(david, address(0));
        vm.expectEmit(true, true, true, true, address(registry));
        emit PublicKeySet(david, bytes32(0));
        vm.expectEmit(true, true, true, true, address(registry));
        emit AgentAppointed(bob, AGENT_1);
        vm.prank(bob);
        registry.appointAgent(AGENT_1);

        assertEq(registry.appointerOf(AGENT_1), bob);
        assertEq(registry.getAppointedAgent(bob), AGENT_1);
        _assertForgotten(david);

        // The agent sets the public key of bob, and no longer the one of david
        vm.startPrank(AGENT_1);
        registry.setPublicKey(bob, bytes32(uint256(2)));
        vm.expectRevert(IEncryptionRegistry.MustBeListed.selector);
        registry.setPublicKey(david, bytes32(uint256(4)));
        vm.stopPrank();

        // If david is listed again, the agent stays with bob
        vm.prank(alice);
        signerList.addSigners(_one(david));
        assertEq(registry.appointerOf(AGENT_1), bob);
        _assertForgotten(david);
        vm.prank(AGENT_1);
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        registry.setPublicKey(david, bytes32(uint256(4)));
    }

    function test_ASignerThatIsListedAgainAfterTheCleanUpStartsAgain() public {
        SignerList signerList = _newCouncil();

        vm.prank(david);
        registry.appointAgent(AGENT_1);
        vm.prank(AGENT_1);
        registry.setPublicKey(david, bytes32(uint256(4)));

        vm.prank(alice);
        signerList.removeSigners(_one(david));
        registry.removeUnused();
        vm.prank(alice);
        signerList.addSigners(_one(david));

        // Nothing is left from before: no agent, no public key, and he is not on the list
        _assertForgotten(david);
        assertEq(registry.appointerOf(AGENT_1), address(0));
        assertEq(registry.getRegisteredAccounts().length, 0);
        vm.prank(AGENT_1);
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        registry.setPublicKey(david, bytes32(uint256(4)));

        // He registers again, with another agent
        vm.prank(david);
        registry.appointAgent(AGENT_2);
        assertEq(registry.appointerOf(AGENT_2), david);
        assertEq(registry.appointerOf(AGENT_1), address(0), "The first agent stays out");
        assertEq(registry.getRegisteredAccounts().length, 1);
        vm.prank(AGENT_1);
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        registry.setPublicKey(david, bytes32(uint256(4)));

        // And without an agent
        vm.startPrank(david);
        registry.appointAgent(david);
        registry.setOwnPublicKey(bytes32(uint256(44)));
        vm.stopPrank();
        assertEq(registry.appointerOf(AGENT_2), address(0));
        assertEq(registry.getAppointedAgent(david), david);
        assertEq(registry.getRegisteredAccounts().length, 1);
    }

    function test_ASignerThatIsListedAgainBeforeTheCleanUpCanReplaceItsAgent() public {
        SignerList signerList = _newCouncil();

        vm.prank(david);
        registry.appointAgent(AGENT_1);
        vm.prank(AGENT_1);
        registry.setPublicKey(david, bytes32(uint256(4)));

        // Adding signers cleans the list, when david is listed again
        vm.startPrank(alice);
        signerList.removeSigners(_one(david));
        signerList.addSigners(_one(david));
        vm.stopPrank();

        // He never revoked his agent
        assertEq(registry.appointerOf(AGENT_1), david);
        assertEq(registry.getAppointedAgent(david), AGENT_1);
        assertEq(registry.getRegisteredAccounts().length, 1);

        // Replacing it leaves nothing to the first one
        vm.prank(david);
        registry.appointAgent(AGENT_2);
        assertEq(registry.appointerOf(AGENT_1), address(0));
        assertEq(registry.appointerOf(AGENT_2), david);
        (address agent, bytes32 publicKey) = registry.accounts(david);
        assertEq(agent, AGENT_2);
        assertEq(publicKey, bytes32(0), "The key that the first agent registered is gone");
        vm.prank(AGENT_1);
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        registry.setPublicKey(david, bytes32(uint256(4)));
        assertEq(registry.getRegisteredAccounts().length, 1);
    }

    function test_AnAgentThatBecomesASignerIsUnappointed() public {
        SignerList signerList = _newCouncil();

        vm.prank(david);
        registry.appointAgent(AGENT_1);
        vm.prank(AGENT_1);
        registry.setPublicKey(david, bytes32(uint256(4)));

        // A signer only votes for itself, so the appointment ends
        vm.expectEmit(true, true, true, true, address(registry));
        emit AgentAppointed(david, address(0));
        vm.expectEmit(true, true, true, true, address(registry));
        emit PublicKeySet(david, bytes32(0));
        vm.prank(alice);
        signerList.addSigners(_one(AGENT_1));

        _assertForgotten(david);
        assertEq(registry.appointerOf(AGENT_1), address(0));
        assertEq(registry.getRegisteredAccounts().length, 0, "david has nothing registered");

        // The former agent only acts for itself
        vm.startPrank(AGENT_1);
        vm.expectRevert(IEncryptionRegistry.MustBeAppointed.selector);
        registry.setPublicKey(david, bytes32(uint256(4)));
        registry.setOwnPublicKey(bytes32(uint256(11)));
        vm.stopPrank();

        // david registers his own key, or appoints someone else
        vm.startPrank(david);
        registry.setOwnPublicKey(bytes32(uint256(44)));
        vm.expectRevert(IEncryptionRegistry.AlreadyListed.selector);
        registry.appointAgent(AGENT_1);
        registry.appointAgent(AGENT_2);
        vm.stopPrank();
        assertEq(registry.appointerOf(AGENT_2), david);
        assertEq(registry.getRegisteredAccounts().length, 2);

        // Removing the former agent from the signers does not bring the appointment back
        vm.prank(alice);
        signerList.removeSigners(_one(AGENT_1));
        registry.removeUnused();
        assertEq(registry.appointerOf(AGENT_1), address(0));
        assertEq(registry.getAppointedAgent(david), AGENT_2);
    }

    function test_removeUnusedShouldUnappointTheAgentsThatAreSigners() public {
        SignerList signerList = _newCouncil();

        // A registry that the SignerList does not clean when signers are added
        EncryptionRegistry other = new EncryptionRegistry(signerList);
        vm.prank(david);
        other.appointAgent(AGENT_1);
        vm.prank(AGENT_1);
        other.setPublicKey(david, bytes32(uint256(4)));
        vm.prank(bob);
        other.appointAgent(AGENT_2);
        vm.prank(alice);
        signerList.addSigners(_one(AGENT_1));
        assertEq(other.appointerOf(AGENT_1), david);

        // Anyone can
        vm.expectEmit(true, true, true, true, address(other));
        emit AgentAppointed(david, address(0));
        vm.expectEmit(true, true, true, true, address(other));
        emit PublicKeySet(david, bytes32(0));
        vm.prank(address(0x9999));
        other.removeUnused();

        (address agent, bytes32 publicKey) = other.accounts(david);
        assertEq(agent, address(0));
        assertEq(publicKey, bytes32(0));
        assertEq(other.appointerOf(AGENT_1), address(0));
        assertEq(other.getAppointedAgent(david), david);
        // The agents that are not signers stay
        assertEq(other.appointerOf(AGENT_2), bob);
        assertEq(other.getRegisteredAccounts().length, 1);
        assertEq(other.accountList(0), bob);
    }

    /// @dev Nobody can encrypt for an address without a key. The recipients are the signers that have registered something, however the others lost what they had
    function test_ASignerThatLostItsRecordsIsNotARecipient() public {
        SignerList signerList = _newCouncil();
        vm.prank(alice);
        registry.setOwnPublicKey(bytes32(uint256(1)));
        vm.prank(david);
        registry.appointAgent(AGENT_1);
        vm.prank(AGENT_1);
        registry.setPublicKey(david, bytes32(uint256(4)));
        vm.prank(carol);
        registry.setOwnPublicKey(bytes32(uint256(3)));

        // Another signer appoints the agent of david, who has left. Carol takes his place on the list
        vm.prank(alice);
        signerList.removeSigners(_one(david));
        vm.prank(bob);
        registry.appointAgent(AGENT_1);
        address[] memory registered = registry.getRegisteredAccounts();
        assertEq(registered.length, 3);
        assertEq(registered[0], alice);
        assertEq(registered[1], carol);
        assertEq(registered[2], bob);

        // He comes back before any clean-up. The one of addSigners() finds that he is a signer
        vm.prank(alice);
        signerList.addSigners(_one(david));
        _assertRecipients(signerList, alice, carol, AGENT_1);
        vm.prank(david);
        registry.setOwnPublicKey(bytes32(uint256(44)));
        assertEq(signerList.getEncryptionAgents().length, 4);
        assertEq(signerList.getEncryptionAgents()[3], david);

        // The agent of bob becomes a signer
        vm.prank(alice);
        signerList.addSigners(_one(AGENT_1));
        _assertRecipients(signerList, alice, carol, david);
        vm.prank(AGENT_1);
        registry.setOwnPublicKey(bytes32(uint256(11)));
        assertEq(signerList.getEncryptionAgents().length, 4);
        assertEq(signerList.getEncryptionAgents()[3], AGENT_1);
    }

    function _assertRecipients(
        SignerList _list,
        address _a,
        address _b,
        address _c
    )
        internal
    {
        address[] memory recipients = _list.getEncryptionAgents();
        assertEq(recipients.length, 3);
        assertEq(recipients[0], _a);
        assertEq(recipients[1], _b);
        assertEq(recipients[2], _c);
    }

    /// @dev Whoever follows the events has to end up with what the registry returns, whatever the reason of the clean-up
    function test_TheEventsOfACleanUpMatchWhatItLeaves() public {
        SignerList signerList = _newCouncil();

        // One agent becomes a signer, one signer with an agent leaves, and carol has an agent and no public key
        vm.prank(david);
        registry.appointAgent(AGENT_1);
        vm.prank(AGENT_1);
        registry.setPublicKey(david, bytes32(uint256(4)));
        vm.prank(bob);
        registry.appointAgent(AGENT_2);
        vm.prank(AGENT_2);
        registry.setPublicKey(bob, bytes32(uint256(2)));
        vm.prank(carol);
        registry.appointAgent(address(0x7777));
        vm.prank(alice);
        registry.setOwnPublicKey(bytes32(uint256(1)));
        address[] memory added = new address[](2);
        (added[0], added[1]) = (AGENT_1, address(0x7777));

        for (uint256 i; i < 4; i++) {
            address who = [alice, bob, carol, david][i];
            (eventAgent[who], eventKey[who]) = registry.accounts(who);
        }
        vm.startPrank(alice);
        signerList.removeSigners(_one(bob));
        vm.recordLogs();
        signerList.addSigners(added);
        vm.stopPrank();

        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 count;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(registry)) continue;
            count++;
            (address who, bytes32 value) = abi.decode(logs[i].data, (address, bytes32));
            if (logs[i].topics[0] == keccak256("PublicKeySet(address,bytes32)")) {
                eventKey[who] = value;
            } else {
                assertEq(logs[i].topics[0], keccak256("AgentAppointed(address,address)"));
                eventAgent[who] = address(uint160(uint256(value)));
            }
        }
        assertEq(count, 5, "Two for david, two for bob, and one for carol, who had no key");
        for (uint256 i; i < 4; i++) {
            address who = [alice, bob, carol, david][i];
            (address agent, bytes32 publicKey) = registry.accounts(who);
            assertEq(agent, eventAgent[who]);
            assertEq(publicKey, eventKey[who]);
            assertEq(publicKey, who == alice ? bytes32(uint256(1)) : bytes32(0));
        }
    }

    function test_ShouldRegisterEachAccountOnce() public {
        _newCouncil();

        vm.startPrank(david);
        registry.appointAgent(AGENT_1);
        registry.appointAgent(AGENT_2);
        registry.appointAgent(david);
        registry.setOwnPublicKey(bytes32(uint256(4)));
        registry.appointAgent(AGENT_1);
        vm.stopPrank();
        vm.prank(AGENT_1);
        registry.setPublicKey(david, bytes32(uint256(44)));

        address[] memory registered = registry.getRegisteredAccounts();
        assertEq(registered.length, 1);
        assertEq(registered[0], david);
        assertEq(registry.appointerOf(AGENT_2), address(0));
    }

    /// @dev mock function for test_TheConstructorShouldRevertIfInvalidAddressList()
    function supportsInterface(bytes4) public pure returns (bool) {
        return false;
    }

    // Internal helpers

    function skipAppointedWallet(address appointedAgent) internal view returns (bool) {
        // Avoid fuzz tests overflowing
        if (appointedAgent >= address(uint160(0xFFFfFFfFfFFffFFfFFFffffFfFfFffFFfFFFFF00))) {
            return true;
        }

        if (
            appointedAgent == address(0) || appointedAgent == alice || appointedAgent == bob
                || appointedAgent == carol || appointedAgent == david
                || Address.isContract(appointedAgent)
        ) return true;

        appointedAgent = address(uint160(appointedAgent) + 10);

        if (
            appointedAgent == address(0) || appointedAgent == alice || appointedAgent == bob
                || appointedAgent == carol || appointedAgent == david
                || Address.isContract(appointedAgent)
        ) return true;

        appointedAgent = address(uint160(appointedAgent) + 10);

        if (
            appointedAgent == address(0) || appointedAgent == alice || appointedAgent == bob
                || appointedAgent == carol || appointedAgent == david
                || Address.isContract(appointedAgent)
        ) return true;

        appointedAgent = address(uint160(appointedAgent) + 10);

        if (
            appointedAgent == address(0) || appointedAgent == alice || appointedAgent == bob
                || appointedAgent == carol || appointedAgent == david
                || Address.isContract(appointedAgent)
        ) return true;

        return false;
    }
}
