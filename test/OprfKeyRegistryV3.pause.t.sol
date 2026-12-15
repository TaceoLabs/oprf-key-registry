// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {OprfKeyRegistry} from "../src/OprfKeyRegistry.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";
import {Test} from "forge-std/Test.sol";
import {Verifier as VerifierKeyGen13} from "../src/VerifierKeyGen13.sol";

contract OprfKeyRegistryV3PauseTest is Test {
    uint256 public constant THRESHOLD = 2;
    uint256 public constant MAX_PEERS = 3;

    UnreleasedOprfKeyRegistryV3 public registry;

    address taceoAdmin = address(0x4);
    // The address of the test contract, so the test contract is the owner.
    address initOwner = 0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496;

    function setUp() public {
        registry = _deployV3ByUpgradingV1();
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

    function _deployV3ByUpgradingV1() internal returns (UnreleasedOprfKeyRegistryV3) {
        VerifierKeyGen13 verifierKeyGen = new VerifierKeyGen13();
        bytes memory initData = abi.encodeWithSelector(
            OprfKeyRegistry.initialize.selector, initOwner, taceoAdmin, verifierKeyGen, THRESHOLD, MAX_PEERS
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(new OprfKeyRegistry()), initData);
        OprfKeyRegistry(address(proxy)).upgradeToAndCall(address(new UnreleasedOprfKeyRegistryV3()), "");
        return UnreleasedOprfKeyRegistryV3(address(proxy));
    }
}
