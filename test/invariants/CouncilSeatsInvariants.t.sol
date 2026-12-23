// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EncryptionRegistry } from "../../src/EncryptionRegistry.sol";
import {
    SignerList,
    UPDATE_SIGNER_LIST_PERMISSION_ID,
    UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID
} from "../../src/SignerList.sol";
import { AragonTest } from "../base/AragonTest.sol";
import { DaoBuilder } from "../helpers/DaoBuilder.sol";
import { DAO } from "@aragon/osx/core/dao/DAO.sol";
import { Test } from "forge-std/Test.sol";

/// @notice Everything that the DAO, the signers, their agents and anyone else can do to the list of
/// signers and to the registry, in any order. Calls that revert are fine.
contract CouncilHandler is Test {
    SignerList signerList;
    EncryptionRegistry registry;
    address admin;
    address[] public pool;

    /// @dev How many times each case happened
    mapping(string => uint256) public count;

    constructor(
        SignerList _signerList,
        EncryptionRegistry _registry,
        address _admin,
        address[] memory _pool
    ) {
        (signerList, registry, admin, pool) = (_signerList, _registry, _admin, _pool);
    }

    function poolLength() external view returns (uint256) {
        return pool.length;
    }

    function addSigner(uint256 _who) external {
        address who = _pick(_who);
        bool agentOfASigner = signerList.isListed(registry.appointerOf(who));
        if (!_call("addSigner", admin, address(signerList), _listCall(true, who))) return;
        if (agentOfASigner) count["agentBecomesSigner"]++;
        // The SignerList has cleaned the registry
        _assertClean();
    }

    function removeSigner(uint256 _who) external {
        _call("removeSigner", admin, address(signerList), _listCall(false, _pick(_who)));
    }

    /// @dev Mostly from a signer to an address that is not one, so that it often succeeds
    function appoint(uint256 _from, uint256 _agent) external {
        for (uint256 i; i < 4 && !signerList.isListed(_pick(_from)); i++) {
            _from = _next(_from);
        }
        for (uint256 i; i < 4 && signerList.isListed(_pick(_agent)); i++) {
            _agent = _next(_agent);
        }
        address previous = registry.appointerOf(_pick(_agent));
        bool free = previous != address(0) && !signerList.isListed(previous);
        bytes memory call = abi.encodeCall(registry.appointAgent, (_pick(_agent)));
        if (!_call("appoint", _pick(_from), address(registry), call)) return;
        if (!free) return;
        count["agentOfASignerThatLeft"]++;
        _assertForgotten(previous);
    }

    function unappoint(uint256 _from, bool _withZero) external {
        address from = _pick(_from);
        bytes memory call = abi.encodeCall(registry.appointAgent, (_withZero ? address(0) : from));
        (address agent,) = registry.accounts(from);
        if (_call("call", from, address(registry), call) && agent != address(0)) {
            count["unappoint"]++;
        }
    }

    function setOwnPublicKey(uint256 _from, bytes32 _key) external {
        bytes memory call = abi.encodeCall(registry.setOwnPublicKey, (_key));
        _call("setOwnPublicKey", _pick(_from), address(registry), call);
    }

    /// @dev Mostly by the agent of the account
    function setPublicKey(uint256 _from, uint256 _account, bytes32 _key) external {
        address account = _pick(_account);
        (address agent,) = registry.accounts(account);
        address from = agent != address(0) && _from % 4 != 0 ? agent : _pick(_from);
        bytes memory call = abi.encodeCall(registry.setPublicKey, (account, _key));
        _call("setPublicKey", from, address(registry), call);
    }

    function clean(uint256 _from) external {
        for (uint256 i; i < pool.length; i++) {
            (address agent, bytes32 key) = registry.accounts(pool[i]);
            if (signerList.isListed(pool[i]) || (agent == address(0) && key == 0)) continue;
            count["forgotten"]++;
            break;
        }
        _call("clean", _pick(_from), address(registry), abi.encodeCall(registry.removeUnused, ()));
        _assertClean();
    }

    /// @dev What removeUnused() leaves, whoever calls it
    function _assertClean() internal {
        for (uint256 i; i < pool.length; i++) {
            if (!signerList.isListed(pool[i])) _assertForgotten(pool[i]);
            address appointer = registry.appointerOf(pool[i]);
            assertTrue(
                appointer == address(0) || signerList.isListed(appointer),
                "An agent of someone who left"
            );
        }
    }

    function _assertForgotten(address _account) internal {
        (address agent, bytes32 key) = registry.accounts(_account);
        assertEq(agent, address(0), "Someone who left has an agent");
        assertEq(key, bytes32(0), "Someone who left has a public key");
    }

    function _call(
        string memory _name,
        address _from,
        address _to,
        bytes memory _data
    )
        internal
        returns (bool ok)
    {
        vm.prank(_from);
        (ok,) = _to.call(_data);
        if (ok) count[_name]++;
        // The multisigs take the list of the block before
        vm.roll(block.number + 1);
    }

    function _listCall(bool _add, address _who) internal view returns (bytes memory) {
        address[] memory list = new address[](1);
        list[0] = _who;
        return _add
            ? abi.encodeCall(signerList.addSigners, (list))
            : abi.encodeCall(signerList.removeSigners, (list));
    }

    function _next(uint256 _seed) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(_seed)));
    }

    function _pick(uint256 _seed) internal view returns (address) {
        return pool[_seed % pool.length];
    }
}

