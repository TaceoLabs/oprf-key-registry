// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {IOprfKeyRegistryV3} from "../src/IOprfKeyRegistryV3.sol";
import {OprfKeyRegistryV2} from "../src/OprfKeyRegistryV2.sol";
import {OprfKeyRegistryV3TestBase} from "./OprfKeyRegistryV3TestBase.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

/// @dev `deleteKey` and the deletion list, on a registry that was upgraded from V2 with registered keys.
contract OprfKeyRegistryV3DeletedKeysTest is OprfKeyRegistryV3TestBase {
    uint160 internal constant LIVE_KEY_ID = 42;
    uint160 internal constant UNKNOWN_KEY_ID = 43;
    uint32 internal constant FIRST_SESSION_ID = 100;

    UnreleasedOprfKeyRegistryV3 public registry;
    /// @dev The keys deleted in `setUp`, deliberately unsorted to show that the list keeps the order of deletion.
    uint160[] internal deletedIds = [uint160(7), 3, 5];

    function setUp() public {
        OprfKeyRegistryV2 registryV2 = _deployV2WithPeers();
        _runV2KeyGen(registryV2, LIVE_KEY_ID);
        for (uint256 i = 0; i < deletedIds.length; ++i) {
            _runV2KeyGen(registryV2, deletedIds[i]);
        }
        registry = _upgradeToV3(registryV2, FIRST_SESSION_ID);
        for (uint256 i = 0; i < deletedIds.length; ++i) {
            _deleteKey(deletedIds[i]);
        }
    }

    // ==================================
    //             deleteKey
    // ==================================

    function test_DeleteKey_DeletesKeyAndEmits() public {
        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.KeyDeleted(LIVE_KEY_ID);
        _deleteKey(LIVE_KEY_ID);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, LIVE_KEY_ID));
        registry.getOprfPublicKey(LIVE_KEY_ID);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, LIVE_KEY_ID));
        registry.getOprfPublicKeyAndEpoch(LIVE_KEY_ID);
    }

    function test_DeleteKey_AppendsToDeletionList() public {
        _deleteKey(LIVE_KEY_ID);

        assertEq(registry.deletedKeyCount(), deletedIds.length + 1);
        assertEq(registry.getDeletedKeyIds(deletedIds.length, deletedIds.length + 1)[0], LIVE_KEY_ID);
    }

    /// @dev The pause only stops new sessions.
    function test_DeleteKey_WorksWhilePaused() public {
        registry.pause();

        _deleteKey(LIVE_KEY_ID);

        assertEq(registry.deletedKeyCount(), deletedIds.length + 1);
    }

    function testFuzz_DeleteKey_RevertsForNonAdmin(address caller) public {
        vm.assume(caller != taceoAdmin);

        vm.prank(caller);
        vm.expectRevert(IOprfKeyRegistryV3.OnlyAdmin.selector);
        registry.deleteKey(LIVE_KEY_ID);
    }

    function test_DeleteKey_RevertsForUnknownKey() public {
        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.UnknownId.selector, UNKNOWN_KEY_ID));
        registry.deleteKey(UNKNOWN_KEY_ID);
    }

    function test_DeleteKey_RevertsForDeletedKey() public {
        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, deletedIds[0]));
        registry.deleteKey(deletedIds[0]);

        assertEq(registry.deletedKeyCount(), deletedIds.length);
    }

    function test_DeleteKey_RevertsWhileSessionActive() public {
        vm.prank(taceoAdmin);
        uint32 sessionId = registry.initReshare(LIVE_KEY_ID);

        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.SessionActive.selector, LIVE_KEY_ID, sessionId));
        registry.deleteKey(LIVE_KEY_ID);
    }

    function test_DeleteKey_WorksAfterSessionAborted() public {
        vm.startPrank(taceoAdmin);
        registry.abort(registry.initReshare(LIVE_KEY_ID));
        registry.deleteKey(LIVE_KEY_ID);
        vm.stopPrank();

        assertEq(registry.deletedKeyCount(), deletedIds.length + 1);
    }

    // ==================================
    //          DELETION LIST
    // ==================================

    function testFuzz_GetDeletedKeyIds_ReturnsRange(uint256 from, uint256 to) public view {
        to = bound(to, 0, deletedIds.length);
        from = bound(from, 0, to);

        uint160[] memory listed = registry.getDeletedKeyIds(from, to);

        assertEq(registry.deletedKeyCount(), deletedIds.length);
        assertEq(listed.length, to - from);
        for (uint256 i = 0; i < listed.length; ++i) {
            assertEq(listed[i], deletedIds[from + i]);
        }
    }

    function testFuzz_GetDeletedKeyIds_RevertsForRangeBeyondList(uint256 from, uint256 to) public {
        to = bound(to, deletedIds.length + 1, type(uint256).max);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.InvalidRange.selector, from, to));
        registry.getDeletedKeyIds(from, to);
    }

    function testFuzz_GetDeletedKeyIds_RevertsForReversedRange(uint256 from, uint256 to) public {
        from = bound(from, 1, type(uint256).max);
        to = bound(to, 0, from - 1);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.InvalidRange.selector, from, to));
        registry.getDeletedKeyIds(from, to);
    }

    // ==================================
    //             HELPERS
    // ==================================

    function _deleteKey(uint160 oprfKeyId) internal {
        vm.prank(taceoAdmin);
        registry.deleteKey(oprfKeyId);
    }
}
