// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EmergencyMultisig } from "../EmergencyMultisig.sol";
import { EncryptionRegistry } from "../EncryptionRegistry.sol";
import { Multisig } from "../Multisig.sol";
import { OptimisticTokenVotingPlugin } from "../OptimisticTokenVotingPlugin.sol";
import { SignerList, UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID } from "../SignerList.sol";
import { createProxyAndCall } from "../helpers/proxy.sol";
import { EmergencyMultisigPluginSetup } from "../setup/EmergencyMultisigPluginSetup.sol";
import { MultisigPluginSetup } from "../setup/MultisigPluginSetup.sol";
import { OptimisticTokenVotingPluginSetup } from "../setup/OptimisticTokenVotingPluginSetup.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { PermissionLib } from "@aragon/osx/core/permission/PermissionLib.sol";
import { DAOFactory } from "@aragon/osx/framework/dao/DAOFactory.sol";
import { PluginRepo } from "@aragon/osx/framework/plugin/repo/PluginRepo.sol";
import { PluginRepoFactory } from "@aragon/osx/framework/plugin/repo/PluginRepoFactory.sol";
import { IPluginSetup } from "@aragon/osx/framework/plugin/setup/IPluginSetup.sol";
import { PluginSetupProcessor } from "@aragon/osx/framework/plugin/setup/PluginSetupProcessor.sol";
import {
    PluginSetupRef,
    hashHelpers
} from "@aragon/osx/framework/plugin/setup/PluginSetupProcessorHelpers.sol";
import { GovernanceERC20 } from "@aragon/osx/token/ERC20/governance/GovernanceERC20.sol";
import {
    IVotesUpgradeable
} from "@openzeppelin/contracts-upgradeable/governance/utils/IVotesUpgradeable.sol";

