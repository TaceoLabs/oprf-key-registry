// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IOprfKeyRegistryV3} from "../src/IOprfKeyRegistryV3.sol";
import {OprfKeyRegistryV2} from "../src/OprfKeyRegistryV2.sol";
import {OprfKeyRegistryV3TestBase} from "./OprfKeyRegistryV3TestBase.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

contract OprfKeyRegistryV3UpgradeTest is OprfKeyRegistryV3TestBase {
    uint32 internal constant FIRST_SESSION_ID = 100;

    OprfKeyRegistryV2 public registryV2;

    function setUp() public {
        registryV2 = _deployV2WithPeers();
    }

    // ==================================
    //        UPGRADE FROM V2
    // ==================================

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
}
