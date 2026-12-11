// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {Test} from "forge-std/Test.sol";
import {UnreleasedOprfKeyRegistryV3} from "../src/UnreleasedOprfKeyRegistryV3.sol";

/// @dev Deploys V3 behind a proxy.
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
}
