// SPDX-License-Identifier: AGPL-3.0-or-later

pragma solidity ^0.8.17;

import { EncryptionRegistry } from "./EncryptionRegistry.sol";
import { Multisig } from "./Multisig.sol";
import { OptimisticTokenVotingPlugin } from "./OptimisticTokenVotingPlugin.sol";
import { SignerList } from "./SignerList.sol";
import { StandardProposalCondition } from "./conditions/StandardProposalCondition.sol";
import { IDAO } from "@aragon/osx/core/dao/IDAO.sol";

/// @title UpgradeChecks
/// @notice First actions of a DAO proposal that replaces settings. They stop it if the DAO has changed, since the proposal was made, what it was made with. Otherwise it would undo that change, or leave settings that do not fit together. In that case, make the proposal again.
/// @dev It has no state and no owner, and only reads.
contract UpgradeChecks {
    /// @notice Raised when the SignerList has another registry or another minimum length
    error SignerListSettingsChanged();

    /// @notice Raised when the condition does not ask for exactly the duration that the multisig uses
    error ProposalDurationChanged();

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
