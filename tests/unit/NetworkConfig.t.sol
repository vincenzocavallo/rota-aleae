// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {NetworkConfig} from "../../contracts/NetworkConfig.sol";

contract NetworkConfigTest is Test {
    function testSupportedChainIds() public pure {
        assertEq(NetworkConfig.ANVIL, 31337);
        assertEq(NetworkConfig.SEPOLIA, 11155111);
    }
}
