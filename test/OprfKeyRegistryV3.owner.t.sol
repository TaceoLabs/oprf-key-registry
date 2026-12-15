// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {IOprfKeyRegistryV3} from "../src/IOprfKeyRegistryV3.sol";
import {OprfKeyRegistryV3TestBase} from "./OprfKeyRegistryV3TestBase.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

/// @dev The owner functions besides the pause: the key-generation admins and the registered peers.
contract OprfKeyRegistryV3OwnerTest is OprfKeyRegistryV3TestBase {
    uint160 internal constant NEW_KEY_ID = 43;
    uint32 internal constant FIRST_SESSION_ID = 100;

    address internal dave = address(0xDA7E);
    address internal erin = address(0xE414);

    UnreleasedOprfKeyRegistryV3 public registry;

    function setUp() public {
        registry = _upgradeToV3(_deployV2WithPeers(), FIRST_SESSION_ID);
    }

    // ==================================
    //          addKeyGenAdmin
    // ==================================

    function test_AddKeyGenAdmin_RegistersAdminAndEmits() public {
        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.KeyGenAdminRegistered(dave);
        registry.addKeyGenAdmin(dave);

        assertTrue(registry.keygenAdmins(dave));
        assertEq(registry.amountKeygenAdmins(), 2);
        vm.prank(dave);
        registry.initKeyGen(NEW_KEY_ID);
    }

    function test_AddKeyGenAdmin_IgnoresExistingAdmin() public {
        vm.recordLogs();
        registry.addKeyGenAdmin(taceoAdmin);

        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(registry.amountKeygenAdmins(), 1);
    }

    function testFuzz_AddKeyGenAdmin_RevertsForNonOwner(address caller) public {
        vm.assume(caller != initOwner);

        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, caller));
        registry.addKeyGenAdmin(caller);
    }

    // ==================================
    //         revokeKeyGenAdmin
    // ==================================

    function test_RevokeKeyGenAdmin_RevokesAdminAndEmits() public {
        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.KeyGenAdminRevoked(taceoAdmin);
        registry.revokeKeyGenAdmin(taceoAdmin);

        assertFalse(registry.keygenAdmins(taceoAdmin));
        assertEq(registry.amountKeygenAdmins(), 0);
        vm.prank(taceoAdmin);
        vm.expectRevert(IOprfKeyRegistryV3.OnlyAdmin.selector);
        registry.initKeyGen(NEW_KEY_ID);
    }

    function test_RevokeKeyGenAdmin_IgnoresNonAdmin() public {
        vm.recordLogs();
        registry.revokeKeyGenAdmin(dave);

        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(registry.amountKeygenAdmins(), 1);
    }

    function testFuzz_RevokeKeyGenAdmin_RevertsForNonOwner(address caller) public {
        vm.assume(caller != initOwner);

        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, caller));
        registry.revokeKeyGenAdmin(taceoAdmin);
    }

    // ==================================
    //         registerOprfPeers
    // ==================================

    function test_RegisterOprfPeers_ReplacesPeersAndEmitsForChangedParties() public {
        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.OprfPeerChanged(0, alice, dave);
        vm.expectEmit(true, true, true, true);
        emit IOprfKeyRegistryV3.OprfPeerChanged(2, carol, erin);
        vm.recordLogs();
        registry.registerOprfPeers(_peers(dave, bob, erin));

        assertEq(vm.getRecordedLogs().length, 2);
        address[] memory registered = registry.getPeerAddresses();
        assertEq(registered.length, NUM_PEERS);
        assertEq(registered[0], dave);
        assertEq(registered[1], bob);
        assertEq(registered[2], erin);
        assertEq(registry.getPartyIdForParticipant(dave), 0);
        assertEq(registry.getPartyIdForParticipant(bob), 1);
        assertEq(registry.getPartyIdForParticipant(erin), 2);
    }

    function test_RegisterOprfPeers_RemovesReplacedPeers() public {
        registry.registerOprfPeers(_peers(dave, bob, erin));

        vm.expectRevert(IOprfKeyRegistryV3.NotAParticipant.selector);
        registry.getPartyIdForParticipant(alice);
    }

    function test_RegisterOprfPeers_AssignsPartyIdsByPosition() public {
        registry.registerOprfPeers(_peers(carol, alice, bob));

        assertEq(registry.getPartyIdForParticipant(carol), 0);
        assertEq(registry.getPartyIdForParticipant(alice), 1);
        assertEq(registry.getPartyIdForParticipant(bob), 2);
    }

    function test_RegisterOprfPeers_MakesRegistryReady() public {
        UnreleasedOprfKeyRegistryV3 notReady = _upgradeToV3(_deployV2(THRESHOLD, NUM_PEERS), FIRST_SESSION_ID);
        assertFalse(notReady.isContractReady());

        notReady.registerOprfPeers(_peers(alice, bob, carol));

        assertTrue(notReady.isContractReady());
        vm.prank(taceoAdmin);
        notReady.initKeyGen(NEW_KEY_ID);
    }

    function testFuzz_RegisterOprfPeers_RevertsForNonOwner(address caller) public {
        vm.assume(caller != initOwner);

        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, caller));
        registry.registerOprfPeers(_peers(dave, bob, erin));
    }

    function testFuzz_RegisterOprfPeers_RevertsForWrongNumberOfPeers(uint8 amount) public {
        vm.assume(amount != NUM_PEERS);
        address[] memory peers = new address[](amount);
        for (uint256 i = 0; i < amount; ++i) {
            peers[i] = address(uint160(0x1000 + i));
        }

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.UnexpectedAmountPeers.selector, NUM_PEERS));
        registry.registerOprfPeers(peers);
    }

    function test_RegisterOprfPeers_RevertsForDuplicatePeer() public {
        vm.expectRevert(IOprfKeyRegistryV3.PartiesNotDistinct.selector);
        registry.registerOprfPeers(_peers(dave, bob, dave));
    }

    /// @dev The participants of a running session must not change, since all of them have to sign its result.
    function test_RegisterOprfPeers_RevertsWhileSessionActive() public {
        vm.prank(taceoAdmin);
        uint32 sessionId = registry.initKeyGen(NEW_KEY_ID);

        vm.expectRevert(abi.encodeWithSelector(IOprfKeyRegistryV3.SessionActive.selector, NEW_KEY_ID, sessionId));
        registry.registerOprfPeers(_peers(dave, bob, erin));
    }

    function test_RegisterOprfPeers_WorksAfterSessionAborted() public {
        vm.startPrank(taceoAdmin);
        registry.abort(registry.initKeyGen(NEW_KEY_ID));
        vm.stopPrank();

        registry.registerOprfPeers(_peers(dave, bob, erin));

        assertEq(registry.getPartyIdForParticipant(erin), 2);
    }

    function _peers(address first, address second, address third) internal pure returns (address[] memory peers) {
        peers = new address[](3);
        (peers[0], peers[1], peers[2]) = (first, second, third);
    }
}
