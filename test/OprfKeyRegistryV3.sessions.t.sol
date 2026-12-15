// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {IOprfKeyRegistryV3} from "../src/IOprfKeyRegistryV3.sol";
import {OprfKeyRegistryV2} from "../src/OprfKeyRegistryV2.sol";
import {OprfKeyRegistryV3TestBase} from "./OprfKeyRegistryV3TestBase.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

/// @dev `initKeyGen`, `initReshare` and `abort`, on a registry that was upgraded from V2 with one registered key.
contract OprfKeyRegistryV3SessionsTest is OprfKeyRegistryV3TestBase {
    uint160 internal constant KEY_ID = 42;
    uint160 internal constant NEW_KEY_ID = 43;
    uint32 internal constant FIRST_SESSION_ID = 100;

    UnreleasedOprfKeyRegistryV3 public registry;

    function setUp() public {
        OprfKeyRegistryV2 registryV2 = _deployV2WithPeers();
        _runV2KeyGen(registryV2, KEY_ID);
        registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);
    }

    // ==================================
    //            initKeyGen
    // ==================================

    function test_InitKeyGen_StartsSessionWithAllPartiesAsProducers() public {
        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.KeyGenStarted(FIRST_SESSION_ID, NEW_KEY_ID);
        vm.prank(taceoAdmin);
        uint32 sessionId = registry.initKeyGen(NEW_KEY_ID);

        assertEq(sessionId, FIRST_SESSION_ID);
        assertEq(registry.nextSessionId(), FIRST_SESSION_ID + 1);
        _assertSession(
            sessionId,
            NEW_KEY_ID,
            ALL_PARTIES,
            IOprfKeyRegistryV3.SessionKind.KEY_GEN,
            IOprfKeyRegistryV3.SessionStatus.ACTIVE
        );
    }

    /// @dev A key has no public key before its key generation is registered.
    function test_InitKeyGen_LeavesKeyUnknown() public {
        _initKeyGen(NEW_KEY_ID);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.UnknownId.selector, NEW_KEY_ID));
        registry.getOprfPublicKey(NEW_KEY_ID);
    }

    function testFuzz_InitKeyGen_RevertsForNonAdmin(address caller) public {
        vm.assume(caller != taceoAdmin);

        vm.prank(caller);
        vm.expectRevert(IOprfKeyRegistryV3.OnlyAdmin.selector);
        registry.initKeyGen(NEW_KEY_ID);
    }

    function test_InitKeyGen_RevertsWhenPaused() public {
        registry.pause();

        vm.prank(taceoAdmin);
        vm.expectRevert(PausableUpgradeable.EnforcedPause.selector);
        registry.initKeyGen(NEW_KEY_ID);
    }

    function test_InitKeyGen_RevertsForKeyIdZero() public {
        vm.prank(taceoAdmin);
        vm.expectRevert(IOprfKeyRegistryV3.InvalidKeyId.selector);
        registry.initKeyGen(0);
    }

    function test_InitKeyGen_RevertsForRegisteredKey() public {
        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.AlreadyRegistered.selector, KEY_ID));
        registry.initKeyGen(KEY_ID);
    }

    function test_InitKeyGen_RevertsForDeletedKey() public {
        vm.prank(taceoAdmin);
        registry.deleteKey(KEY_ID);

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, KEY_ID));
        registry.initKeyGen(KEY_ID);
    }

    function test_InitKeyGen_RevertsWhileSessionActive() public {
        uint32 sessionId = _initKeyGen(NEW_KEY_ID);

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.SessionActive.selector, NEW_KEY_ID, sessionId));
        registry.initKeyGen(NEW_KEY_ID);
    }

    // ==================================
    //            initReshare
    // ==================================

    /// @dev Session 100 with three parties starts at party 1, so the two producers are the parties 1 and 2.
    function test_InitReshare_StartsSessionWithDerivedProducers() public {
        uint64 producers = PARTIES_1_AND_2;

        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.ReshareStarted(FIRST_SESSION_ID, KEY_ID, producers);
        vm.prank(taceoAdmin);
        uint32 sessionId = registry.initReshare(KEY_ID);

        assertEq(sessionId, FIRST_SESSION_ID);
        assertEq(registry.nextSessionId(), FIRST_SESSION_ID + 1);
        _assertSession(
            sessionId,
            KEY_ID,
            producers,
            IOprfKeyRegistryV3.SessionKind.RESHARE,
            IOprfKeyRegistryV3.SessionStatus.ACTIVE
        );
    }

    /// @dev The key stays registered at its epoch until the reshare is registered.
    function test_InitReshare_SetsActiveSessionOfKey() public {
        uint32 sessionId = _initReshare(KEY_ID);

        IOprfKeyRegistryV3.OprfKey memory registered = registry.getOprfPublicKeyAndEpoch(KEY_ID);
        assertEq(registered.activeSessionId, sessionId);
        assertEq(registered.epoch, 0);
    }

    function testFuzz_InitReshare_DerivesProducersFromSessionId(uint8 sessionsBefore) public {
        sessionsBefore = uint8(bound(sessionsBefore, 0, 2 * NUM_PEERS));
        for (uint256 i = 0; i < sessionsBefore; ++i) {
            _abort(_initKeyGen(NEW_KEY_ID));
        }

        uint32 sessionId = _initReshare(KEY_ID);

        assertEq(sessionId, FIRST_SESSION_ID + sessionsBefore);
        assertEq(registry.getSession(sessionId).producers, _expectedDerivedProducers(sessionId));
    }

    function test_InitReshare_StartsSessionWithExplicitProducers() public {
        uint64 producers = PARTIES_0_AND_2;

        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.ReshareStarted(FIRST_SESSION_ID, KEY_ID, producers);
        vm.prank(taceoAdmin);
        uint32 sessionId = registry.initReshare(KEY_ID, producers);

        assertEq(sessionId, FIRST_SESSION_ID);
        _assertSession(
            sessionId,
            KEY_ID,
            producers,
            IOprfKeyRegistryV3.SessionKind.RESHARE,
            IOprfKeyRegistryV3.SessionStatus.ACTIVE
        );
    }

    /// @dev With three parties and a threshold of two, the only valid sets are the three pairs of parties.
    function testFuzz_InitReshare_RevertsForInvalidProducers(uint64 producers) public {
        vm.assume(producers != PARTIES_0_AND_1 && producers != PARTIES_0_AND_2 && producers != PARTIES_1_AND_2);

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.InvalidProducers.selector, producers));
        registry.initReshare(KEY_ID, producers);
    }

    /// @dev Two producers, but party 3 does not exist.
    function test_InitReshare_RevertsForProducerOutsideOfParties() public {
        uint64 producers = (uint64(1) << NUM_PEERS) + 1;

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.InvalidProducers.selector, producers));
        registry.initReshare(KEY_ID, producers);
    }

    function testFuzz_InitReshare_RevertsForNonAdmin(address caller) public {
        vm.assume(caller != taceoAdmin);

        vm.startPrank(caller);
        vm.expectRevert(IOprfKeyRegistryV3.OnlyAdmin.selector);
        registry.initReshare(KEY_ID);
        vm.expectRevert(IOprfKeyRegistryV3.OnlyAdmin.selector);
        registry.initReshare(KEY_ID, PARTIES_0_AND_1);
        vm.stopPrank();
    }

    function test_InitReshare_RevertsWhenPaused() public {
        registry.pause();

        vm.startPrank(taceoAdmin);
        vm.expectRevert(PausableUpgradeable.EnforcedPause.selector);
        registry.initReshare(KEY_ID);
        vm.expectRevert(PausableUpgradeable.EnforcedPause.selector);
        registry.initReshare(KEY_ID, PARTIES_0_AND_1);
        vm.stopPrank();
    }

    function test_InitReshare_RevertsForUnknownKey() public {
        vm.startPrank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.UnknownId.selector, NEW_KEY_ID));
        registry.initReshare(NEW_KEY_ID);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.UnknownId.selector, NEW_KEY_ID));
        registry.initReshare(NEW_KEY_ID, PARTIES_0_AND_1);
        vm.stopPrank();
    }

    /// @dev A key whose key generation is still running has no shares to reshare.
    function test_InitReshare_RevertsForKeyInKeyGen() public {
        _initKeyGen(NEW_KEY_ID);

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.UnknownId.selector, NEW_KEY_ID));
        registry.initReshare(NEW_KEY_ID);
    }

    function test_InitReshare_RevertsForDeletedKey() public {
        vm.startPrank(taceoAdmin);
        registry.deleteKey(KEY_ID);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, KEY_ID));
        registry.initReshare(KEY_ID);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, KEY_ID));
        registry.initReshare(KEY_ID, PARTIES_0_AND_1);
        vm.stopPrank();
    }

    function test_InitReshare_RevertsWhileSessionActive() public {
        uint32 sessionId = _initReshare(KEY_ID);

        vm.startPrank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.SessionActive.selector, KEY_ID, sessionId));
        registry.initReshare(KEY_ID);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.SessionActive.selector, KEY_ID, sessionId));
        registry.initReshare(KEY_ID, PARTIES_0_AND_1);
        vm.stopPrank();
    }

    // ==================================
    //         NOT READY REGISTRY
    // ==================================

    function test_Init_RevertsWhenPeersNotRegistered() public {
        UnreleasedOprfKeyRegistryV3 fresh = _upgradeToV3(_deployV2(THRESHOLD, NUM_PEERS), FIRST_SESSION_ID);

        vm.startPrank(taceoAdmin);
        vm.expectRevert(IOprfKeyRegistryV3.NotReady.selector);
        fresh.initKeyGen(NEW_KEY_ID);
        vm.expectRevert(IOprfKeyRegistryV3.NotReady.selector);
        fresh.initReshare(KEY_ID);
        vm.expectRevert(IOprfKeyRegistryV3.NotReady.selector);
        fresh.initReshare(KEY_ID, PARTIES_0_AND_1);
        vm.stopPrank();
    }

    // ==================================
    //               abort
    // ==================================

    function test_Abort_EndsSession() public {
        uint32 sessionId = _initKeyGen(NEW_KEY_ID);

        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.SessionAborted(sessionId, NEW_KEY_ID);
        _abort(sessionId);

        _assertSession(
            sessionId,
            NEW_KEY_ID,
            ALL_PARTIES,
            IOprfKeyRegistryV3.SessionKind.KEY_GEN,
            IOprfKeyRegistryV3.SessionStatus.ABORTED
        );
        (uint32[] memory activeIds,) = registry.getActiveSessions();
        assertEq(activeIds.length, 0);
    }

    function test_Abort_ClearsActiveSessionOfKey() public {
        _abort(_initReshare(KEY_ID));

        IOprfKeyRegistryV3.OprfKey memory registered = registry.getOprfPublicKeyAndEpoch(KEY_ID);
        assertEq(registered.activeSessionId, 0);
        assertEq(registered.epoch, 0);
    }

    function test_Abort_LetsKeyStartNewSession() public {
        _abort(_initKeyGen(NEW_KEY_ID));

        assertEq(_initKeyGen(NEW_KEY_ID), FIRST_SESSION_ID + 1);
    }

    /// @dev The pause only stops new sessions.
    function test_Abort_WorksWhilePaused() public {
        uint32 sessionId = _initKeyGen(NEW_KEY_ID);
        registry.pause();

        _abort(sessionId);

        assertTrue(registry.getSession(sessionId).status == IOprfKeyRegistryV3.SessionStatus.ABORTED);
    }

    function testFuzz_Abort_RevertsForNonAdmin(address caller) public {
        vm.assume(caller != taceoAdmin);
        uint32 sessionId = _initKeyGen(NEW_KEY_ID);

        vm.prank(caller);
        vm.expectRevert(IOprfKeyRegistryV3.OnlyAdmin.selector);
        registry.abort(sessionId);
    }

    function testFuzz_Abort_RevertsForSessionThatNeverStarted(uint32 sessionId) public {
        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.SessionNotActive.selector, sessionId));
        registry.abort(sessionId);
    }

    function test_Abort_RevertsForAbortedSession() public {
        uint32 sessionId = _initKeyGen(NEW_KEY_ID);
        _abort(sessionId);

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.SessionNotActive.selector, sessionId));
        registry.abort(sessionId);
    }

    // ==================================
    //              VIEWS
    // ==================================

    function test_GetSession_ReturnsNoneForUnusedId() public view {
        IOprfKeyRegistryV3.Session memory session = registry.getSession(FIRST_SESSION_ID);

        assertTrue(session.status == IOprfKeyRegistryV3.SessionStatus.NONE);
        assertEq(session.oprfKeyId, 0);
    }

    function test_GetActiveSessions_ReturnsOnlyRunningSessions() public {
        uint32 abortedId = _initKeyGen(NEW_KEY_ID);
        uint32 reshareId = _initReshare(KEY_ID);
        _abort(abortedId);
        uint32 keyGenId = _initKeyGen(NEW_KEY_ID);

        (uint32[] memory sessionIds, IOprfKeyRegistryV3.Session[] memory sessions) = registry.getActiveSessions();

        assertEq(sessionIds.length, 2);
        assertEq(sessions.length, 2);
        assertEq(sessionIds[0], reshareId);
        assertEq(sessions[0].oprfKeyId, KEY_ID);
        assertTrue(sessions[0].kind == IOprfKeyRegistryV3.SessionKind.RESHARE);
        assertEq(sessionIds[1], keyGenId);
        assertEq(sessions[1].oprfKeyId, NEW_KEY_ID);
        assertTrue(sessions[1].kind == IOprfKeyRegistryV3.SessionKind.KEY_GEN);
    }

    // ==================================
    //             HELPERS
    // ==================================

    function _initKeyGen(uint160 oprfKeyId) internal returns (uint32) {
        vm.prank(taceoAdmin);
        return registry.initKeyGen(oprfKeyId);
    }

    function _initReshare(uint160 oprfKeyId) internal returns (uint32) {
        vm.prank(taceoAdmin);
        return registry.initReshare(oprfKeyId);
    }

    function _abort(uint32 sessionId) internal {
        vm.prank(taceoAdmin);
        registry.abort(sessionId);
    }

    /// @dev Written from the view of a party instead of the session: party `p` produces iff it is among the
    /// `THRESHOLD` parties that follow the start party, wrapping around.
    function _expectedDerivedProducers(uint32 sessionId) internal pure returns (uint64 producers) {
        uint64 start = sessionId % NUM_PEERS;
        for (uint64 party = 0; party < NUM_PEERS; ++party) {
            uint64 distance = (party + NUM_PEERS - start) % NUM_PEERS;
            if (distance < THRESHOLD) producers += uint64(1) << party;
        }
    }

    function _assertSession(
        uint32 sessionId,
        uint160 oprfKeyId,
        uint64 producers,
        IOprfKeyRegistryV3.SessionKind kind,
        IOprfKeyRegistryV3.SessionStatus status
    ) internal view {
        IOprfKeyRegistryV3.Session memory session = registry.getSession(sessionId);
        assertEq(session.oprfKeyId, oprfKeyId);
        assertEq(session.producers, producers);
        assertTrue(session.kind == kind);
        assertTrue(session.status == status);
    }
}
