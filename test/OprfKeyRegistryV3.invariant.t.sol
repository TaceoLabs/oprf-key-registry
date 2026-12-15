// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {BabyJubJub} from "@taceo/babyjubjub/BabyJubJub.sol";
import {Contributions} from "./Contributions.t.sol";
import {IOprfKeyRegistryV3} from "../src/IOprfKeyRegistryV3.sol";
import {OprfKeyRegistryV2} from "../src/OprfKeyRegistryV2.sol";
import {OprfKeyRegistryV3TestBase, ResultSigner} from "./OprfKeyRegistryV3TestBase.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

/// @dev Calls the session and deletion functions of the registry as the admin or as a stranger, registers results
/// with the signatures of the peers, and keeps a model of the expected state that is built from its own inputs only.
/// A call the model forbids must revert.
contract SessionHandler is ResultSigner {
    struct GhostKey {
        bool registered;
        bool deleted;
        uint32 activeSessionId;
        uint32 epoch;
        BabyJubJub.Affine publicKey;
    }

    address internal constant STRANGER = address(0xBEEF);
    uint256 internal constant STRANGER_KEY = 0x574A46E4;
    // One in this many calls is made by the stranger, or carries a signature of the stranger.
    uint256 internal constant STRANGER_RATE = 8;

    UnreleasedOprfKeyRegistryV3 internal registry;
    address internal admin;
    uint256[] internal peerKeys;
    uint16 internal threshold;
    uint16 internal numPeers;

    uint160[] internal keyIds;
    mapping(uint160 => GhostKey) internal ghostKeys;
    mapping(uint32 => IOprfKeyRegistryV3.Session) internal ghostSessions;
    uint32 public ghostFirstSessionId;
    uint32 public ghostNextSessionId;
    uint256 public ghostActiveSessionCount;
    uint160[] internal ghostDeletedKeyIds;

    /// @dev How often every path of every action was taken, so that the invariants cannot pass vacuously.
    mapping(string => uint256) public reached;

    /// @param _peerKeys The private keys of the registered peers, in party id order.
    /// @param registeredPublicKey The public key of every key in `registeredKeyIds`, all of them at epoch 0.
    constructor(
        UnreleasedOprfKeyRegistryV3 _registry,
        address _admin,
        uint256[] memory _peerKeys,
        uint32 firstSessionId,
        uint160[] memory registeredKeyIds,
        BabyJubJub.Affine memory registeredPublicKey,
        uint160[] memory unusedKeyIds
    ) {
        registry = _registry;
        admin = _admin;
        peerKeys = _peerKeys;
        threshold = _registry.threshold();
        numPeers = _registry.numPeers();
        ghostFirstSessionId = firstSessionId;
        ghostNextSessionId = firstSessionId;
        for (uint256 i = 0; i < registeredKeyIds.length; ++i) {
            keyIds.push(registeredKeyIds[i]);
            ghostKeys[registeredKeyIds[i]].registered = true;
            ghostKeys[registeredKeyIds[i]].publicKey = registeredPublicKey;
        }
        for (uint256 i = 0; i < unusedKeyIds.length; ++i) {
            keyIds.push(unusedKeyIds[i]);
        }
    }

    // ==================================
    //             ACTIONS
    // ==================================

    function initKeyGen(uint256 keySeed, uint256 actorSeed) external {
        uint160 oprfKeyId = _pickKeyId(keySeed);
        GhostKey storage key = ghostKeys[oprfKeyId];
        bool allowed =
            _prankActor(actorSeed) && oprfKeyId != 0 && !key.registered && !key.deleted && key.activeSessionId == 0;
        if (!allowed) {
            try registry.initKeyGen(oprfKeyId) {
                fail();
            } catch {
                ++reached["initKeyGen.rejected"];
            }
            return;
        }

        uint32 sessionId = registry.initKeyGen(oprfKeyId);

        _recordStartedSession(sessionId, oprfKeyId, IOprfKeyRegistryV3.SessionKind.KEY_GEN, _allParties());
        ++reached["initKeyGen.started"];
    }

    function initReshare(uint256 keySeed, uint256 actorSeed) external {
        uint160 oprfKeyId = _pickKeyId(keySeed);
        if (!(_prankActor(actorSeed) && _isReshareable(oprfKeyId))) {
            try registry.initReshare(oprfKeyId) {
                fail();
            } catch {
                ++reached["initReshare.rejected"];
            }
            return;
        }

        uint32 sessionId = registry.initReshare(oprfKeyId);

        _recordStartedSession(
            sessionId, oprfKeyId, IOprfKeyRegistryV3.SessionKind.RESHARE, _derivedProducers(ghostNextSessionId)
        );
        ++reached["initReshare.started"];
    }

    function initReshareWithProducers(uint256 keySeed, uint64 producers, uint256 actorSeed) external {
        uint160 oprfKeyId = _pickKeyId(keySeed);
        // One bit beyond the parties, so that sets with an unknown party come up as well.
        producers = uint64(bound(producers, 0, (uint256(1) << (numPeers + 1)) - 1));
        if (!(_prankActor(actorSeed) && _isReshareable(oprfKeyId) && _isValidProducerSet(producers))) {
            try registry.initReshare(oprfKeyId, producers) {
                fail();
            } catch {
                ++reached["initReshareWithProducers.rejected"];
            }
            return;
        }

        uint32 sessionId = registry.initReshare(oprfKeyId, producers);

        _recordStartedSession(sessionId, oprfKeyId, IOprfKeyRegistryV3.SessionKind.RESHARE, producers);
        ++reached["initReshareWithProducers.started"];
    }

    function abort(uint32 sessionId, uint256 actorSeed) external {
        // From one id before the first session to the next unused one.
        sessionId = uint32(bound(sessionId, ghostFirstSessionId - 1, ghostNextSessionId));
        IOprfKeyRegistryV3.Session storage session = ghostSessions[sessionId];
        if (!(_prankActor(actorSeed) && session.status == IOprfKeyRegistryV3.SessionStatus.ACTIVE)) {
            try registry.abort(sessionId) {
                fail();
            } catch {
                ++reached["abort.rejected"];
            }
            return;
        }

        registry.abort(sessionId);

        session.status = IOprfKeyRegistryV3.SessionStatus.ABORTED;
        ghostKeys[session.oprfKeyId].activeSessionId = 0;
        --ghostActiveSessionCount;
        ++reached["abort.aborted"];
    }

    function finalize(uint32 sessionId, BabyJubJub.Affine memory generatedKey, uint256 signerSeed) external {
        // From one id before the first session to the next unused one.
        sessionId = uint32(bound(sessionId, ghostFirstSessionId - 1, ghostNextSessionId));
        IOprfKeyRegistryV3.Session storage session = ghostSessions[sessionId];
        GhostKey storage key = ghostKeys[session.oprfKeyId];
        bool isKeyGen = session.kind == IOprfKeyRegistryV3.SessionKind.KEY_GEN;
        // The registry rejects the empty point, which stands for "no key", so the model never generates it.
        generatedKey.x = bound(generatedKey.x, 1, type(uint256).max);
        IOprfKeyRegistryV3.Result memory result = IOprfKeyRegistryV3.Result({
            sessionId: sessionId,
            oprfKeyId: session.oprfKeyId,
            oprfPublicKey: isKeyGen ? generatedKey : key.publicKey,
            transcriptHash: keccak256(abi.encode(sessionId, signerSeed))
        });
        (bytes[] memory signatures, bool signedByAllPeers) = _signResult(result, signerSeed);
        if (!(session.status == IOprfKeyRegistryV3.SessionStatus.ACTIVE && signedByAllPeers)) {
            try registry.finalize(result, signatures) {
                fail();
            } catch {
                ++reached["finalize.rejected"];
            }
            return;
        }

        registry.finalize(result, signatures);

        session.status = IOprfKeyRegistryV3.SessionStatus.REGISTERED;
        key.registered = true;
        key.activeSessionId = 0;
        key.epoch = sessionId;
        key.publicKey = result.oprfPublicKey;
        --ghostActiveSessionCount;
        ++reached["finalize.registered"];
    }

    function deleteKey(uint256 keySeed, uint256 actorSeed) external {
        uint160 oprfKeyId = _pickKeyId(keySeed);
        if (!(_prankActor(actorSeed) && _isReshareable(oprfKeyId))) {
            try registry.deleteKey(oprfKeyId) {
                fail();
            } catch {
                ++reached["deleteKey.rejected"];
            }
            return;
        }

        registry.deleteKey(oprfKeyId);

        delete ghostKeys[oprfKeyId];
        ghostKeys[oprfKeyId].deleted = true;
        ghostDeletedKeyIds.push(oprfKeyId);
        ++reached["deleteKey.deleted"];
    }

    // ==================================
    //           MODEL ACCESS
    // ==================================

    function allKeyIds() external view returns (uint160[] memory) {
        return keyIds;
    }

    function ghostKey(uint160 oprfKeyId) external view returns (GhostKey memory) {
        return ghostKeys[oprfKeyId];
    }

    function ghostSession(uint32 sessionId) external view returns (IOprfKeyRegistryV3.Session memory) {
        return ghostSessions[sessionId];
    }

    function allGhostDeletedKeyIds() external view returns (uint160[] memory) {
        return ghostDeletedKeyIds;
    }

    // ==================================
    //             HELPERS
    // ==================================

    function _pickKeyId(uint256 keySeed) internal view returns (uint160) {
        return keyIds[bound(keySeed, 0, keyIds.length - 1)];
    }

    /// @dev Pranks the next call and returns whether it is made by the admin.
    function _prankActor(uint256 actorSeed) internal returns (bool isAdmin) {
        isAdmin = actorSeed % STRANGER_RATE != 0;
        vm.prank(isAdmin ? admin : STRANGER);
    }

    /// @dev The signatures of all peers in party id order. One in `STRANGER_RATE` seeds replaces the signature of
    /// one party by the one of the stranger.
    function _signResult(IOprfKeyRegistryV3.Result memory result, uint256 signerSeed)
        internal
        view
        returns (bytes[] memory signatures, bool signedByAllPeers)
    {
        bytes32 digest = _resultDigest(address(registry), result);
        signatures = new bytes[](peerKeys.length);
        for (uint256 i = 0; i < peerKeys.length; ++i) {
            signatures[i] = _sign(peerKeys[i], digest);
        }
        signedByAllPeers = signerSeed % STRANGER_RATE != 0;
        if (!signedByAllPeers) {
            signatures[(signerSeed / STRANGER_RATE) % peerKeys.length] = _sign(STRANGER_KEY, digest);
        }
    }

    /// @dev A registered key without an active session can be reshared, and deleted.
    function _isReshareable(uint160 oprfKeyId) internal view returns (bool) {
        GhostKey storage key = ghostKeys[oprfKeyId];
        return key.registered && key.activeSessionId == 0;
    }

    function _recordStartedSession(
        uint32 sessionId,
        uint160 oprfKeyId,
        IOprfKeyRegistryV3.SessionKind kind,
        uint64 producers
    ) internal {
        assertEq(sessionId, ghostNextSessionId);
        ghostSessions[sessionId] = IOprfKeyRegistryV3.Session({
            oprfKeyId: oprfKeyId, producers: producers, kind: kind, status: IOprfKeyRegistryV3.SessionStatus.ACTIVE
        });
        ghostKeys[oprfKeyId].activeSessionId = sessionId;
        ++ghostNextSessionId;
        ++ghostActiveSessionCount;
    }

    function _allParties() internal view returns (uint64 parties) {
        for (uint64 party = 0; party < numPeers; ++party) {
            parties += uint64(1) << party;
        }
    }

    /// @dev Party `p` produces iff it is among the `threshold` parties that follow the start party, wrapping around.
    function _derivedProducers(uint32 sessionId) internal view returns (uint64 producers) {
        uint64 start = sessionId % numPeers;
        for (uint64 party = 0; party < numPeers; ++party) {
            uint64 distance = (party + numPeers - start) % numPeers;
            if (distance < threshold) producers += uint64(1) << party;
        }
    }

    function _isValidProducerSet(uint64 producers) internal view returns (bool) {
        uint256 count = 0;
        for (uint64 party = 0; party < 64; ++party) {
            bool produces = (producers >> party) % 2 == 1;
            if (produces && party >= numPeers) return false;
            if (produces) ++count;
        }
        return count == threshold;
    }
}

