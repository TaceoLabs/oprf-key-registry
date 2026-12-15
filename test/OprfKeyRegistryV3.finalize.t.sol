// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {BabyJubJub} from "@taceo/babyjubjub/BabyJubJub.sol";
import {Contributions} from "./Contributions.t.sol";
import {IOprfKeyRegistryV3} from "../src/IOprfKeyRegistryV3.sol";
import {OprfKeyRegistryV2} from "../src/OprfKeyRegistryV2.sol";
import {OprfKeyRegistryV3TestBase} from "./OprfKeyRegistryV3TestBase.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

/// @dev `finalize`, on a registry that was upgraded from V2 with one registered key.
contract OprfKeyRegistryV3FinalizeTest is OprfKeyRegistryV3TestBase {
    uint160 internal constant KEY_ID = 42;
    uint160 internal constant NEW_KEY_ID = 43;
    uint32 internal constant FIRST_SESSION_ID = 100;
    bytes32 internal constant TRANSCRIPT_HASH = keccak256("transcript");
    uint256 internal constant STRANGER_KEY = 0x574A46E4;

    UnreleasedOprfKeyRegistryV3 public registry;

    function setUp() public {
        OprfKeyRegistryV2 registryV2 = _deployV2WithPeers();
        _runV2KeyGen(registryV2, KEY_ID);
        registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);
    }

    // ==================================
    //          REGISTRATION
    // ==================================

    function test_Finalize_RegistersKeyGeneration() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();

        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.SessionRegistered(result.sessionId, NEW_KEY_ID);
        registry.finalize(result, _signByAllPeers(address(registry), result));

        IOprfKeyRegistryV3.OprfKey memory registered = registry.getOprfPublicKeyAndEpoch(NEW_KEY_ID);
        assertEq(registered.key.x, result.oprfPublicKey.x);
        assertEq(registered.key.y, result.oprfPublicKey.y);
        assertEq(registered.epoch, result.sessionId);
        assertEq(registered.activeSessionId, 0);
    }

    function test_Finalize_RegistersReshareAtNewEpoch() public {
        IOprfKeyRegistryV3.Result memory result = _startReshare();

        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.SessionRegistered(result.sessionId, KEY_ID);
        registry.finalize(result, _signByAllPeers(address(registry), result));

        IOprfKeyRegistryV3.OprfKey memory registered = registry.getOprfPublicKeyAndEpoch(KEY_ID);
        assertEq(registered.key.x, Contributions.SHOULD_OPRF_PUBLIC_KEY_X);
        assertEq(registered.key.y, Contributions.SHOULD_OPRF_PUBLIC_KEY_Y);
        assertEq(registered.epoch, result.sessionId);
        assertEq(registered.activeSessionId, 0);
    }

    function test_Finalize_EndsSessionAsRegistered() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();

        registry.finalize(result, _signByAllPeers(address(registry), result));

        assertTrue(registry.getSession(result.sessionId).status == IOprfKeyRegistryV3.SessionStatus.REGISTERED);
        (uint32[] memory activeIds,) = registry.getActiveSessions();
        assertEq(activeIds.length, 0);
    }

    /// @dev The signatures are the authorization, so the caller does not matter.
    function testFuzz_Finalize_AcceptsAnyCaller(address caller) public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();

        vm.prank(caller);
        registry.finalize(result, _signByAllPeers(address(registry), result));

        assertEq(registry.getOprfPublicKeyAndEpoch(NEW_KEY_ID).epoch, result.sessionId);
    }

    /// @dev The pause only stops new sessions.
    function test_Finalize_WorksWhilePaused() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        registry.pause();

        registry.finalize(result, _signByAllPeers(address(registry), result));

        assertEq(registry.getOprfPublicKeyAndEpoch(NEW_KEY_ID).epoch, result.sessionId);
    }

    function test_Finalize_LetsGeneratedKeyBeReshared() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        registry.finalize(result, _signByAllPeers(address(registry), result));

        vm.prank(taceoAdmin);
        uint32 reshareId = registry.initReshare(NEW_KEY_ID);

        assertEq(registry.getOprfPublicKeyAndEpoch(NEW_KEY_ID).activeSessionId, reshareId);
    }

    // ==================================
    //        SESSION AND RESULT
    // ==================================

    function testFuzz_Finalize_RevertsForSessionThatNeverStarted(uint32 sessionId) public {
        IOprfKeyRegistryV3.Result memory result = _result(sessionId, NEW_KEY_ID, _newPublicKey());

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.SessionNotActive.selector, sessionId));
        registry.finalize(result, _signByAllPeers(address(registry), result));
    }

    function test_Finalize_RevertsForAbortedSession() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        vm.prank(taceoAdmin);
        registry.abort(result.sessionId);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.SessionNotActive.selector, result.sessionId));
        registry.finalize(result, _signByAllPeers(address(registry), result));
    }

    function test_Finalize_RevertsWhenReplayed() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        bytes[] memory signatures = _signByAllPeers(address(registry), result);
        registry.finalize(result, signatures);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.SessionNotActive.selector, result.sessionId));
        registry.finalize(result, signatures);
    }

    function test_Finalize_RevertsForKeyOfOtherSession() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        result.oprfKeyId = KEY_ID;

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.KeyIdMismatch.selector, result.sessionId, KEY_ID));
        registry.finalize(result, _signByAllPeers(address(registry), result));
    }

    /// @dev A reshare keeps the key, so a result with another public key must not be registered.
    function test_Finalize_RevertsForReshareWithOtherPublicKey() public {
        IOprfKeyRegistryV3.Result memory result = _startReshare();
        result.oprfPublicKey = _newPublicKey();

        vm.expectRevert(IOprfKeyRegistryV3.PublicKeyMismatch.selector);
        registry.finalize(result, _signByAllPeers(address(registry), result));
    }

    // ==================================
    //       GENERATED PUBLIC KEY
    // ==================================

    /// @dev The key is opaque to the registry, which does no curve arithmetic.
    function testFuzz_Finalize_AcceptsEveryNonEmptyPointAsGeneratedKey(BabyJubJub.Affine memory publicKey) public {
        vm.assume(publicKey.x != 0 || publicKey.y != 0);
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        result.oprfPublicKey = publicKey;

        registry.finalize(result, _signByAllPeers(address(registry), result));

        BabyJubJub.Affine memory registered = registry.getOprfPublicKey(NEW_KEY_ID);
        assertEq(registered.x, publicKey.x);
        assertEq(registered.y, publicKey.y);
    }

    /// @dev The empty point stands for "no key" in the registry.
    function test_Finalize_RevertsForEmptyPointAsGeneratedKey() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        result.oprfPublicKey = BabyJubJub.Affine({x: 0, y: 0});

        vm.expectRevert(IOprfKeyRegistryV3.InvalidPublicKey.selector);
        registry.finalize(result, _signByAllPeers(address(registry), result));
    }

    // ==================================
    //            SIGNATURES
    // ==================================

    function test_Finalize_RevertsForMissingSignature() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        bytes32 digest = _resultDigest(address(registry), result);
        bytes[] memory signatures = new bytes[](2);
        signatures[0] = _sign(ALICE_KEY, digest);
        signatures[1] = _sign(BOB_KEY, digest);

        vm.expectRevert(IOprfKeyRegistryV3.InvalidSignatures.selector);
        registry.finalize(result, signatures);
    }

    function test_Finalize_RevertsForAdditionalSignature() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        bytes32 digest = _resultDigest(address(registry), result);
        bytes[] memory signatures = new bytes[](4);
        signatures[0] = _sign(ALICE_KEY, digest);
        signatures[1] = _sign(BOB_KEY, digest);
        signatures[2] = _sign(CAROL_KEY, digest);
        signatures[3] = _sign(STRANGER_KEY, digest);

        vm.expectRevert(IOprfKeyRegistryV3.InvalidSignatures.selector);
        registry.finalize(result, signatures);
    }

    function test_Finalize_RevertsForSignaturesOutOfPartyOrder() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        bytes[] memory signatures = _signByAllPeers(address(registry), result);
        (signatures[0], signatures[1]) = (signatures[1], signatures[0]);

        vm.expectRevert(IOprfKeyRegistryV3.InvalidSignatures.selector);
        registry.finalize(result, signatures);
    }

    function testFuzz_Finalize_RevertsForSignatureOfNonParticipant(uint256 privateKey, uint8 partyId) public {
        privateKey = bound(privateKey, 1, 2 ** 128);
        vm.assume(privateKey != ALICE_KEY && privateKey != BOB_KEY && privateKey != CAROL_KEY);
        partyId = uint8(bound(partyId, 0, NUM_PEERS - 1));
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        bytes[] memory signatures = _signByAllPeers(address(registry), result);
        signatures[partyId] = _sign(privateKey, _resultDigest(address(registry), result));

        vm.expectRevert(IOprfKeyRegistryV3.InvalidSignatures.selector);
        registry.finalize(result, signatures);
    }

    /// @dev One participant must not be able to sign for the others.
    function test_Finalize_RevertsForOneSignerInEverySlot() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        bytes[] memory signatures = _signByAllPeers(address(registry), result);
        (signatures[1], signatures[2]) = (signatures[0], signatures[0]);

        vm.expectRevert(IOprfKeyRegistryV3.InvalidSignatures.selector);
        registry.finalize(result, signatures);
    }

    function test_Finalize_RevertsForSignatureOverOtherTranscript() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        bytes[] memory signatures = _signByAllPeers(address(registry), result);
        IOprfKeyRegistryV3.Result memory otherView = _result(result.sessionId, NEW_KEY_ID, result.oprfPublicKey);
        otherView.transcriptHash = keccak256("other transcript");
        signatures[2] = _sign(CAROL_KEY, _resultDigest(address(registry), otherView));

        vm.expectRevert(IOprfKeyRegistryV3.InvalidSignatures.selector);
        registry.finalize(result, signatures);
    }

    function test_Finalize_RevertsForSignaturesOfOtherRegistry() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();

        vm.expectRevert(IOprfKeyRegistryV3.InvalidSignatures.selector);
        registry.finalize(result, _signByAllPeers(address(0xBEEF), result));
    }

    function test_Finalize_RevertsForSignaturesOfOtherChain() public {
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        bytes[] memory signatures = _signByAllPeers(address(registry), result);
        vm.chainId(block.chainid + 1);

        vm.expectRevert(IOprfKeyRegistryV3.InvalidSignatures.selector);
        registry.finalize(result, signatures);
    }

    function testFuzz_Finalize_RevertsForMalformedSignature(bytes memory malformed) public {
        vm.assume(malformed.length != 65);
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        bytes[] memory signatures = _signByAllPeers(address(registry), result);
        signatures[1] = malformed;

        vm.expectRevert(IOprfKeyRegistryV3.InvalidSignatures.selector);
        registry.finalize(result, signatures);
    }

    /// @dev A signature that recovers to no address must not count as the signature of a peer with the zero address.
    function test_Finalize_RevertsForUnrecoverableSignatureOfZeroAddressPeer() public {
        address[] memory peers = new address[](3);
        (peers[0], peers[1], peers[2]) = (alice, bob, address(0));
        registry.registerOprfPeers(peers);
        IOprfKeyRegistryV3.Result memory result = _startKeyGen();
        bytes[] memory signatures = _signByAllPeers(address(registry), result);
        signatures[2] = abi.encodePacked(bytes32(uint256(1)), bytes32(uint256(1)), uint8(0));

        vm.expectRevert(IOprfKeyRegistryV3.InvalidSignatures.selector);
        registry.finalize(result, signatures);
    }

    // ==================================
    //             HELPERS
    // ==================================

    function _startKeyGen() internal returns (IOprfKeyRegistryV3.Result memory) {
        vm.prank(taceoAdmin);
        uint32 sessionId = registry.initKeyGen(NEW_KEY_ID);
        return _result(sessionId, NEW_KEY_ID, _newPublicKey());
    }

    function _startReshare() internal returns (IOprfKeyRegistryV3.Result memory) {
        vm.prank(taceoAdmin);
        uint32 sessionId = registry.initReshare(KEY_ID);
        return _result(sessionId, KEY_ID, registry.getOprfPublicKey(KEY_ID));
    }

    function _result(uint32 sessionId, uint160 oprfKeyId, BabyJubJub.Affine memory publicKey)
        internal
        pure
        returns (IOprfKeyRegistryV3.Result memory)
    {
        return IOprfKeyRegistryV3.Result({
            sessionId: sessionId, oprfKeyId: oprfKeyId, oprfPublicKey: publicKey, transcriptHash: TRANSCRIPT_HASH
        });
    }

    /// @dev The key is opaque to the registry, so any non-empty point serves as a generated key.
    function _newPublicKey() internal pure returns (BabyJubJub.Affine memory) {
        return BabyJubJub.Affine({x: 5, y: 7});
    }
}
