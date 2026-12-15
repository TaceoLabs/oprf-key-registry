// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Contributions} from "./Contributions.t.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IOprfKeyRegistry} from "../src/IOprfKeyRegistry.sol";
import {IOprfKeyRegistryV2} from "../src/IOprfKeyRegistryV2.sol";
import {IOprfKeyRegistryV3} from "../src/IOprfKeyRegistryV3.sol";
import {OprfKeyGen} from "../src/OprfKeyGen.sol";
import {OprfKeyRegistryV2} from "../src/OprfKeyRegistryV2.sol";
import {OprfKeyRegistryV3TestBase} from "./OprfKeyRegistryV3TestBase.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

contract OprfKeyRegistryV3UpgradeTest is OprfKeyRegistryV3TestBase {
    uint160 internal constant KEY_ID = 42;
    uint160 internal constant DELETED_KEY_ID = 43;
    uint32 internal constant FIRST_SESSION_ID = 100;

    OprfKeyRegistryV2 public registryV2;

    function setUp() public {
        registryV2 = _deployV2WithPeers();
    }

    // ==================================
    //        UPGRADE FROM V2
    // ==================================

    function test_Upgrade_PreservesState() public {
        _runV2KeyGen(registryV2, KEY_ID);

        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);

        assertEq(registry.owner(), initOwner);
        assertTrue(registry.keygenAdmins(taceoAdmin));
        assertEq(registry.amountKeygenAdmins(), 1);
        assertEq(registry.threshold(), THRESHOLD);
        assertEq(registry.numPeers(), NUM_PEERS);
        assertTrue(registry.isContractReady());
        assertEq(registry.nextSessionId(), FIRST_SESSION_ID);
        assertEq(registry.deletedKeyCount(), 0);
        assertFalse(registry.paused());

        address[] memory peers = registry.getPeerAddresses();
        assertEq(peers.length, NUM_PEERS);
        assertEq(peers[0], alice);
        assertEq(peers[1], bob);
        assertEq(peers[2], carol);
        assertEq(registry.getPartyIdForParticipant(carol), 2);

        _assertKeyRegisteredAtEpoch(registry, 0);
        assertEq(registry.getOprfPublicKey(KEY_ID).x, Contributions.SHOULD_OPRF_PUBLIC_KEY_X);
    }

    /// @dev An epoch of 0 cannot be told apart from an empty slot, so this is what proves that the epoch survives
    /// the retyping of the registered key.
    function test_Upgrade_PreservesEpochAfterReshare() public {
        _runV2KeyGen(registryV2, KEY_ID);
        _runV2Reshare(registryV2, KEY_ID);

        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);

        _assertKeyRegisteredAtEpoch(registry, 1);
    }

    function test_Upgrade_WithoutInitializerLeavesNextSessionIdUnset() public {
        UnreleasedOprfKeyRegistryV3 implementation = new UnreleasedOprfKeyRegistryV3();
        registryV2.upgradeToAndCall(address(implementation), "");
        UnreleasedOprfKeyRegistryV3 registry = UnreleasedOprfKeyRegistryV3(address(registryV2));
        assertEq(registry.nextSessionId(), 0);

        // The owner can still run the initializer afterwards, nobody else can.
        address stranger = address(0xBEEF);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, stranger));
        registry.initializeV3(FIRST_SESSION_ID);

        registry.initializeV3(FIRST_SESSION_ID);
        assertEq(registry.nextSessionId(), FIRST_SESSION_ID);
    }

    // ==================================
    //           initializeV3
    // ==================================

    function testFuzz_InitializeV3_SetsFirstSessionId(uint32 firstSessionId) public {
        firstSessionId = uint32(bound(firstSessionId, 1, type(uint32).max));

        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, firstSessionId);

        assertEq(registry.nextSessionId(), firstSessionId);
    }

    function testFuzz_InitializeV3_AcceptsEveryValidSetup(uint16 threshold, uint16 numPeers) public {
        UnreleasedOprfKeyRegistryV3 implementation = new UnreleasedOprfKeyRegistryV3();
        numPeers = uint16(bound(numPeers, 1, implementation.MAX_PEERS()));
        threshold = uint16(bound(threshold, 1, numPeers));

        UnreleasedOprfKeyRegistryV3 registry =
            _upgradeToV3(_deployV2(threshold, numPeers), implementation, FIRST_SESSION_ID);

        assertEq(registry.threshold(), threshold);
        assertEq(registry.numPeers(), numPeers);
    }

    function test_InitializeV3_RevertsForFirstSessionIdZero() public {
        UnreleasedOprfKeyRegistryV3 implementation = new UnreleasedOprfKeyRegistryV3();

        vm.expectRevert(IOprfKeyRegistryV3.InvalidFirstSessionId.selector);
        _upgradeToV3(registryV2, implementation, 0);
    }

    function test_InitializeV3_RevertsForTooManyPeers() public {
        UnreleasedOprfKeyRegistryV3 implementation = new UnreleasedOprfKeyRegistryV3();
        uint16 tooMany = implementation.MAX_PEERS() + 1;
        OprfKeyRegistryV2 unsupported = _deployV2(THRESHOLD, tooMany);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.TooManyPeers.selector, tooMany));
        _upgradeToV3(unsupported, implementation, FIRST_SESSION_ID);
    }

    function test_InitializeV3_RevertsForZeroThreshold() public {
        UnreleasedOprfKeyRegistryV3 implementation = new UnreleasedOprfKeyRegistryV3();
        OprfKeyRegistryV2 unsupported = _deployV2(0, NUM_PEERS);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.InvalidThreshold.selector, 0, NUM_PEERS));
        _upgradeToV3(unsupported, implementation, FIRST_SESSION_ID);
    }

    function testFuzz_InitializeV3_RevertsForThresholdAboveNumPeers(uint16 threshold, uint16 numPeers) public {
        UnreleasedOprfKeyRegistryV3 implementation = new UnreleasedOprfKeyRegistryV3();
        numPeers = uint16(bound(numPeers, 1, implementation.MAX_PEERS() - 1));
        threshold = uint16(bound(threshold, numPeers + 1, type(uint16).max));
        OprfKeyRegistryV2 unsupported = _deployV2(threshold, numPeers);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.InvalidThreshold.selector, threshold, numPeers));
        _upgradeToV3(unsupported, implementation, FIRST_SESSION_ID);
    }

    function test_InitializeV3_RevertsWhenCalledTwice() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        registry.initializeV3(FIRST_SESSION_ID + 1);
    }

    function testFuzz_InitializeV3_RevertsForNonOwner(address caller) public {
        vm.assume(caller != initOwner);
        registryV2.upgradeToAndCall(address(new UnreleasedOprfKeyRegistryV3()), "");
        UnreleasedOprfKeyRegistryV3 registry = UnreleasedOprfKeyRegistryV3(address(registryV2));

        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, caller));
        registry.initializeV3(FIRST_SESSION_ID);
    }

    /// @dev A proxy that was never initialized as V1 has no owner, so nobody can take it over through V3. The zero
    /// address is excluded: it equals the unset owner, and no transaction can come from it.
    function testFuzz_InitializeV3_RevertsOnProxyWithoutOwner(address caller) public {
        vm.assume(caller != address(0));
        UnreleasedOprfKeyRegistryV3 registry =
            UnreleasedOprfKeyRegistryV3(address(new ERC1967Proxy(address(new UnreleasedOprfKeyRegistryV3()), "")));

        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, caller));
        registry.initializeV3(FIRST_SESSION_ID);
    }

    function test_InitializeV3_RevertsOnImplementation() public {
        UnreleasedOprfKeyRegistryV3 implementation = new UnreleasedOprfKeyRegistryV3();

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        implementation.initializeV3(FIRST_SESSION_ID);
    }

    // ==================================
    //       VIEWS AFTER THE UPGRADE
    // ==================================

    function test_SupportsInterface_ReportsV3AndErc165() public {
        IERC165 registry = IERC165(address(_upgradeToV3(registryV2, FIRST_SESSION_ID)));

        assertTrue(registry.supportsInterface(type(IOprfKeyRegistryV3).interfaceId));
        assertTrue(registry.supportsInterface(type(IERC165).interfaceId));
    }

    /// @dev V3 drops the functions of the on-chain rounds, so it must not report the interfaces of V1 and V2.
    function test_SupportsInterface_DropsInterfacesOfV1AndV2() public {
        assertTrue(registryV2.supportsInterface(type(IOprfKeyRegistryV2).interfaceId));

        IERC165 registry = IERC165(address(_upgradeToV3(registryV2, FIRST_SESSION_ID)));

        assertFalse(registry.supportsInterface(type(IOprfKeyRegistry).interfaceId));
        assertFalse(registry.supportsInterface(type(IOprfKeyRegistryV2).interfaceId));
    }

    function testFuzz_SupportsInterface_RejectsOtherIds(bytes4 interfaceId) public {
        vm.assume(interfaceId != type(IOprfKeyRegistryV3).interfaceId && interfaceId != type(IERC165).interfaceId);
        IERC165 registry = IERC165(address(_upgradeToV3(registryV2, FIRST_SESSION_ID)));

        assertFalse(registry.supportsInterface(interfaceId));
    }

    /// @dev A key deleted under V2 stays deleted without an entry in the deletion list.
    function test_GetOprfPublicKey_RevertsForV2DeletedKey() public {
        _runV2KeyGen(registryV2, KEY_ID);
        _deleteV2Key(registryV2, KEY_ID);

        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);

        assertEq(registry.deletedKeyCount(), 0);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, KEY_ID));
        registry.getOprfPublicKey(KEY_ID);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, KEY_ID));
        registry.getOprfPublicKeyAndEpoch(KEY_ID);
    }

    function test_GetOprfPublicKey_RevertsForUnknownKey() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.UnknownId.selector, KEY_ID));
        registry.getOprfPublicKey(KEY_ID);
    }

    function test_GetPartyIdForParticipant_RevertsForStranger() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);

        vm.expectRevert(IOprfKeyRegistryV3.NotAParticipant.selector);
        registry.getPartyIdForParticipant(address(0xBEEF));
    }

    // ==================================
    //      SESSIONS AFTER THE UPGRADE
    // ==================================

    /// @dev Without `initializeV3` there is no session counter, and the first session would get the reserved id 0.
    function test_Init_RevertsOnProxyUpgradedWithoutInitializer() public {
        _runV2KeyGen(registryV2, KEY_ID);
        registryV2.upgradeToAndCall(address(new UnreleasedOprfKeyRegistryV3()), "");
        UnreleasedOprfKeyRegistryV3 registry = UnreleasedOprfKeyRegistryV3(address(registryV2));

        vm.startPrank(taceoAdmin);
        vm.expectRevert(IOprfKeyRegistryV3.ImplementationNotInitialized.selector);
        registry.initKeyGen(DELETED_KEY_ID);
        vm.expectRevert(IOprfKeyRegistryV3.ImplementationNotInitialized.selector);
        registry.initReshare(KEY_ID);
        vm.expectRevert(IOprfKeyRegistryV3.ImplementationNotInitialized.selector);
        registry.initReshare(KEY_ID, PARTIES_0_AND_1);
        vm.stopPrank();
    }

    function test_InitKeyGen_RevertsForV2DeletedKey() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3WithLiveAndDeletedKey();

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, DELETED_KEY_ID));
        registry.initKeyGen(DELETED_KEY_ID);
    }

    function test_InitReshare_RevertsForV2DeletedKey() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3WithLiveAndDeletedKey();

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, DELETED_KEY_ID));
        registry.initReshare(DELETED_KEY_ID);
    }

    // ==================================
    //     deleteKey AFTER THE UPGRADE
    // ==================================

    function test_DeleteKey_RevertsForV2DeletedKey() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3WithLiveAndDeletedKey();

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, DELETED_KEY_ID));
        registry.deleteKey(DELETED_KEY_ID);

        assertEq(registry.deletedKeyCount(), 0);
    }

    // ==================================
    //        UPGRADE AWAY FROM V3
    // ==================================

    function testFuzz_UpgradeFromV3_RevertsForNonOwner(address caller) public {
        vm.assume(caller != initOwner);
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);
        UnreleasedOprfKeyRegistryV3 nextImplementation = new UnreleasedOprfKeyRegistryV3();

        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, caller));
        registry.upgradeToAndCall(address(nextImplementation), "");
    }

    function test_UpgradeFromV3_KeepsV3State() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3WithLiveAndDeletedKey();
        registry.pause();

        registry.upgradeToAndCall(address(new UnreleasedOprfKeyRegistryV3()), "");

        assertEq(registry.nextSessionId(), FIRST_SESSION_ID);
        assertTrue(registry.paused());
        _assertKeyRegisteredAtEpoch(registry, 0);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, DELETED_KEY_ID));
        registry.getOprfPublicKey(DELETED_KEY_ID);
    }

    /// @dev V3 never writes the round state of V2, so V2 still finds its keys and its deleted markers after a rollback.
    function test_Rollback_ToV2KeepsKeysAndDeletions() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3WithLiveAndDeletedKey();

        registry.upgradeToAndCall(address(new OprfKeyRegistryV2()), "");

        OprfKeyGen.RegisteredOprfPublicKey memory registered = registryV2.getOprfPublicKeyAndEpoch(KEY_ID);
        assertEq(registered.key.x, Contributions.SHOULD_OPRF_PUBLIC_KEY_X);
        assertEq(registered.key.y, Contributions.SHOULD_OPRF_PUBLIC_KEY_Y);
        assertEq(registered.epoch, 0);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistry.DeletedId.selector, DELETED_KEY_ID));
        registryV2.getOprfPublicKeyAndEpoch(DELETED_KEY_ID);
    }

    /// @dev `deleteKey` must remove the public key, otherwise V2 would serve the deleted key again.
    function test_Rollback_ToV2DoesNotRestoreKeyDeletedUnderV3() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3WithLiveAndDeletedKey();
        vm.prank(taceoAdmin);
        registry.deleteKey(KEY_ID);

        registry.upgradeToAndCall(address(new OprfKeyRegistryV2()), "");

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistry.UnknownId.selector, KEY_ID));
        registryV2.getOprfPublicKeyAndEpoch(KEY_ID);
    }

    // ==================================
    //             HELPERS
    // ==================================

    function _upgradeToV3WithLiveAndDeletedKey() internal returns (UnreleasedOprfKeyRegistryV3) {
        _runV2KeyGen(registryV2, KEY_ID);
        _runV2KeyGen(registryV2, DELETED_KEY_ID);
        _deleteV2Key(registryV2, DELETED_KEY_ID);
        return _upgradeToV3(registryV2, FIRST_SESSION_ID);
    }

    function _assertKeyRegisteredAtEpoch(UnreleasedOprfKeyRegistryV3 registry, uint32 epoch) internal view {
        IOprfKeyRegistryV3.OprfKey memory registered = registry.getOprfPublicKeyAndEpoch(KEY_ID);
        assertEq(registered.key.x, Contributions.SHOULD_OPRF_PUBLIC_KEY_X);
        assertEq(registered.key.y, Contributions.SHOULD_OPRF_PUBLIC_KEY_Y);
        assertEq(registered.epoch, epoch);
        assertFalse(registered.deleted);
        assertEq(registered.activeSessionId, 0);
    }
}
