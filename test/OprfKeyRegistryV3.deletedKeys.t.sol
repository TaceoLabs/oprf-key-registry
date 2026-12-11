// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {IOprfKeyRegistryV3} from "../src/IOprfKeyRegistryV3.sol";
import {OprfKeyRegistryV2} from "../src/OprfKeyRegistryV2.sol";
import {OprfKeyRegistryV3TestBase} from "./OprfKeyRegistryV3TestBase.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

/// @dev The deletion list of a registry that was upgraded with several keys deleted under V2.
contract OprfKeyRegistryV3DeletedKeysTest is OprfKeyRegistryV3TestBase {
    uint32 internal constant FIRST_SESSION_ID = 100;

    UnreleasedOprfKeyRegistryV3 public registry;
    /// @dev The ids handed to `initializeV3`, deliberately unsorted to show that the list keeps the input order.
    uint160[] internal deletedIds = [uint160(7), 3, 5];

    function setUp() public {
        OprfKeyRegistryV2 registryV2 = _deployV2WithPeers();
        for (uint256 i = 0; i < deletedIds.length; ++i) {
            _runV2KeyGen(registryV2, deletedIds[i]);
            _deleteV2Key(registryV2, deletedIds[i]);
        }
        registry = _upgradeToV3(registryV2, FIRST_SESSION_ID, deletedIds);
    }

    function test_InitializeV3_AppendsDeletedKeysInOrder() public {
        assertEq(registry.deletedKeyCount(), deletedIds.length);

        uint160[] memory listed = registry.getDeletedKeyIds(0, deletedIds.length);
        for (uint256 i = 0; i < deletedIds.length; ++i) {
            assertEq(listed[i], deletedIds[i]);
            _expectDeletedId(deletedIds[i]);
        }
    }

    function testFuzz_GetDeletedKeyIds_ReturnsRange(uint256 from, uint256 to) public view {
        to = bound(to, 0, deletedIds.length);
        from = bound(from, 0, to);

        uint160[] memory listed = registry.getDeletedKeyIds(from, to);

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

    function _expectDeletedId(uint160 oprfKeyId) internal {
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.DeletedId.selector, oprfKeyId));
        registry.getOprfPublicKey(oprfKeyId);
    }
}
