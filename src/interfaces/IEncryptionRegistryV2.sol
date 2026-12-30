// SPDX-License-Identifier: AGPL-3.0-or-later

pragma solidity ^0.8.17;

import { EncryptionRegistry } from "../EncryptionRegistry.sol";
import { IEncryptionRegistry } from "./IEncryptionRegistry.sol";

interface IEncryptionRegistryV2 is IEncryptionRegistry {
    /// @notice Emitted when the ML-KEM-768 key of an account is defined, or erased (empty) by EncryptionRegistryV2.removeUnused(), or because someone else appoints the agent of an account that is no longer listed
    /// @dev Not when the account changes its agent: AgentAppointed means that its keys are erased too
    event PqPublicKeySet(address account, bytes publicKey);

    /// @notice Emitted when the DAO starts, extends or ends (zero) the requirement of post-quantum seats
    event PqRequired(uint64 until);

    /// @notice Emitted for each seat that can vote while the requirement lasts
    event PqSeatApproved(address indexed member, uint64 until);

    /// @notice Raised when the caller is not the DAO
    error OnlyDao();

    /// @notice Raised when the SignerList is using another registry
    error NotInUse();

    /// @notice Raised when there are accounts already
    error AlreadyImported();

    /// @notice Raised when the length of the key is not the one of an ML-KEM-768 encapsulation key
    error InvalidPqPublicKey();

    /// @notice Raised when the given date is not in the future or is too far away
    error InvalidRequirementPeriod();

    /// @notice Raised when the seats that could still vote would not be enough to pass a proposal
    error NotEnoughPqSeats(uint256 required, uint256 actual);

    /// @notice Raised when appointing an agent that an ECDSA key still controls, before the date until which the DAO requires post-quantum seats
    error MustBePostQuantum(address agent);

    /// @notice Raised when the transaction has too little gas to check the next seat
    error NotEnoughGas();

    /// @notice Registers the post-quantum public key of an account. Only its appointed agent, or the account itself if there is none.
    /// @param accountOwner The listed account that the key is for
    /// @param publicKey The ML-KEM-768 encapsulation key
    function setPqPublicKey(address accountOwner, bytes calldata publicKey) external;

    /// @notice Copies the appointments and the keys of the listed signers from the registry in use. Only the DAO, in the same proposal that switches the SignerList to this contract.
    /// @dev Except those of a signer whose agent is a signer too. See EncryptionRegistryV2.removeUnused()
    function importAccounts(EncryptionRegistry from) external;

    /// @notice Until the given date, only the seats of the given members can vote, and only those that are post-quantum when this is executed. Zero ends it. Only the DAO.
    /// @dev The DAO names the seats because the chain cannot tell who retired an ECDSA key: its owner, or whoever broke it. Each call replaces the previous list. The ones that are not ready are left out, and it reverts if too few remain.
    /// Approvals that were given before still count on the proposals that are open. A named member that is removed and added back in the meantime can still vote. Another call leaves it out.
    function requirePqUntil(uint64 until, address[] calldata members) external;

    /// @notice The date until which only post-quantum seats can vote. See isPqRequired().
    function pqRequiredUntil() external view returns (uint64);

    /// @notice How many times the DAO has called requirePqUntil(). A proposal can compare it, to stop if the list of seats is not the one that it was made with. The date does not tell, because a new list may keep it.
    function pqRound() external view returns (uint64);

    /// @notice Whether only the approved seats can vote at this time. Not after the date, and not if the DAO has replaced so many of them that fewer than minSignerListLength are still listed.
    function isPqRequired() external view returns (bool);

    /// @notice The ML-KEM-768 encapsulation key of an account, or empty
    function pqPublicKeyOf(address account) external view returns (bytes memory);

    /// @notice Whether the votes of a seat count at this time
    function canVote(address account) external view returns (bool);

    /// @notice Whether neither the listed account nor its appointed agent are controlled by ECDSA keys. This is what the DAO's approval of a seat checks.
    function isPqSeat(address account) external view returns (bool);

    /// @notice Whether ECDSA keys are enough to act as the given account, as far as this contract can tell. It cannot see which key or wallet replaced the first key of an EOA. A Safe with a module enabled counts as controlled. The fallback handlers of Safes are not checked, and people have to review them.
    function isEcdsaControlled(address account) external view returns (bool);
}
