// SPDX-License-Identifier: AGPL-3.0-or-later

pragma solidity ^0.8.17;

import { EmergencyMultisig } from "./EmergencyMultisig.sol";
import { EncryptionRegistry } from "./EncryptionRegistry.sol";
import { EncryptionRegistryV2 } from "./EncryptionRegistryV2.sol";
import { Multisig } from "./Multisig.sol";
import { OptimisticTokenVotingPlugin } from "./OptimisticTokenVotingPlugin.sol";
import { SignerList } from "./SignerList.sol";
import { StandardProposalCondition } from "./conditions/StandardProposalCondition.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";

/// @title UpgradeChecks
/// @notice Actions of a DAO proposal that replaces settings. They stop it if the DAO has changed, since the proposal was made, what it was made with. Otherwise it would undo that change, or leave settings that do not fit together. In that case, make the proposal again.
/// A proposal that has passed never expires, and anyone can execute it once it has waited. So this is not only about the days that it waits.
/// @dev It has no state and no owner, and only reads. All of them go before the actions that they protect, except requireSeats().
contract UpgradeChecks {
    /// @notice Raised when the SignerList has another registry or another minimum length
    error SignerListSettingsChanged();

    /// @notice Raised when the condition does not ask for exactly the duration that the multisig uses
    error ProposalDurationChanged();

    /// @notice Raised when the permission has been revoked, or only holds under a condition
    error PermissionChanged();

    /// @notice Raised when the DAO has set or ended the requirement of post-quantum seats
    error PqRequirementChanged();

    /// @notice Raised when the SignerList of the registry does not have exactly the members that the proposal was made with
    error MembersChanged();

    /// @notice Raised when the members that can vote are fewer than the approvals that one of the multisigs needs
    error NotEnoughSeats(uint256 required, uint256 actual);

    /// @notice SignerList.updateSettings() sets the registry and the minimum length together. For a proposal that only wants to change one of them.
    function requireSignerListSettings(
        SignerList _signerList,
        EncryptionRegistry _registry,
        uint16 _minSignerListLength
    )
        external
        view
    {
        (EncryptionRegistry _current, uint16 _currentMin) = _signerList.settings();
        if (_current != _registry || _currentMin != _minSignerListLength) {
            revert SignerListSettingsChanged();
        }
    }

    /// @notice The minimum duration of a StandardProposalCondition cannot be changed. If it were higher than the duration that the multisig uses, the multisig could not create proposals. If it were lower, it would not enforce what the DAO has decided.
    function requireDuration(
        Multisig _multisig,
        StandardProposalCondition _condition
    )
        external
        view
    {
        (,, uint32 _duration,,) = _multisig.multisigSettings();
        if (!_accepts(_condition, _duration) || _accepts(_condition, _duration - 1)) {
            revert ProposalDurationChanged();
        }
    }

    /// @notice For a proposal that revokes a permission and grants it again with a condition. If the DAO has revoked it in the meantime, it must not come back.
    /// @dev The empty call data stands for a call that a condition does not know. StandardProposalCondition rejects it.
    function requirePermission(
        IDAO _dao,
        address _where,
        address _who,
        bytes32 _permissionId
    )
        external
        view
    {
        if (!_dao.hasPermission(_where, _who, _permissionId, "")) revert PermissionChanged();
    }

    /// @notice EncryptionRegistryV2.requirePqUntil() replaces the previous list of seats. For a proposal that calls it.
    /// @param _round What EncryptionRegistryV2.pqRound() returns when the proposal is made
    function requirePqRound(EncryptionRegistryV2 _registry, uint64 _round) external view {
        if (_registry.pqRound() != _round) revert PqRequirementChanged();
    }

    /// @notice EncryptionRegistryV2.requirePqUntil() does not know who is missing in its list. If the DAO added or replaced a member while the proposal waited, the new one could not vote until the DAO named it or the requirement ended. For a proposal that calls it.
    /// @dev If the same proposal adds or removes members, this goes after those actions, and expects the result of them.
    /// @param _members All of them, also the ones that the proposal leaves out on purpose. A repeated one counts once.
    function requireMembers(
        EncryptionRegistryV2 _registry,
        address[] calldata _members
    )
        external
        view
    {
        SignerList _signerList = _registry.signerList();
        uint256 _count;
        for (uint256 i = 0; i < _members.length; i++) {
            if (!_signerList.isListed(_members[i])) revert MembersChanged();
            if (_isFirst(_members, i)) _count++;
        }
        if (_count != _signerList.addresslistLength()) revert MembersChanged();
    }

    /// @notice After EncryptionRegistryV2.requirePqUntil(), in the same proposal. The registry only ensures minSignerListLength seats, and does not know the multisigs. If one of them needed more approvals than there are seats, it could not pass anything until the requirement ends. If both did, nothing could correct it.
    /// @param _members The ones that the proposal names. A repeated one counts once, as in the registry.
    function requireSeats(
        EncryptionRegistryV2 _registry,
        address[] calldata _members,
        Multisig _multisig,
        EmergencyMultisig _emergencyMultisig
    )
        external
        view
    {
        SignerList _signerList = _registry.signerList();
        uint256 _seats;
        for (uint256 i = 0; i < _members.length; i++) {
            if (!_isFirst(_members, i)) continue;
            if (_signerList.isListed(_members[i]) && _registry.canVote(_members[i])) _seats++;
        }

        (, uint16 _standard,,,) = _multisig.multisigSettings();
        (, uint16 _emergency,,) = _emergencyMultisig.multisigSettings();
        uint256 _needed = _standard > _emergency ? _standard : _emergency;
        if (_seats < _needed) revert NotEnoughSeats(_needed, _seats);
    }

    /// @dev Whether the account at this position is not on the list before it
    function _isFirst(
        address[] calldata _accounts,
        uint256 _index
    )
        internal
        pure
        returns (bool)
    {
        uint256 _first;
        while (_accounts[_first] != _accounts[_index]) _first++;
        return _first == _index;
    }

    /// @dev The condition does not tell its minimum, so this asks for a proposal with the given duration
    function _accepts(
        StandardProposalCondition _condition,
        uint64 _duration
    )
        internal
        view
        returns (bool)
    {
        return _condition.isGranted(
            address(0),
            address(0),
            0,
            abi.encodeCall(
                OptimisticTokenVotingPlugin.createProposal, ("", new IDAO.Action[](0), 0, _duration)
            )
        );
    }
}
