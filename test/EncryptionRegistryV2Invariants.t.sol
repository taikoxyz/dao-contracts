// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.17;

import { EncryptionRegistry } from "../src/EncryptionRegistry.sol";
import { EncryptionRegistryV2 } from "../src/EncryptionRegistryV2.sol";
import { SignerList } from "../src/SignerList.sol";
import { PqCouncilTest } from "./base/PqCouncilTest.sol";
import { SafeMock } from "./mocks/WalletMocks.sol";
import { Test } from "forge-std/Test.sol";

contract OpenRegistryV2 is EncryptionRegistryV2 {
    constructor(SignerList _signerList) EncryptionRegistryV2(_signerList) { }

    function isApproved(address _member) external view returns (bool) {
        return pqApprovedRound[_member] == pqRound;
    }

    function isKeyAlive(address _account) external view returns (bool) {
        return _isEcdsaKeyAlive(_account);
    }

    function hasRecords(address _account) external view returns (bool) {
        return accounts[_account].appointedAgent != address(0) || accounts[_account].publicKey != 0
            || pqPublicKeys[_account].length != 0;
    }

    function recordsOf(address _account) external view returns (bytes32) {
        return keccak256(abi.encode(accounts[_account], pqPublicKeys[_account]));
    }
}

/// @notice Everything that members, agents, strangers and the DAO can do, in any order. Failed calls are fine.
contract CouncilHandler is Test {
    struct Kept {
        bytes32 records;
        address agent;
    }

    SignerList signerList;
    EncryptionRegistry v1;
    OpenRegistryV2 v2;
    address dao;
    address[] public pool;
    bytes migratedCode;

    mapping(string => uint256) public count;
    uint256 calls;
    bool together;
    mapping(address => bytes) initialCode;
    /// @dev The accounts that the DAO named the last time
    mapping(uint256 => mapping(address => bool)) named;
    bool suspended;
    uint64 until;
    /// @dev Whether the DAO has added signers while it used the first version, and nobody has called removeUnused() since then
    bool public missedSigners;
    /// @dev The last block in which each account, or its agent, registered something
    mapping(address => uint256) wroteAt;
    /// @dev The block of the last call
    uint256 callBlock;

    constructor(
        SignerList _signerList,
        EncryptionRegistry _v1,
        OpenRegistryV2 _v2,
        address[] memory _pool,
        bytes memory _code
    ) {
        (signerList, v1, v2, pool, migratedCode) = (_signerList, _v1, _v2, _pool, _code);
        dao = address(_signerList.dao());
        for (uint256 i; i < _pool.length; i++) {
            initialCode[_pool[i]] = _pool[i].code;
        }
    }

    function poolLength() external view returns (uint256) {
        return pool.length;
    }

    /// @dev Mostly a member and an account that is not one, so that it often succeeds
    function appoint(uint256 _from, uint256 _agent) external {
        for (uint256 i; i < 4 && !signerList.isListed(_pick(_from)); i++) {
            _from = _next(_from);
        }
        for (uint256 i; i < 4 && signerList.isListed(_pick(_agent)); i++) {
            _agent = _next(_agent);
        }
        bytes32 before = v2.recordsOf(_pick(_from));
        _call(
            block.timestamp < v2.pqRequiredUntil() && !v2.isPqRequired()
                ? "appointSuspended"
                : "appoint",
            _pick(_from),
            address(v2),
            abi.encodeCall(v2.appointAgent, (_pick(_agent)))
        );
        if (v2.recordsOf(_pick(_from)) != before) wroteAt[_pick(_from)] = callBlock;
    }

    function unappoint(uint256 _from) external {
        bytes32 before = v2.recordsOf(_pick(_from));
        _call("unappoint", _pick(_from), address(v2), abi.encodeCall(v2.appointAgent, (address(0))));
        if (v2.recordsOf(_pick(_from)) != before) wroteAt[_pick(_from)] = callBlock;
    }

    function setKey(uint256 _from, uint256 _member, bytes32 _key, bool _own) external {
        bytes memory call = _own
            ? abi.encodeCall(v2.setOwnPublicKey, (_key))
            : abi.encodeCall(v2.setPublicKey, (_pick(_member), _key));
        if (_call("key", _pick(_from), address(v2), call)) {
            wroteAt[_pick(_own ? _from : _member)] = callBlock;
        }
    }

    function setPqKey(uint256 _from, uint256 _member) external {
        bytes memory call = abi.encodeCall(v2.setPqPublicKey, (_pick(_member), new bytes(1184)));
        if (_call("pqKey", _pick(_from), address(v2), call)) wroteAt[_pick(_member)] = callBlock;
    }

    /// @dev One way only, as on the chain
    function migrate(uint256 _who) external {
        _migrate(_pick(_who));
    }

    /// @dev Someone who has not migrated takes the place of an account without a role. Otherwise all of them would have migrated soon
    function newcomer(uint256 _who) external {
        address who = _pick(_who);
        if (
            signerList.isListed(who) || v2.registeredAppointerOf(who) != address(0)
                || v2.isApproved(who)
        ) return;
        vm.etch(who, initialCode[who]);
        count["newcomer"]++;
    }

    /// @dev One, or sometimes two at once
    function addSigners(uint256 _who, uint256 _other) external {
        address[] memory list = _other % 4 == 0 ? new address[](2) : new address[](1);
        list[0] = _pick(_who);
        if (list.length == 2) {
            for (uint256 i; i < 4 && signerList.isListed(_pick(_other >> 2)); i++) {
                _other = _next(_other);
            }
            list[1] = _pick(_other >> 2);
        }
        bool[2] memory hadAgent;
        bool[2] memory wasAgent;
        bool[2] memory away;
        for (uint256 i; i < list.length; i++) {
            (address agent,) = v2.accounts(list[i]);
            hadAgent[i] = agent != address(0);
            wasAgent[i] = v2.registeredAppointerOf(list[i]) != address(0);
            // Within one block, a signer that is removed and added has not left
            away[i] = !signerList.isListedAtBlock(list[i], block.number - 1)
                && wroteAt[list[i]] != block.number;
        }
        Kept[] memory had = _recordsOfMembers();
        uint256 before = count["add"];
        _call("add", dao, address(signerList), abi.encodeCall(signerList.addSigners, (list)));
        if (count["add"] == before) return;
        (EncryptionRegistry current,) = signerList.settings();
        missedSigners = address(current) != address(v2);
        if (missedSigners) return;
        _assertKept(had);

        if (list.length == 2) count["addTwo"]++;
        for (uint256 i; i < list.length; i++) {
            if (wasAgent[i]) count["promote"]++;
            assertEq(v2.registeredAppointerOf(list[i]), address(0), "It is still an agent");
            if (!away[i]) {
                count["sameBlock"]++;
                continue;
            }
            if (hadAgent[i]) count["return"]++;
            assertFalse(v2.hasRecords(list[i]), "It has the records of a previous time");
        }
    }

    /// @dev A new member registers, and there is a clean-up in the same block
    function join(uint256 _who, uint256 _other, bool _cleans) external {
        for (uint256 i; i < 4 && signerList.isListed(_pick(_who)); i++) {
            _who = _next(_who);
        }
        together = true;
        this.addSigners(_who, 1);
        if (_other % 3 != 0) this.appoint(_who, _other);
        this.setKey(_who, _who, bytes32(_other), true);
        this.setPqKey(_who, _who);
        bool isNew = !signerList.isListedAtBlock(_pick(_who), block.number - 1);
        if (isNew && v2.hasRecords(_pick(_who))) count["join"]++;
        if (_cleans) this.clean(_who);
        else this.addSigners(_other >> 8, _other >> 16);
        together = false;
    }

    /// @dev Removes and adds a signer in the same block, or in the next one
    function rejoin(uint256 _who, bool _cleans, bool _waits) external {
        together = true;
        this.removeSigner(_who);
        if (_cleans) this.clean(_who);
        if (_waits) vm.roll(block.number + 1);
        this.addSigners(_who, 1);
        together = false;
    }

    function removeSigner(uint256 _who) external {
        _call(
            "remove",
            dao,
            address(signerList),
            abi.encodeCall(signerList.removeSigners, (_one(_who)))
        );
    }

    /// @param _names Bitmap of the accounts of the pool that the DAO names, listed or not
    /// @param _ready Whether the ones that it names and their agents have migrated before
    function requirePq(uint256 _period, uint256 _names, bool _ready) external {
        address[] memory list = new address[](pool.length);
        for (uint256 i; i < pool.length; i++) {
            if (_names & (1 << i) == 0) continue;
            list[i] = pool[i];
            if (!_ready) continue;
            _migrate(pool[i]);
            (address agent,) = v2.accounts(pool[i]);
            if (agent != address(0)) _migrate(agent);
        }
        uint64 date = uint64(block.timestamp + bound(_period, 0, 370 days));
        uint256 before = count["require"];
        _call("require", dao, address(v2), abi.encodeCall(v2.requirePqUntil, (date, list)));
        if (count["require"] == before) return;
        for (uint256 i; i < list.length; i++) {
            named[before + 1][list[i]] = true;
        }
    }

    function isNamed(address _member) external view returns (bool) {
        return named[count["require"]][_member];
    }

    function endRequirement() external {
        _call("end", dao, address(v2), abi.encodeCall(v2.requirePqUntil, (0, new address[](0))));
    }

    function useRegistry(bool _second, uint256 _minLength) external {
        EncryptionRegistry registry = _second ? EncryptionRegistry(address(v2)) : v1;
        uint16 minLength = uint16(bound(_minLength, 3, 5));
        bytes memory call =
            abi.encodeCall(signerList.updateSettings, (SignerList.Settings(registry, minLength)));
        _call(_second ? "second" : "first", dao, address(signerList), call);
    }

    function clean(uint256 _from) external {
        Kept[] memory had = _recordsOfMembers();
        _call("clean", _pick(_from), address(v2), abi.encodeCall(v2.removeUnused, ()));
        _assertKept(had);
        missedSigners = false;
        for (uint256 i; i < pool.length; i++) {
            assertTrue(
                signerList.isListed(pool[i]) || !v2.hasRecords(pool[i]), "It has left some records"
            );
        }
    }

    /// @dev What a clean-up must not touch: all that the members have, unless signers were added without the registry knowing
    function _recordsOfMembers() internal view returns (Kept[] memory list) {
        list = new Kept[](pool.length);
        for (uint256 i; i < pool.length && !missedSigners; i++) {
            if (!signerList.isListed(pool[i]) || !v2.hasRecords(pool[i])) continue;
            (address agent,) = v2.accounts(pool[i]);
            list[i] = Kept(v2.recordsOf(pool[i]), agent);
        }
    }

    function _assertKept(Kept[] memory _had) internal {
        for (uint256 i; i < pool.length; i++) {
            if (_had[i].records == 0 || _had[i].records == v2.recordsOf(pool[i])) continue;
            assertTrue(
                _had[i].agent != address(0) && signerList.isListed(_had[i].agent),
                "A member has lost what it had registered"
            );
            assertFalse(v2.hasRecords(pool[i]), "Its agent is a member, and something is left");
        }
    }

    function wait_(uint256 _seconds) external {
        vm.warp(block.timestamp + bound(_seconds, 1, 100 days));
    }

    function privileged(uint256 _from) external {
        vm.startPrank(_pick(_from));
        try v2.requirePqUntil(0, pool) {
            assertTrue(false, "Only the DAO can change the requirement");
        } catch { }
        try v2.importAccounts(v1) {
            assertTrue(false, "Only the DAO can import");
        } catch { }
        vm.stopPrank();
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
        callBlock = block.number;
        vm.prank(_from);
        (ok,) = _to.call(_data);
        if (ok) count[_name]++;
        // Sometimes the next one is in the same block
        if (!together && uint256(keccak256(abi.encode(calls++))) % 3 != 0) {
            vm.roll(block.number + 1);
        }
        if (v2.isPqRequired()) {
            count["required"]++;
            if (suspended && v2.pqRequiredUntil() == until) count["resumed"]++;
            suspended = false;
        } else if (block.timestamp < v2.pqRequiredUntil()) {
            count["suspended"]++;
            (suspended, until) = (true, v2.pqRequiredUntil());
        }
    }

    function _migrate(address _account) internal {
        vm.etch(_account, migratedCode);
    }

    function _next(uint256 _seed) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(_seed)));
    }

    function _pick(uint256 _seed) internal view returns (address) {
        return pool[_seed % pool.length];
    }

    function _one(uint256 _seed) internal view returns (address[] memory list) {
        list = new address[](1);
        list[0] = _pick(_seed);
    }
}

