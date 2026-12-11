// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Contributions} from "./Contributions.t.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IOprfKeyRegistry} from "../src/IOprfKeyRegistry.sol";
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

        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, new uint160[](0));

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

        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, new uint160[](0));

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
        registry.initializeV3(FIRST_SESSION_ID, new uint160[](0));

        registry.initializeV3(FIRST_SESSION_ID, new uint160[](0));
        assertEq(registry.nextSessionId(), FIRST_SESSION_ID);
    }

    // ==================================
    //           initializeV3
    // ==================================

    function testFuzz_InitializeV3_SetsFirstSessionId(uint32 firstSessionId) public {
        firstSessionId = uint32(bound(firstSessionId, 1, type(uint32).max));

        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, firstSessionId, new uint160[](0));

        assertEq(registry.nextSessionId(), firstSessionId);
    }

    function test_InitializeV3_MarksDeletedKeys() public {
        _runV2KeyGen(registryV2, KEY_ID);
        _deleteV2Key(registryV2, KEY_ID);
        UnreleasedOprfKeyRegistryV3 implementation = new UnreleasedOprfKeyRegistryV3();

        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.KeyDeleted(KEY_ID);
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, implementation, FIRST_SESSION_ID, _ids(KEY_ID));

        assertEq(registry.deletedKeyCount(), 1);
        assertEq(registry.getDeletedKeyIds(0, 1)[0], KEY_ID);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, KEY_ID));
        registry.getOprfPublicKey(KEY_ID);
    }

    function test_InitializeV3_RevertsForFirstSessionIdZero() public {
        _expectUpgradeToV3Reverts(
            abi.encodeWithSelector(IOprfKeyRegistryV3.InvalidFirstSessionId.selector), 0, new uint160[](0)
        );
    }

    function test_InitializeV3_RevertsForLiveKey() public {
        _runV2KeyGen(registryV2, KEY_ID);

        _expectUpgradeToV3Reverts(
            abi.encodeWithSelector(IOprfKeyRegistryV3.KeyNotDeleted.selector, KEY_ID), FIRST_SESSION_ID, _ids(KEY_ID)
        );
    }

    function test_InitializeV3_RevertsForUnknownKey() public {
        _expectUpgradeToV3Reverts(
            abi.encodeWithSelector(IOprfKeyRegistryV3.KeyNotDeleted.selector, KEY_ID), FIRST_SESSION_ID, _ids(KEY_ID)
        );
    }

    function test_InitializeV3_RevertsForDuplicateKey() public {
        _runV2KeyGen(registryV2, KEY_ID);
        _deleteV2Key(registryV2, KEY_ID);

        uint160[] memory duplicated = new uint160[](2);
        duplicated[0] = KEY_ID;
        duplicated[1] = KEY_ID;
        _expectUpgradeToV3Reverts(
            abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, KEY_ID), FIRST_SESSION_ID, duplicated
        );
    }

    function test_InitializeV3_RevertsWhenCalledTwice() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, new uint160[](0));

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        registry.initializeV3(FIRST_SESSION_ID + 1, new uint160[](0));
    }

    function test_Initialize_RevertsAfterUpgrade() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, new uint160[](0));

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        registry.initialize(initOwner, taceoAdmin, THRESHOLD, NUM_PEERS);
    }

    // ==================================
    //       VIEWS AFTER THE UPGRADE
    // ==================================

    function test_GetOprfPublicKey_RevertsForV2DeletedKeyMissingFromList() public {
        _runV2KeyGen(registryV2, KEY_ID);
        _deleteV2Key(registryV2, KEY_ID);

        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, new uint160[](0));

        assertEq(registry.deletedKeyCount(), 0);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, KEY_ID));
        registry.getOprfPublicKey(KEY_ID);
    }

    function test_GetOprfPublicKey_RevertsForUnknownKey() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, new uint160[](0));

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.UnknownId.selector, KEY_ID));
        registry.getOprfPublicKey(KEY_ID);
    }

    function test_GetPartyIdForParticipant_RevertsForStranger() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, new uint160[](0));

        vm.expectRevert(IOprfKeyRegistryV3.NotAParticipant.selector);
        registry.getPartyIdForParticipant(address(0xBEEF));
    }

    // ==================================
    //       PAUSE AFTER THE UPGRADE
    // ==================================

    function test_Upgrade_OwnerCanPauseAndUnpause() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, new uint160[](0));

        vm.expectEmit(true, true, true, true);
        emit PausableUpgradeable.Paused(initOwner);
        registry.pause();
        assertTrue(registry.paused());

        vm.expectEmit(true, true, true, true);
        emit PausableUpgradeable.Unpaused(initOwner);
        registry.unpause();
        assertFalse(registry.paused());
    }

    function test_Upgrade_PauseRevertsForKeyGenAdmin() public {
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, new uint160[](0));

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, taceoAdmin));
        registry.pause();
    }

    // ==================================
    //        UPGRADE AWAY FROM V3
    // ==================================

    function testFuzz_UpgradeFromV3_RevertsForNonOwner(address caller) public {
        vm.assume(caller != initOwner);
        UnreleasedOprfKeyRegistryV3 registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, new uint160[](0));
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
        assertEq(registry.deletedKeyCount(), 1);
        assertEq(registry.getDeletedKeyIds(0, 1)[0], DELETED_KEY_ID);
        assertTrue(registry.paused());
        _assertKeyRegisteredAtEpoch(registry, 0);
    }

    /// @dev The deleted marker that V3 writes next to the epoch must not disturb what V2 reads from that slot.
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

    // ==================================
    //             HELPERS
    // ==================================

    /// @dev Deploys the implementation before `vm.expectRevert`, which applies to the very next call.
    function _expectUpgradeToV3Reverts(bytes memory revertData, uint32 firstSessionId, uint160[] memory deletedIds)
        internal
    {
        UnreleasedOprfKeyRegistryV3 implementation = new UnreleasedOprfKeyRegistryV3();
        vm.expectRevert(revertData);
        _upgradeToV3(registryV2, implementation, firstSessionId, deletedIds);
    }

    function _upgradeToV3WithLiveAndDeletedKey() internal returns (UnreleasedOprfKeyRegistryV3) {
        _runV2KeyGen(registryV2, KEY_ID);
        _runV2KeyGen(registryV2, DELETED_KEY_ID);
        _deleteV2Key(registryV2, DELETED_KEY_ID);
        return _upgradeToV3(registryV2, FIRST_SESSION_ID, _ids(DELETED_KEY_ID));
    }

    function _assertKeyRegisteredAtEpoch(UnreleasedOprfKeyRegistryV3 registry, uint32 epoch) internal view {
        IOprfKeyRegistryV3.OprfKey memory registered = registry.getOprfPublicKeyAndEpoch(KEY_ID);
        assertEq(registered.key.x, Contributions.SHOULD_OPRF_PUBLIC_KEY_X);
        assertEq(registered.key.y, Contributions.SHOULD_OPRF_PUBLIC_KEY_Y);
        assertEq(registered.epoch, epoch);
        assertFalse(registered.deleted);
        assertEq(registered.activeSessionId, 0);
    }

    function _ids(uint160 id) internal pure returns (uint160[] memory ids) {
        ids = new uint160[](1);
        ids[0] = id;
    }
}