contract CouncilSeatsInvariants is AragonTest {
    SignerList signerList;
    EncryptionRegistry registry;
    CouncilHandler handler;

    function setUp() public virtual {
        DAO dao;
        DaoBuilder builder = new DaoBuilder().withMultisigMember(alice).withMultisigMember(bob)
            .withMultisigMember(carol).withMultisigMember(david);
        (dao,,,,, signerList, registry,) = builder.build();

        // alice manages the signers, as the DAO would. They can be removed down to one
        vm.startPrank(alice);
        dao.grant(address(signerList), alice, UPDATE_SIGNER_LIST_PERMISSION_ID);
        dao.grant(address(signerList), alice, UPDATE_SIGNER_LIST_SETTINGS_PERMISSION_ID);
        signerList.updateSettings(SignerList.Settings(registry, 1));
        vm.stopPrank();

        address[] memory pool = new address[](10);
        (pool[0], pool[1], pool[2], pool[3]) = (alice, bob, carol, david);
        for (uint256 i = 4; i < pool.length; i++) {
            pool[i] = address(uint160(0x9000 + i));
        }
        handler = new CouncilHandler(signerList, registry, alice, pool);
        vm.roll(block.number + 1);

        targetContract(address(handler));
    }

    /// forge-config: default.invariant.runs = 48
    /// forge-config: default.invariant.depth = 80
    function invariant_EachSeatHasOneVoter() public virtual {
        _check();
    }

    /// @dev Makes sure that the cases that matter are reached, and not only calls that revert
    function test_TheHandlerReachesEveryCase() public {
        uint256 seed = 1;
        for (uint256 i; i < 1500; i++) {
            seed = uint256(keccak256(abi.encode(seed)));
            step(seed);
            if (i % 5 == 0) _check();
        }
        _check();

        string[10] memory all = [
            "addSigner",
            "removeSigner",
            "appoint",
            "unappoint",
            "setOwnPublicKey",
            "setPublicKey",
            "clean",
            "forgotten",
            "agentBecomesSigner",
            "agentOfASignerThatLeft"
        ];
        for (uint256 i; i < all.length; i++) {
            assertGt(handler.count(all[i]), 0, all[i]);
        }
    }

    function step(uint256 _seed) internal {
        uint256 a = _seed >> 16;
        uint256 b = _seed >> 80;
        uint256 kind = _seed % 12;
        if (kind < 3) handler.appoint(a, b);
        else if (kind == 3) handler.unappoint(a, b % 2 == 0);
        else if (kind == 4) handler.setOwnPublicKey(a, bytes32(_seed));
        else if (kind < 7) handler.setPublicKey(a, b, bytes32(_seed));
        else if (kind < 9) handler.addSigner(a);
        else if (kind < 11) handler.removeSigner(a);
        else handler.clean(a);
    }

    function _check() internal {
        uint256 length = handler.poolLength();
        address[] memory registered = registry.getRegisteredAccounts();
        uint256 voters;

        for (uint256 i; i < length; i++) {
            address who = handler.pool(i);
            (address itsAgent, bytes32 key) = registry.accounts(who);
            address appointer = registry.appointerOf(who);

            // Accounts and agents point to each other
            if (itsAgent != address(0)) {
                assertEq(registry.appointerOf(itsAgent), who, "The agent stands for someone else");
            }
            if (appointer != address(0)) {
                (address back,) = registry.accounts(appointer);
                assertEq(back, who, "The account has another agent");
            }

            // Whoever has an agent or a public key is on the list, where a clean-up finds it
            if (itsAgent != address(0) || key != 0) {
                assertTrue(_contains(registered, who), "Not on the list of accounts");
            }

            // An agent is never a signer: a signer only votes for itself
            if (signerList.isListed(who)) {
                assertFalse(signerList.isListed(itsAgent), "An agent has a seat of its own");
            }

            // What the multisigs ask, for a proposal created now
            (address owner, address voter) =
                signerList.resolveEncryptionAccountAtBlock(who, block.number - 1);
            if (owner != address(0) && voter == who) {
                voters++;
                assertTrue(signerList.isListed(owner), "It votes for someone who is not a signer");
                assertEq(itsVoter(owner), who, "It votes for a seat that is not its own");
            }
            assertEq(
                signerList.isListedOrAppointedByListed(who),
                signerList.isListed(who) || signerList.isListed(appointer),
                "Who can create proposals"
            );

            // Each signer has someone who votes for it: itself or its agent
            if (!signerList.isListed(who)) continue;
            (owner, voter) =
                signerList.resolveEncryptionAccountAtBlock(itsVoter(who), block.number - 1);
            assertEq(owner, who, "The seat has no voter");
            assertEq(voter, itsVoter(who), "The seat has no voter");
        }
        assertEq(voters, signerList.addresslistLength(), "One voter for each seat");

        // No account is registered twice, and no recipient of the payloads is repeated
        for (uint256 i; i < registered.length; i++) {
            for (uint256 j; j < i; j++) {
                assertTrue(registered[i] != registered[j], "Registered twice");
            }
        }
        address[] memory recipients = signerList.getEncryptionAgents();
        for (uint256 i; i < recipients.length; i++) {
            assertTrue(recipients[i] != address(0), "An empty recipient");
            for (uint256 j; j < i; j++) {
                assertTrue(recipients[i] != recipients[j], "A recipient is repeated");
            }
        }
    }

    function itsVoter(address _signer) internal view returns (address) {
        (address agent,) = registry.accounts(_signer);
        return agent == address(0) ? _signer : agent;
    }

    function _contains(address[] memory _list, address _item) internal pure returns (bool) {
        for (uint256 i; i < _list.length; i++) {
            if (_list[i] == _item) return true;
        }
        return false;
    }
}
