// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Contributions} from "./Contributions.t.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IOprfKeyRegistryV3} from "../src/IOprfKeyRegistryV3.sol";
import {OprfKeyRegistry} from "../src/OprfKeyRegistry.sol";
import {OprfKeyRegistryV2} from "../src/OprfKeyRegistryV2.sol";
import {Test} from "forge-std/Test.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";
import {Verifier as VerifierKeyGen13} from "../src/VerifierKeyGen13.sol";

/// @dev Signs the result of a session the way a peer does.
abstract contract ResultSigner is Test {
    function _sign(uint256 privateKey, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, digest);
        return abi.encodePacked(r, s, v);
    }

    /// @dev The EIP-712 digest of a result under the domain of a registry on the current chain. Hashed by Foundry
    /// from the JSON form of the typed data, so that it does not share any code with the registry.
    function _resultDigest(address registry, IOprfKeyRegistryV3.Result memory result) internal view returns (bytes32) {
        return _resultDigest(block.chainid, registry, result);
    }

    function _resultDigest(uint256 chainId, address registry, IOprfKeyRegistryV3.Result memory result)
        internal
        pure
        returns (bytes32)
    {
        string memory types = string.concat(
            '"types":{"EIP712Domain":[{"name":"chainId","type":"uint256"},',
            '{"name":"verifyingContract","type":"address"}],',
            '"Result":[{"name":"sessionId","type":"uint32"},{"name":"oprfKeyId","type":"uint160"},',
            '{"name":"oprfPublicKey","type":"Affine"},{"name":"transcriptHash","type":"bytes32"}],',
            '"Affine":[{"name":"x","type":"uint256"},{"name":"y","type":"uint256"}]},"primaryType":"Result",'
        );
        string memory domain = string.concat(
            '"domain":{"chainId":"', vm.toString(chainId), '","verifyingContract":"', vm.toString(registry), '"},'
        );
        string memory message = string.concat(
            '"message":{"sessionId":"',
            vm.toString(uint256(result.sessionId)),
            '","oprfKeyId":"',
            vm.toString(uint256(result.oprfKeyId)),
            '","oprfPublicKey":{"x":"',
            vm.toString(result.oprfPublicKey.x),
            '","y":"',
            vm.toString(result.oprfPublicKey.y),
            '"},"transcriptHash":"',
            vm.toString(result.transcriptHash),
            '"}'
        );
        return vm.eip712HashTypedData(string.concat("{", types, domain, message, "}"));
    }
}

/// @dev Deploys V3 by upgrading a V2 deployment, and runs a V2 key generation to have state to preserve.
abstract contract OprfKeyRegistryV3TestBase is ResultSigner {
    uint16 internal constant THRESHOLD = 2;
    uint16 internal constant NUM_PEERS = 3;

    // Producer bitmasks of the three parties: bit `i` is party `i`.
    uint64 internal constant PARTIES_0_AND_1 = 3;
    uint64 internal constant PARTIES_0_AND_2 = 5;
    uint64 internal constant PARTIES_1_AND_2 = 6;
    uint64 internal constant ALL_PARTIES = 7;

    uint256 internal constant ALICE_KEY = 0xA11CE;
    uint256 internal constant BOB_KEY = 0xB0B;
    uint256 internal constant CAROL_KEY = 0xCA401;

    // The peers, in party id order. Their keys sign the results of the sessions.
    address internal alice = vm.addr(ALICE_KEY);
    address internal bob = vm.addr(BOB_KEY);
    address internal carol = vm.addr(CAROL_KEY);
    address internal taceoAdmin = address(0x4);
    // The address of the test contract, so the test contract is the owner.
    address internal initOwner = 0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496;

    /// @dev V2 behind a proxy, without registered peers.
    function _deployV2(uint16 threshold, uint16 numPeers) internal returns (OprfKeyRegistryV2) {
        bytes memory initData = abi.encodeWithSelector(
            OprfKeyRegistry.initialize.selector, initOwner, taceoAdmin, new VerifierKeyGen13(), threshold, numPeers
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(new OprfKeyRegistryV2()), initData);
        return OprfKeyRegistryV2(address(proxy));
    }

    /// @dev V2 behind a proxy with the three peers registered.
    function _deployV2WithPeers() internal returns (OprfKeyRegistryV2) {
        OprfKeyRegistryV2 registry = _deployV2(THRESHOLD, NUM_PEERS);

        address[] memory peers = new address[](NUM_PEERS);
        peers[0] = alice;
        peers[1] = bob;
        peers[2] = carol;
        registry.registerOprfPeers(peers);
        return registry;
    }

    function _upgradeToV3(OprfKeyRegistryV2 registryV2, uint32 firstSessionId)
        internal
        returns (UnreleasedOprfKeyRegistryV3)
    {
        return _upgradeToV3(registryV2, new UnreleasedOprfKeyRegistryV3(), firstSessionId);
    }

    /// @dev Takes a deployed implementation and makes a single call, so that a preceding `vm.expectRevert` or
    /// `vm.expectEmit` applies to the upgrade and not to the deployment of the implementation.
    function _upgradeToV3(
        OprfKeyRegistryV2 registryV2,
        UnreleasedOprfKeyRegistryV3 implementation,
        uint32 firstSessionId
    ) internal returns (UnreleasedOprfKeyRegistryV3) {
        bytes memory initData = abi.encodeCall(UnreleasedOprfKeyRegistryV3.initializeV3, (firstSessionId));
        registryV2.upgradeToAndCall(address(implementation), initData);
        return UnreleasedOprfKeyRegistryV3(address(registryV2));
    }

    /// @dev The signatures of all peers over a result, in party id order.
    function _signByAllPeers(address registry, IOprfKeyRegistryV3.Result memory result)
        internal
        view
        returns (bytes[] memory signatures)
    {
        bytes32 digest = _resultDigest(registry, result);
        signatures = new bytes[](NUM_PEERS);
        signatures[0] = _sign(ALICE_KEY, digest);
        signatures[1] = _sign(BOB_KEY, digest);
        signatures[2] = _sign(CAROL_KEY, digest);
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
