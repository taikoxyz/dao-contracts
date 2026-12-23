// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EmergencyMultisig } from "../src/EmergencyMultisig.sol";
import {
    SignerList,
    UPDATE_SIGNER_LIST_PERMISSION_ID,
    UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID
} from "../src/SignerList.sol";
import { EmergencyMultisigPluginSetup } from "../src/setup/EmergencyMultisigPluginSetup.sol";
import { AragonTest } from "./base/AragonTest.sol";
import { DaoBuilder } from "./helpers/DaoBuilder.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";
import { PermissionLib } from "@aragon/osx/core/permission/PermissionLib.sol";
import { IPluginSetup } from "@aragon/osx/framework/plugin/setup/PluginSetup.sol";
import { ERC1967Proxy } from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract EmergencyMultisigPluginSetupTest is AragonTest {
    EmergencyMultisigPluginSetup public pluginSetup;
    address immutable daoBase = address(new DAO());
    address immutable signerListBase = address(new SignerList());
    DAO dao;

    // Recycled installation parameters
    EmergencyMultisig.MultisigSettings eMultisigSettings;
    address[] signers;
    SignerList signerList;

    function setUp() public {
        DaoBuilder builder = new DaoBuilder();
        (dao,,,,, signerList,,) = builder.withMultisigMember(alice).withMultisigMember(bob)
            .withMultisigMember(carol).withMultisigMember(david).build();

        pluginSetup = new EmergencyMultisigPluginSetup();

        // Default params
        eMultisigSettings = EmergencyMultisig.MultisigSettings({
            onlyListed: true,
            minApprovals: 3,
            signerList: signerList,
            proposalExpirationPeriod: 15 days
        });
    }

    function test_ShouldEncodeInstallationParameters_1() public view {
        // 1
        bytes memory output = pluginSetup.encodeInstallationParameters(eMultisigSettings);

        bytes memory expected = abi.encodePacked(
            hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000003000000000000000000000000",
            address(signerList),
            hex"000000000000000000000000000000000000000000000000000000000013c680"
        );
        assertEq(output, expected, "Incorrect encoded bytes");
    }

    function test_ShouldEncodeInstallationParameters_2() public {
        // 2
        signers = new address[](2);
        signers[0] = alice;
        signers[1] = bob;
        signerList = SignerList(
            createProxyAndCall(
                signerListBase, abi.encodeCall(SignerList.initialize, (IDAO(dao), signers))
            )
        );

        eMultisigSettings = EmergencyMultisig.MultisigSettings({
            onlyListed: true,
            minApprovals: 1,
            signerList: signerList,
            proposalExpirationPeriod: 17 days
        });

        bytes memory output = pluginSetup.encodeInstallationParameters(eMultisigSettings);
        bytes memory expected = abi.encodePacked(
            hex"00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001000000000000000000000000",
            address(signerList),
            hex"0000000000000000000000000000000000000000000000000000000000166980"
        );
        assertEq(output, expected, "Incorrect encoded bytes");
    }

    function test_ShouldDecodeInstallationParameters_1() public view {
        // 1
        bytes memory installationParams =
            pluginSetup.encodeInstallationParameters(eMultisigSettings);

        // Decode
        (EmergencyMultisig.MultisigSettings memory outSettings) =
            pluginSetup.decodeInstallationParameters(installationParams);

        assertEq(outSettings.onlyListed, true, "Should be true");
        assertEq(outSettings.minApprovals, 3, "Should be 3");
        assertEq(address(outSettings.signerList), address(signerList), "Incorrect signer list");
    }

    function test_ShouldDecodeInstallationParameters_2() public {
        // 2

        signers = new address[](2);
        signers[0] = alice;
        signers[1] = bob;
        signerList = SignerList(
            createProxyAndCall(
                signerListBase, abi.encodeCall(SignerList.initialize, (IDAO(dao), signers))
            )
        );

        eMultisigSettings = EmergencyMultisig.MultisigSettings({
            onlyListed: false,
            minApprovals: 1,
            signerList: signerList,
            proposalExpirationPeriod: 5 days
        });

        bytes memory installationParams =
            pluginSetup.encodeInstallationParameters(eMultisigSettings);

        // Decode
        (EmergencyMultisig.MultisigSettings memory outSettings) =
            pluginSetup.decodeInstallationParameters(installationParams);

        assertEq(outSettings.onlyListed, false, "Should be false");
        assertEq(outSettings.minApprovals, 1, "Should be 1");
        assertEq(address(outSettings.signerList), address(signerList), "Incorrect signer list");
    }

    function test_PrepareInstallationReturnsTheProperPermissions() public {
        bytes memory installationParams =
            pluginSetup.encodeInstallationParameters(eMultisigSettings);

        (address _plugin, IPluginSetup.PreparedSetupData memory _preparedSetupData) =
            pluginSetup.prepareInstallation(address(dao), installationParams);

        assertEq(_plugin != address(0), true, "Plugin address should not be zero");
        assertEq(_preparedSetupData.helpers.length, 0, "Zero helpers expected");
        assertEq(
            _preparedSetupData.permissions.length,
            2, // permissions
            "Incorrect permission length"
        );
        // 1
        assertEq(
            uint256(_preparedSetupData.permissions[0].operation),
            uint256(PermissionLib.Operation.Grant),
            "Incorrect operation"
        );
        assertEq(_preparedSetupData.permissions[0].where, _plugin, "Incorrect where");
        assertEq(_preparedSetupData.permissions[0].who, address(dao), "Incorrect who");
        assertEq(_preparedSetupData.permissions[0].condition, address(0), "Incorrect condition");
        assertEq(
            _preparedSetupData.permissions[0].permissionId,
            keccak256("UPDATE_MULTISIG_SETTINGS_PERMISSION"),
            "Incorrect permission id"
        );
        // 2
        assertEq(_preparedSetupData.permissions[1].where, _plugin, "Incorrect where");
        assertEq(_preparedSetupData.permissions[1].who, address(dao), "Incorrect who");
        assertEq(_preparedSetupData.permissions[1].condition, address(0), "Incorrect condition");
        assertEq(
            _preparedSetupData.permissions[1].permissionId,
            keccak256("UPGRADE_PLUGIN_PERMISSION"),
            "Incorrect permission id"
        );
    }

    function test_PrepareUninstallationReturnsTheProperPermissions_1() public {
        // Prepare a dummy install
        bytes memory installationParams =
            pluginSetup.encodeInstallationParameters(eMultisigSettings);

        (address _dummyPlugin, IPluginSetup.PreparedSetupData memory _preparedSetupData) =
            pluginSetup.prepareInstallation(address(dao), installationParams);

        EmergencyMultisigPluginSetup.SetupPayload memory _payload = IPluginSetup.SetupPayload({
            plugin: _dummyPlugin, currentHelpers: _preparedSetupData.helpers, data: hex""
        });

        // Check uninstall
        PermissionLib.MultiTargetPermission[] memory _permissionChanges =
            pluginSetup.prepareUninstallation(address(dao), _payload);

        assertEq(_permissionChanges.length, 2, "Incorrect permission changes length");
        // 1
        assertEq(
            uint256(_permissionChanges[0].operation),
            uint256(PermissionLib.Operation.Revoke),
            "Incorrect operation"
        );
        assertEq(_permissionChanges[0].where, _dummyPlugin);
        assertEq(_permissionChanges[0].who, address(dao));
        assertEq(_permissionChanges[0].condition, address(0));
        assertEq(
            _permissionChanges[0].permissionId, keccak256("UPDATE_MULTISIG_SETTINGS_PERMISSION")
        );
        // 2
        assertEq(
            uint256(_permissionChanges[1].operation),
            uint256(PermissionLib.Operation.Revoke),
            "Incorrect operation"
        );
        assertEq(_permissionChanges[1].where, _dummyPlugin);
        assertEq(_permissionChanges[1].who, address(dao));
        assertEq(_permissionChanges[1].condition, address(0));
        assertEq(_permissionChanges[1].permissionId, keccak256("UPGRADE_PLUGIN_PERMISSION"));
    }

    function test_ImplementationIsNotEmpty() public view {
        assertEq(pluginSetup.implementation() != address(0), true);
    }

    // HELPERS
    function createProxyAndCall(address _logic, bytes memory _data) private returns (address) {
        return address(new ERC1967Proxy(_logic, _data));
    }
}
