// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {NetworkConfig} from "../NetworkConfig.sol";
import {RotaVault} from "../RotaVault.sol";

/// @title Anvil-only test vault
/// @notice Restricts RotaVault deployment to Anvil.
contract DemoVault is RotaVault {
    constructor(address owner) RotaVault(owner) {
        if (block.chainid != NetworkConfig.ANVIL) revert InvalidLocalSetup();
    }
}