contract EncryptionRegistryV2Invariants is PqCouncilTest {
    CouncilHandler handler;
    OpenRegistryV2 open;

    function setUp() public override {
        super.setUp();
        open = new OpenRegistryV2(signerList);
        v2 = open;
        _switch();
        address[] memory pool = new address[](12);
        for (uint256 i; i < pool.length; i++) {
            pool[i] = i < 5 ? council[i] : address(uint160(0x9000 + i));
        }
        pool[5] = agent;
        // The handler can also turn this one into a wallet of another kind. It must not pass for one before
        pool[6] = address(new SafeMock(_one(address(0x111)), 1));
        handler = new CouncilHandler(signerList, v1, open, pool, address(emptyWallet).code);
        targetContract(address(handler));
    }

    /// forge-config: default.invariant.runs = 40
    /// forge-config: default.invariant.depth = 100
    function invariant_TheCouncilIsConsistent() public {
        _check();
    }

    /// @dev A call of its own, so that the memory that it uses is free again
    function step(uint256 _seed, bool _checks) external {
        uint256 a = _seed >> 16;
        uint256 b = _seed >> 80;
        uint256 kind = _seed % 19;
        if (kind < 3) handler.appoint(a, b);
        else if (kind == 3) handler.unappoint(a);
        else if (kind == 4) handler.setKey(a, b, bytes32(_seed), a % 2 == 0);
        else if (kind == 5) handler.setPqKey(a, b % 3 == 0 ? b : a);
        else if (kind == 6) handler.migrate(a);
        else if (kind == 7) handler.addSigners(a, b);
        else if (kind == 8) handler.removeSigner(a);
        else if (kind == 9) handler.requirePq(a, b, a % 3 != 0);
        else if (kind == 10 && a % 4 == 0) handler.endRequirement();
        else if (kind == 11) handler.useRegistry(a % 4 != 0, b);
        else if (kind == 12) handler.wait_(a);
        else if (kind == 13 && a % 2 == 0) handler.privileged(a);
        else if (kind == 13) handler.clean(a);
        else if (kind == 14) handler.rejoin(a, b % 3 == 0, b % 2 == 0);
        else if (kind == 15) handler.join(a, b, b % 2 == 0);
        else handler.newcomer(a);
        if (_checks) _check();
    }

    /// @dev Makes sure that the states that matter are reached, and not only failed calls
    function test_TheHandlerReachesEveryState() public {
        uint256 seed = 1;
        for (uint256 i; i < 3000; i++) {
            seed = uint256(keccak256(abi.encode(seed)));
            this.step(seed, i % 10 == 0);
        }
        string[21] memory all = [
            "appoint",
            "unappoint",
            "key",
            "pqKey",
            "add",
            "remove",
            "require",
            "end",
            "first",
            "second",
            "clean",
            "required",
            "suspended",
            "resumed",
            "newcomer",
            "appointSuspended",
            "return",
            "promote",
            "addTwo",
            "sameBlock",
            "join"
        ];
        for (uint256 i; i < all.length; i++) {
            assertGt(handler.count(all[i]), 0, all[i]);
        }
    }

    function _check() internal {
        // The multisigs look at the members of the previous block
        vm.roll(block.number + 1);
        (EncryptionRegistry current, uint16 required) = signerList.settings();
        bool inUse = address(current) == address(v2);
        bool isRequired = v2.isPqRequired();
        assertLe(
            v2.pqRequiredUntil(), block.timestamp + 365 days, "A mistake lasts for a year at most"
        );

        uint256 recoverable;
        for (uint256 i; i < handler.poolLength(); i++) {
            address who = handler.pool(i);
            (address itsAgent,) = v2.accounts(who);

            // Agents and members point to each other
            if (itsAgent != address(0)) {
                assertEq(v2.registeredAppointerOf(itsAgent), who, "The agent has another member");
            }
            address appointer = v2.registeredAppointerOf(who);
            if (appointer != address(0)) {
                (address back,) = v2.accounts(appointer);
                assertEq(back, who, "The member has another agent");
            }

            // Also while it is suspended, because it may resume
            if (block.timestamp < v2.pqRequiredUntil() && open.isApproved(who)) {
                assertFalse(
                    v2.isEcdsaControlled(itsAgent == address(0) ? who : itsAgent),
                    "An approved seat has gone back"
                );
            }

            uint256 length = v2.pqPublicKeyOf(who).length;
            assertTrue(length == 0 || length == 1184, "Not an ML-KEM-768 key");

            if (signerList.isListed(who) && open.isApproved(who) && !open.isKeyAlive(who)) {
                recoverable++;
            }
            if (inUse) _checkVoter(who, itsAgent, isRequired);
        }
        // Whatever their agents are, these members can appoint another one or vote themselves
        if (isRequired) assertGe(recoverable, required, "The council is locked out");

        _checkList();
    }

    /// @dev Asks as the multisigs do
    function _checkVoter(address _who, address _itsAgent, bool _isRequired) internal {
        (address owner, address voter) =
            signerList.resolveEncryptionAccountAtBlock(_who, block.number - 1);
        bool votes = owner != address(0) && voter == _who;
        if (votes) {
            assertTrue(signerList.isListed(owner), "The voter does not represent a member");
            (address ownersAgent,) = v2.accounts(owner);
            assertEq(
                ownersAgent == address(0) ? owner : ownersAgent, _who, "It votes for someone else"
            );
        }
        if (votes && _isRequired) {
            assertTrue(
                open.isApproved(owner) && handler.isNamed(owner),
                "The DAO has not approved the seat"
            );
            assertTrue(v2.isPqSeat(owner), "ECDSA controls the member or the voter");
        }

        // Each member has a voter, unless the requirement prevents it, or its agent became a member while the first version was in use
        if (!signerList.isListed(_who)) return;
        address itsVoter = _itsAgent == address(0) ? _who : _itsAgent;
        (owner, voter) = signerList.resolveEncryptionAccountAtBlock(itsVoter, block.number - 1);
        bool blocked = itsVoter != _who && signerList.isListed(itsVoter);
        assertTrue(
            !blocked || handler.missedSigners(), "The agent became a member, and locks the vote"
        );
        assertEq(
            owner == _who && voter == itsVoter,
            !blocked && v2.canVote(_who),
            "The seat has lost its vote"
        );
        if (!_isRequired) {
            assertTrue(v2.canVote(_who), "Nobody loses the vote without a requirement");
        }
    }

    function _checkList() internal {
        address[] memory list = v2.getRegisteredAccounts();
        for (uint256 i; i < list.length; i++) {
            for (uint256 j; j < i; j++) {
                assertTrue(list[i] != list[j], "Registered twice");
            }
        }
        for (uint256 i; i < handler.poolLength(); i++) {
            address who = handler.pool(i);
            bool registered;
            for (uint256 j; j < list.length; j++) {
                if (list[j] == who) registered = true;
            }
            assertTrue(
                registered || !open.hasRecords(who),
                "It has records, and removeUnused() does not see it"
            );
        }
        address[] memory recipients = signerList.getEncryptionAgents();
        for (uint256 i; i < recipients.length; i++) {
            assertTrue(recipients[i] != address(0), "A recipient is empty");
        }
    }
}
