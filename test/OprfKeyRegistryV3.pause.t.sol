// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {OprfKeyRegistryV3TestBase} from "./OprfKeyRegistryV3TestBase.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

contract OprfKeyRegistryV3PauseTest is OprfKeyRegistryV3TestBase {
    uint32 internal constant FIRST_SESSION_ID = 100;

    UnreleasedOprfKeyRegistryV3 public registry;

    function setUp() public {
        registry = _upgradeToV3(_deployV2WithPeers(), FIRST_SESSION_ID);
    }

    function test_Paused_FalseAfterUpgrade() public view {
        assertFalse(registry.paused());
    }

    function test_Pause_SetsPausedAndEmits() public {
        vm.expectEmit(true, true, true, true);
        emit PausableUpgradeable.Paused(initOwner);
        registry.pause();
        assertTrue(registry.paused());
    }

    function test_Unpause_ClearsPausedAndEmits() public {
        registry.pause();

        vm.expectEmit(true, true, true, true);
        emit PausableUpgradeable.Unpaused(initOwner);
        registry.unpause();
        assertFalse(registry.paused());
    }

    function test_Pause_RevertsWhenPaused() public {
        registry.pause();
        vm.expectRevert(PausableUpgradeable.EnforcedPause.selector);
        registry.pause();
    }

    function test_Unpause_RevertsWhenNotPaused() public {
        vm.expectRevert(PausableUpgradeable.ExpectedPause.selector);
        registry.unpause();
    }

    function testFuzz_Pause_RevertsForNonOwner(address caller) public {
        vm.assume(caller != initOwner);
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, caller));
        registry.pause();
        assertFalse(registry.paused());
    }

    function testFuzz_Unpause_RevertsForNonOwner(address caller) public {
        vm.assume(caller != initOwner);
        registry.pause();

        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, caller));
        registry.unpause();
        assertTrue(registry.paused());
    }

    function test_Pause_RevertsForKeyGenAdmin() public {
        vm.prank(taceoAdmin);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, taceoAdmin));
        registry.pause();
    }
}
