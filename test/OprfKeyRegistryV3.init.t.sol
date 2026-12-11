// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IOprfKeyRegistryV3} from "../src/IOprfKeyRegistryV3.sol";
import {OprfKeyRegistryV3TestBase} from "./OprfKeyRegistryV3TestBase.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

contract OprfKeyRegistryV3InitTest is OprfKeyRegistryV3TestBase {
    UnreleasedOprfKeyRegistryV3 public registry;
    UnreleasedOprfKeyRegistryV3 public implementation;

    function setUp() public {
        implementation = new UnreleasedOprfKeyRegistryV3();
        registry = _deployFreshV3();
    }

    function test_Initialize_SetsSetup() public view {
        assertEq(registry.owner(), initOwner);
        assertTrue(registry.keygenAdmins(taceoAdmin));
        assertEq(registry.amountKeygenAdmins(), 1);
        assertEq(registry.threshold(), THRESHOLD);
        assertEq(registry.numPeers(), NUM_PEERS);
        assertEq(registry.nextSessionId(), 1);
        assertEq(registry.deletedKeyCount(), 0);
        assertFalse(registry.isContractReady());
        assertFalse(registry.paused());
    }

    function test_Initialize_EmitsKeyGenAdminRegistered() public {
        bytes memory initData =
            abi.encodeCall(UnreleasedOprfKeyRegistryV3.initialize, (initOwner, taceoAdmin, THRESHOLD, NUM_PEERS));
        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.KeyGenAdminRegistered(taceoAdmin);
        new ERC1967Proxy(address(implementation), initData);
    }

    function test_Initialize_RevertsWhenCalledTwice() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        registry.initialize(initOwner, taceoAdmin, THRESHOLD, NUM_PEERS);
    }

    function test_InitializeV3_RevertsAfterInitialize() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        registry.initializeV3(100, new uint160[](0));
    }

    function test_Implementation_CannotBeInitialized() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        implementation.initialize(initOwner, taceoAdmin, THRESHOLD, NUM_PEERS);
    }

    function test_Initialize_RevertsForTooManyPeers() public {
        uint16 tooMany = registry.MAX_PEERS() + 1;
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.TooManyPeers.selector, tooMany));
        _deployWithSetup(THRESHOLD, tooMany);
    }

    function test_Initialize_RevertsForZeroThreshold() public {
        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.InvalidThreshold.selector, 0, NUM_PEERS));
        _deployWithSetup(0, NUM_PEERS);
    }

    function testFuzz_Initialize_AcceptsEveryValidSetup(uint16 threshold, uint16 numPeers) public {
        numPeers = uint16(bound(numPeers, 1, registry.MAX_PEERS()));
        threshold = uint16(bound(threshold, 1, numPeers));

        UnreleasedOprfKeyRegistryV3 deployed = _deployWithSetup(threshold, numPeers);

        assertEq(deployed.threshold(), threshold);
        assertEq(deployed.numPeers(), numPeers);
    }

    function testFuzz_Initialize_RevertsForThresholdAboveNumPeers(uint16 threshold, uint16 numPeers) public {
        numPeers = uint16(bound(numPeers, 1, registry.MAX_PEERS() - 1));
        threshold = uint16(bound(threshold, numPeers + 1, type(uint16).max));

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.InvalidThreshold.selector, threshold, numPeers));
        _deployWithSetup(threshold, numPeers);
    }

    function _deployWithSetup(uint16 threshold, uint16 numPeers) internal returns (UnreleasedOprfKeyRegistryV3) {
        bytes memory initData =
            abi.encodeCall(UnreleasedOprfKeyRegistryV3.initialize, (initOwner, taceoAdmin, threshold, numPeers));
        return UnreleasedOprfKeyRegistryV3(address(new ERC1967Proxy(address(implementation), initData)));
    }
}
