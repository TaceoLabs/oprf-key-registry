// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Contributions} from "./Contributions.t.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {OprfKeyRegistry} from "../src/OprfKeyRegistry.sol";
import {OprfKeyRegistryV2} from "../src/OprfKeyRegistryV2.sol";
import {Test} from "forge-std/Test.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";
import {Verifier as VerifierKeyGen13} from "../src/VerifierKeyGen13.sol";

/// @dev Deploys V3 fresh or by upgrading a V2 deployment, and runs a V2 key generation to have state to preserve.
abstract contract OprfKeyRegistryV3TestBase is Test {
    uint16 internal constant THRESHOLD = 2;
    uint16 internal constant NUM_PEERS = 3;

    address internal alice = address(0x1);
    address internal bob = address(0x2);
    address internal carol = address(0x3);
    address internal taceoAdmin = address(0x4);
    // The address of the test contract, so the test contract is the owner.
    address internal initOwner = 0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496;

    function _deployFreshV3() internal returns (UnreleasedOprfKeyRegistryV3) {
        bytes memory initData =
            abi.encodeCall(UnreleasedOprfKeyRegistryV3.initialize, (initOwner, taceoAdmin, THRESHOLD, NUM_PEERS));
        ERC1967Proxy proxy = new ERC1967Proxy(address(new UnreleasedOprfKeyRegistryV3()), initData);
        return UnreleasedOprfKeyRegistryV3(address(proxy));
    }

    /// @dev V2 behind a proxy with the three peers registered.
    function _deployV2WithPeers() internal returns (OprfKeyRegistryV2) {
        bytes memory initData = abi.encodeWithSelector(
            OprfKeyRegistry.initialize.selector, initOwner, taceoAdmin, new VerifierKeyGen13(), THRESHOLD, NUM_PEERS
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(new OprfKeyRegistryV2()), initData);
        OprfKeyRegistryV2 registry = OprfKeyRegistryV2(address(proxy));

        address[] memory peers = new address[](NUM_PEERS);
        peers[0] = alice;
        peers[1] = bob;
        peers[2] = carol;
        registry.registerOprfPeers(peers);
        return registry;
    }

    function _upgradeToV3(OprfKeyRegistryV2 registryV2, uint32 firstSessionId, uint160[] memory deletedIds)
        internal
        returns (UnreleasedOprfKeyRegistryV3)
    {
        return _upgradeToV3(registryV2, new UnreleasedOprfKeyRegistryV3(), firstSessionId, deletedIds);
    }

    /// @dev Takes a deployed implementation and makes a single call, so that a preceding `vm.expectRevert` or
    /// `vm.expectEmit` applies to the upgrade and not to the deployment of the implementation.
    function _upgradeToV3(
        OprfKeyRegistryV2 registryV2,
        UnreleasedOprfKeyRegistryV3 implementation,
        uint32 firstSessionId,
        uint160[] memory deletedIds
    ) internal returns (UnreleasedOprfKeyRegistryV3) {
        bytes memory initData = abi.encodeCall(UnreleasedOprfKeyRegistryV3.initializeV3, (firstSessionId, deletedIds));
        registryV2.upgradeToAndCall(address(implementation), initData);
        return UnreleasedOprfKeyRegistryV3(address(registryV2));
    }

    function _runV2KeyGen(OprfKeyRegistryV2 registry, uint160 oprfKeyId) internal {
        vm.prank(taceoAdmin);
        registry.initKeyGen(oprfKeyId);

        vm.prank(bob);
        registry.addRound1KeyGenContribution(oprfKeyId, Contributions.bobKeyGenRound1Contribution());
        vm.prank(alice);
        registry.addRound1KeyGenContribution(oprfKeyId, Contributions.aliceKeyGenRound1Contribution());
        vm.prank(carol);
        registry.addRound1KeyGenContribution(oprfKeyId, Contributions.carolKeyGenRound1Contribution());

        vm.prank(bob);
        registry.addRound2Contribution(oprfKeyId, Contributions.bobKeyGenRound2Contribution());
        vm.prank(alice);
        registry.addRound2Contribution(oprfKeyId, Contributions.aliceKeyGenRound2Contribution());
        vm.prank(carol);
        registry.addRound2Contribution(oprfKeyId, Contributions.carolKeyGenRound2Contribution());

        vm.prank(alice);
        registry.addRound3Contribution(oprfKeyId);
        vm.prank(bob);
        registry.addRound3Contribution(oprfKeyId);
        vm.prank(carol);
        registry.addRound3Contribution(oprfKeyId);
    }

    /// @dev Reshares a generated key with alice and bob as producers, which raises its epoch by one.
    function _runV2Reshare(OprfKeyRegistryV2 registry, uint160 oprfKeyId) internal {
        vm.prank(taceoAdmin);
        registry.initReshare(oprfKeyId);

        vm.prank(bob);
        registry.addRound1ReshareContribution(oprfKeyId, Contributions.bobReshare1Round1Contribution());
        vm.prank(alice);
        registry.addRound1ReshareContribution(oprfKeyId, Contributions.aliceReshare1Round1Contribution());
        vm.prank(carol);
        registry.addRound1ReshareContribution(oprfKeyId, Contributions.carolReshare1Round1Contribution());

        vm.prank(alice);
        registry.addRound2Contribution(oprfKeyId, Contributions.aliceReshare1Round2Contribution());
        vm.prank(bob);
        registry.addRound2Contribution(oprfKeyId, Contributions.bobReshare1Round2Contribution());

        vm.prank(alice);
        registry.addRound3Contribution(oprfKeyId);
        vm.prank(bob);
        registry.addRound3Contribution(oprfKeyId);
        vm.prank(carol);
        registry.addRound3Contribution(oprfKeyId);
    }

    function _deleteV2Key(OprfKeyRegistryV2 registry, uint160 oprfKeyId) internal {
        vm.prank(taceoAdmin);
        registry.deleteOprfPublicKey(oprfKeyId);
    }
}