contract TaikoDaoFactory {
    /// @notice The struct containing all the parameters to deploy the DAO
    /// @param tokenAddress The address of the IVotes compatible ERC20 token contract to use for the voting power
    /// @param taikoL1ContractAddress The contract where the status of the L1 can be retrieved
    /// @param taikoBridgeAddress The address of the bridge. NOTE: will be using the vault instead
    /// @param l2InactivityPeriod How many seconds until the lack of L2 blocks is considered as an inactive L2
    /// @param l2AggregationGracePeriod How many additional seconds will be allowed for L2 sourced vetoes to be relayed
    /// @param skipL2 Whether L2 votes should be ignored for vetoing
    /// @param minVetoRatio The minimum percentage of the effective token supply required to defeat a proposal
    /// @param minStdProposalDuration The amount of seconds that an optimistic proposal will last before it can (eventually) be executed
    /// @param minStdApprovals The number of approvals needed for a multisig proposal to be relayed to the optimistic voting phase
    /// @param minEmergencyApprovals The amount of approvals required for the super majority to be able to execute an emergency proposal on the DAO
    /// @param osxDaoFactory The address of the OSx DAO factory contract, used to retrieve the DAO implementation address
    /// @param pluginSetupProcessor The address of the OSx PluginSetupProcessor contract on the target chain
    /// @param pluginRepoFactory The address of the OSx PluginRepoFactory contract on the target chain
    /// @param multisigPluginSetup The address of the already deployed plugin setup for the standard multisig
    /// @param emergencyMultisigPluginSetup The address of the already deployed plugin setup for the emergency multisig
    /// @param optimisticTokenVotingPluginSetup The address of the already deployed plugin setup for the optimistic voting plugin
    /// @param multisigMembers The list of addresses to be defined as the initial multisig signers
    /// @param multisigExpirationPeriod How many seconds until a pending multisig proposal expires
    /// @param stdMultisigEnsDomain The subdomain to use as the ENS for the standard mulsitig plugin setup. Note: it must be unique and available.
    /// @param emergencyMultisigEnsDomain The subdomain to use as the ENS for the emergency multisig plugin setup. Note: it must be unique and available.
    /// @param optimisticTokenVotingEnsDomain The subdomain to use as the ENS for the optimistic voting plugin setup. Note: it must be unique and available.
    struct DeploymentSettings {
        // Taiko contract settings
        IVotesUpgradeable tokenAddress;
        address taikoL1ContractAddress;
        address taikoBridgeAddress;
        uint32 timelockPeriod;
        uint32 l2InactivityPeriod;
        uint32 l2AggregationGracePeriod;
        bool skipL2;
        // Voting settings
        uint32 minVetoRatio;
        uint32 minStdProposalDuration;
        uint16 minStdApprovals;
        uint16 minEmergencyApprovals;
        // OSx contracts
        address osxDaoFactory;
        PluginSetupProcessor pluginSetupProcessor;
        PluginRepoFactory pluginRepoFactory;
        // Plugin setup's
        MultisigPluginSetup multisigPluginSetup;
        EmergencyMultisigPluginSetup emergencyMultisigPluginSetup;
        OptimisticTokenVotingPluginSetup optimisticTokenVotingPluginSetup;
        // Multisig
        address[] multisigMembers;
        uint32 multisigExpirationPeriod;
        // ENS
        string stdMultisigEnsDomain;
        string emergencyMultisigEnsDomain;
        string optimisticTokenVotingEnsDomain;
    }

    struct Deployment {
        DAO dao;
        // Plugins
        Multisig multisigPlugin;
        EmergencyMultisig emergencyMultisigPlugin;
        OptimisticTokenVotingPlugin optimisticTokenVotingPlugin;
        // Helpers
        SignerList signerList;
        EncryptionRegistry encryptionRegistry;
        // Plugin repo's
        PluginRepo multisigPluginRepo;
        PluginRepo emergencyMultisigPluginRepo;
        PluginRepo optimisticTokenVotingPluginRepo;
    }

    /// @notice Thrown when attempting to call deployOnce() when the DAO is already deployed.
    error AlreadyDeployed();

    DeploymentSettings settings;
    Deployment deployment;

    /// @notice Initializes the factory and performs the full deployment. Values become read-only after that.
    /// @param _settings The settings of the one-time deployment.
    constructor(DeploymentSettings memory _settings) {
        settings = _settings;
    }

    function deployOnce() external {
        if (address(deployment.dao) != address(0)) revert AlreadyDeployed();

        IPluginSetup.PreparedSetupData memory preparedMultisigSetupData;
        IPluginSetup.PreparedSetupData memory preparedEmergencyMultisigSetupData;
        IPluginSetup.PreparedSetupData memory preparedOptimisticSetupData;

        // DEPLOY THE DAO (The factory is the interim owner)
        DAO dao = prepareDao();
        deployment.dao = dao;

        // DEPLOY THE SIGNER LIST AND THE ENCRYPTION REGISTRY
        (deployment.signerList, deployment.encryptionRegistry) =
            prepareSignerListAndEncryptionRegistry(dao);

        // DEPLOY THE PLUGINS
        (deployment.multisigPlugin, deployment.multisigPluginRepo, preparedMultisigSetupData) =
            prepareMultisig(dao, deployment.signerList);

        (
            deployment.emergencyMultisigPlugin,
            deployment.emergencyMultisigPluginRepo,
            preparedEmergencyMultisigSetupData
        ) = prepareEmergencyMultisig(dao, deployment.signerList);

        (
            deployment.optimisticTokenVotingPlugin,
            deployment.optimisticTokenVotingPluginRepo,
            preparedOptimisticSetupData
        ) =
            prepareOptimisticTokenVoting(
                dao, address(deployment.multisigPlugin), address(deployment.emergencyMultisigPlugin)
            );

        // APPLY THE INSTALLATIONS
        grantApplyInstallationPermissions(dao);

        applyPluginInstallation(
            dao,
            address(deployment.multisigPlugin),
            deployment.multisigPluginRepo,
            preparedMultisigSetupData
        );
        applyPluginInstallation(
            dao,
            address(deployment.emergencyMultisigPlugin),
            deployment.emergencyMultisigPluginRepo,
            preparedEmergencyMultisigSetupData
        );
        applyPluginInstallation(
            dao,
            address(deployment.optimisticTokenVotingPlugin),
            deployment.optimisticTokenVotingPluginRepo,
            preparedOptimisticSetupData
        );

        revokeApplyInstallationPermissions(dao);

        // REMOVE THIS CONTRACT AS OWNER
        revokeOwnerPermission(deployment.dao);
    }

    function prepareDao() internal returns (DAO dao) {
        address daoBase = DAOFactory(settings.osxDaoFactory).daoBase();

        dao = DAO(
            payable(createProxyAndCall(
                    address(daoBase),
                    abi.encodeCall(
                        DAO.initialize,
                        (
                            "", // Metadata URI
                            address(this), // initialOwner
                            address(0x0), // Trusted forwarder
                            "" // DAO URI
                        )
                    )
                ))
        );

        // Grant DAO all the needed permissions on itself
        PermissionLib.SingleTargetPermission[] memory items =
            new PermissionLib.SingleTargetPermission[](3);
        items[0] = PermissionLib.SingleTargetPermission(
            PermissionLib.Operation.Grant, address(dao), dao.ROOT_PERMISSION_ID()
        );
        items[1] = PermissionLib.SingleTargetPermission(
            PermissionLib.Operation.Grant, address(dao), dao.UPGRADE_DAO_PERMISSION_ID()
        );
        items[2] = PermissionLib.SingleTargetPermission(
            PermissionLib.Operation.Grant,
            address(dao),
            dao.REGISTER_STANDARD_CALLBACK_PERMISSION_ID()
        );

        dao.applySingleTargetPermissions(address(dao), items);
    }

    function prepareSignerListAndEncryptionRegistry(DAO dao)
        internal
        returns (SignerList signerList, EncryptionRegistry encryptionRegistry)
    {
        signerList = deploySignerListWithoutSettings(dao);
        encryptionRegistry = new EncryptionRegistry(signerList);

        // Link them together
        {
            // Grant temporary permission to update the settings
            dao.grant(address(signerList), address(this), UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID);

            signerList.updateSettings(
                SignerList.Settings(encryptionRegistry, uint16(settings.multisigMembers.length))
            );

            // Revoke the remporary permission
            dao.revoke(
                address(signerList), address(this), UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID
            );
        }

        // Make the DAO own the signers list
        dao.grant(address(signerList), address(dao), UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID);
    }

    function prepareMultisig(
        DAO dao,
        SignerList signerList
    )
        internal
        returns (Multisig, PluginRepo, IPluginSetup.PreparedSetupData memory)
    {
        // Publish repo
        PluginRepo pluginRepo = PluginRepoFactory(settings.pluginRepoFactory)
            .createPluginRepoWithFirstVersion(
                settings.stdMultisigEnsDomain,
                address(settings.multisigPluginSetup),
                address(dao),
                " ",
                " "
            );
        dao.grant(address(pluginRepo), address(dao), pluginRepo.MAINTAINER_PERMISSION_ID());
        // UPGRADE_REPO_PERMISSION_ID can be granted eventually

        bytes memory settingsData = settings.multisigPluginSetup
            .encodeInstallationParameters(
                Multisig.MultisigSettings(
                    true, // onlyListed
                    settings.minStdApprovals,
                    settings.minStdProposalDuration, // destination minDuration
                    signerList,
                    settings.multisigExpirationPeriod
                )
            );

        (address plugin, IPluginSetup.PreparedSetupData memory preparedSetupData) = settings.pluginSetupProcessor
            .prepareInstallation(
                address(dao),
                PluginSetupProcessor.PrepareInstallationParams(
                    PluginSetupRef(PluginRepo.Tag(1, 1), PluginRepo(pluginRepo)), settingsData
                )
            );

        return (Multisig(plugin), pluginRepo, preparedSetupData);
    }

    function prepareEmergencyMultisig(
        DAO dao,
        SignerList signerList
    )
        internal
        returns (EmergencyMultisig, PluginRepo, IPluginSetup.PreparedSetupData memory)
    {
        // Publish repo
        PluginRepo pluginRepo = PluginRepoFactory(settings.pluginRepoFactory)
            .createPluginRepoWithFirstVersion(
                settings.emergencyMultisigEnsDomain,
                address(settings.emergencyMultisigPluginSetup),
                address(dao),
                " ",
                " "
            );
        dao.grant(address(pluginRepo), address(dao), pluginRepo.MAINTAINER_PERMISSION_ID());
        // UPGRADE_REPO_PERMISSION_ID can be granted eventually

        bytes memory settingsData =
            settings.emergencyMultisigPluginSetup
                .encodeInstallationParameters(
                    EmergencyMultisig.MultisigSettings(
                        true, // onlyListed
                        settings.minEmergencyApprovals, // minAppovals
                        signerList,
                        settings.multisigExpirationPeriod
                    )
                );

        (address plugin, IPluginSetup.PreparedSetupData memory preparedSetupData) = settings.pluginSetupProcessor
            .prepareInstallation(
                address(dao),
                PluginSetupProcessor.PrepareInstallationParams(
                    PluginSetupRef(PluginRepo.Tag(1, 1), PluginRepo(pluginRepo)), settingsData
                )
            );

        return (EmergencyMultisig(plugin), pluginRepo, preparedSetupData);
    }

    function prepareOptimisticTokenVoting(
        DAO dao,
        address stdProposer,
        address emergencyProposer
    )
        internal
        returns (OptimisticTokenVotingPlugin, PluginRepo, IPluginSetup.PreparedSetupData memory)
    {
        // Publish repo
        PluginRepo pluginRepo = PluginRepoFactory(settings.pluginRepoFactory)
            .createPluginRepoWithFirstVersion(
                settings.optimisticTokenVotingEnsDomain,
                address(settings.optimisticTokenVotingPluginSetup),
                address(dao),
                " ",
                " "
            );
        dao.grant(address(pluginRepo), address(dao), pluginRepo.MAINTAINER_PERMISSION_ID());
        // UPGRADE_REPO_PERMISSION_ID can be granted eventually

        // Plugin settings
        bytes memory settingsData;
        {
            OptimisticTokenVotingPlugin.OptimisticGovernanceSettings memory votingSettings =
                OptimisticTokenVotingPlugin.OptimisticGovernanceSettings(
                    settings.minVetoRatio,
                    0, // minDuration (the condition contract will enforce it)
                    settings.timelockPeriod,
                    settings.l2InactivityPeriod,
                    settings.l2AggregationGracePeriod,
                    settings.skipL2
                );

            OptimisticTokenVotingPluginSetup.TokenSettings memory existingTokenSettings =
                OptimisticTokenVotingPluginSetup.TokenSettings(
                    address(settings.tokenAddress), "Taiko", "TKO"
                );
            GovernanceERC20.MintSettings memory unusedMintSettings =
                GovernanceERC20.MintSettings(new address[](0), new uint256[](0));

            settingsData = settings.optimisticTokenVotingPluginSetup
                .encodeInstallationParams(
                    OptimisticTokenVotingPluginSetup.InstallationParameters(
                        votingSettings,
                        existingTokenSettings,
                        unusedMintSettings,
                        settings.taikoL1ContractAddress,
                        settings.taikoBridgeAddress,
                        settings.minStdProposalDuration,
                        stdProposer,
                        emergencyProposer
                    )
                );
        }

        (address plugin, IPluginSetup.PreparedSetupData memory preparedSetupData) = settings.pluginSetupProcessor
            .prepareInstallation(
                address(dao),
                PluginSetupProcessor.PrepareInstallationParams(
                    PluginSetupRef(PluginRepo.Tag(1, 1), PluginRepo(pluginRepo)), settingsData
                )
            );

        return (OptimisticTokenVotingPlugin(plugin), pluginRepo, preparedSetupData);
    }

    function deploySignerListWithoutSettings(DAO dao) internal returns (SignerList helper) {
        helper = SignerList(
            createProxyAndCall(
                address(new SignerList()),
                abi.encodeCall(SignerList.initialize, (dao, settings.multisigMembers))
            )
        );
    }

    function applyPluginInstallation(
        DAO dao,
        address plugin,
        PluginRepo pluginRepo,
        IPluginSetup.PreparedSetupData memory preparedSetupData
    )
        internal
    {
        settings.pluginSetupProcessor
            .applyInstallation(
                address(dao),
                PluginSetupProcessor.ApplyInstallationParams(
                    PluginSetupRef(PluginRepo.Tag(1, 1), pluginRepo),
                    plugin,
                    preparedSetupData.permissions,
                    hashHelpers(preparedSetupData.helpers)
                )
            );
    }

    function grantApplyInstallationPermissions(DAO dao) internal {
        // The PSP can manage permissions on the new DAO
        dao.grant(address(dao), address(settings.pluginSetupProcessor), dao.ROOT_PERMISSION_ID());

        // This factory can call applyInstallation() on the PSP
        dao.grant(
            address(settings.pluginSetupProcessor),
            address(this),
            settings.pluginSetupProcessor.APPLY_INSTALLATION_PERMISSION_ID()
        );
    }

    function revokeApplyInstallationPermissions(DAO dao) internal {
        // Revoking the permission for the factory to call applyInstallation() on the PSP
        dao.revoke(
            address(settings.pluginSetupProcessor),
            address(this),
            settings.pluginSetupProcessor.APPLY_INSTALLATION_PERMISSION_ID()
        );

        // Revoke the PSP permission to manage permissions on the new DAO
        dao.revoke(address(dao), address(settings.pluginSetupProcessor), dao.ROOT_PERMISSION_ID());
    }

    function revokeOwnerPermission(DAO dao) internal {
        dao.revoke(address(dao), address(this), dao.ROOT_PERMISSION_ID());
    }

    // Getters

    function getSettings() external view returns (DeploymentSettings memory) {
        return settings;
    }

    function getDeployment() external view returns (Deployment memory) {
        return deployment;
    }
}