/// @dev The registry is upgraded from V2 with three registered keys. The handler also knows two unused key ids and
/// the invalid key id 0.
contract OprfKeyRegistryV3InvariantTest is OprfKeyRegistryV3TestBase {
    uint32 internal constant FIRST_SESSION_ID = 100;

    UnreleasedOprfKeyRegistryV3 public registry;
    SessionHandler public handler;

    function setUp() public {
        uint160[] memory registeredKeyIds = new uint160[](3);
        (registeredKeyIds[0], registeredKeyIds[1], registeredKeyIds[2]) = (11, 12, 13);
        uint160[] memory unusedKeyIds = new uint160[](3);
        (unusedKeyIds[0], unusedKeyIds[1], unusedKeyIds[2]) = (0, 21, 22);

        OprfKeyRegistryV2 registryV2 = _deployV2WithPeers();
        for (uint256 i = 0; i < registeredKeyIds.length; ++i) {
            _runV2KeyGen(registryV2, registeredKeyIds[i]);
        }
        registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);
        uint256[] memory peerKeys = new uint256[](NUM_PEERS);
        (peerKeys[0], peerKeys[1], peerKeys[2]) = (ALICE_KEY, BOB_KEY, CAROL_KEY);
        BabyJubJub.Affine memory registeredPublicKey =
            BabyJubJub.Affine({x: Contributions.SHOULD_OPRF_PUBLIC_KEY_X, y: Contributions.SHOULD_OPRF_PUBLIC_KEY_Y});
        handler = new SessionHandler(
            registry, taceoAdmin, peerKeys, FIRST_SESSION_ID, registeredKeyIds, registeredPublicKey, unusedKeyIds
        );

        bytes4[] memory actions = new bytes4[](6);
        actions[0] = SessionHandler.initKeyGen.selector;
        actions[1] = SessionHandler.initReshare.selector;
        actions[2] = SessionHandler.initReshareWithProducers.selector;
        actions[3] = SessionHandler.abort.selector;
        actions[4] = SessionHandler.finalize.selector;
        actions[5] = SessionHandler.deleteKey.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: actions}));
        targetContract(address(handler));
    }

    function invariant_SessionCounterCountsStartedSessions() public view {
        assertEq(registry.nextSessionId(), handler.ghostNextSessionId());
    }

    function invariant_EverySessionMatchesModel() public view {
        for (uint32 sessionId = FIRST_SESSION_ID - 1; sessionId <= handler.ghostNextSessionId(); ++sessionId) {
            _assertSessionMatchesModel(sessionId, registry.getSession(sessionId));
        }
    }

    function invariant_ActiveSessionsAreExactlyTheRunningOnes() public view {
        (uint32[] memory sessionIds, IOprfKeyRegistryV3.Session[] memory sessions) = registry.getActiveSessions();

        assertEq(sessionIds.length, handler.ghostActiveSessionCount());
        assertEq(sessions.length, sessionIds.length);
        for (uint256 i = 0; i < sessionIds.length; ++i) {
            assertTrue(sessions[i].status == IOprfKeyRegistryV3.SessionStatus.ACTIVE);
            _assertSessionMatchesModel(sessionIds[i], sessions[i]);
            for (uint256 j = i + 1; j < sessionIds.length; ++j) {
                assertNotEq(sessionIds[i], sessionIds[j]);
            }
        }
    }

    function invariant_EveryKeyMatchesModel() public {
        uint160[] memory keyIds = handler.allKeyIds();
        for (uint256 i = 0; i < keyIds.length; ++i) {
            _assertKeyMatchesModel(keyIds[i], handler.ghostKey(keyIds[i]));
        }
    }

    function invariant_DeletionListMatchesModel() public view {
        uint160[] memory expected = handler.allGhostDeletedKeyIds();

        assertEq(registry.deletedKeyCount(), expected.length);
        uint160[] memory listed = registry.getDeletedKeyIds(0, expected.length);
        for (uint256 i = 0; i < expected.length; ++i) {
            assertEq(listed[i], expected[i]);
        }
    }

    function test_Handler_ReachesEveryPath() public {
        uint256 asAdmin = 1;
        uint256 asStranger = 0;
        uint256 registeredKey = 0;
        uint256 unusedKey = 4;

        handler.initKeyGen(unusedKey, asStranger);
        handler.initKeyGen(unusedKey, asAdmin);
        handler.initReshare(unusedKey, asAdmin);
        handler.initReshare(registeredKey, asAdmin);
        handler.abort(FIRST_SESSION_ID, asStranger);
        handler.abort(FIRST_SESSION_ID + 1, asAdmin);
        handler.initReshareWithProducers(registeredKey, ALL_PARTIES, asAdmin);
        handler.initReshareWithProducers(registeredKey, PARTIES_0_AND_2, asAdmin);
        handler.deleteKey(registeredKey, asAdmin);
        handler.abort(FIRST_SESSION_ID + 2, asAdmin);
        handler.deleteKey(registeredKey, asAdmin);
        BabyJubJub.Affine memory generatedKey = BabyJubJub.Affine({x: 5, y: 7});
        uint256 withStrangerSignature = 0;
        uint256 signedByAllPeers = 1;
        handler.finalize(FIRST_SESSION_ID, generatedKey, withStrangerSignature);
        handler.finalize(FIRST_SESSION_ID, generatedKey, signedByAllPeers);

        string[12] memory paths = [
            "initKeyGen.started",
            "initKeyGen.rejected",
            "initReshare.started",
            "initReshare.rejected",
            "initReshareWithProducers.started",
            "initReshareWithProducers.rejected",
            "abort.aborted",
            "abort.rejected",
            "finalize.registered",
            "finalize.rejected",
            "deleteKey.deleted",
            "deleteKey.rejected"
        ];
        for (uint256 i = 0; i < paths.length; ++i) {
            assertGt(handler.reached(paths[i]), 0, paths[i]);
        }
    }

    function _assertSessionMatchesModel(uint32 sessionId, IOprfKeyRegistryV3.Session memory session) internal view {
        IOprfKeyRegistryV3.Session memory expected = handler.ghostSession(sessionId);
        assertEq(session.oprfKeyId, expected.oprfKeyId);
        assertEq(session.producers, expected.producers);
        assertTrue(session.kind == expected.kind);
        assertTrue(session.status == expected.status);
    }

    function _assertKeyMatchesModel(uint160 oprfKeyId, SessionHandler.GhostKey memory expected) internal {
        if (expected.deleted) {
            vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, oprfKeyId));
            registry.getOprfPublicKeyAndEpoch(oprfKeyId);
        } else if (expected.registered) {
            IOprfKeyRegistryV3.OprfKey memory registered = registry.getOprfPublicKeyAndEpoch(oprfKeyId);
            assertEq(registered.activeSessionId, expected.activeSessionId);
            assertEq(registered.epoch, expected.epoch);
            assertEq(registered.key.x, expected.publicKey.x);
            assertEq(registered.key.y, expected.publicKey.y);
        } else {
            vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.UnknownId.selector, oprfKeyId));
            registry.getOprfPublicKeyAndEpoch(oprfKeyId);
        }
    }
}
