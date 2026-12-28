// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {NetworkConfig} from "../contracts/NetworkConfig.sol";
import {Script} from "forge-std/Script.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/dev/interfaces/IVRFCoordinatorV2Plus.sol";

import {RotaVault} from "../contracts/RotaVault.sol";
import {SEPOLIA_COORDINATOR} from "../contracts/SepoliaVRF.sol";
import {MockRandomness} from "../contracts/mocks/MockRandomness.sol";

/// @title Foundry entry point for Anvil and Ethereum Sepolia
/// @dev Deployment, wheel setup and consumer registration are separate transactions.
contract DeployRotaVault is Script {
    error UnsupportedChain(uint256 chainId);
    error NotSubscriptionOwner();
    error UnfundedSubscription();

    /// @notice Use disposable Anvil accounts or the owner of a Sepolia ETH-funded Sepolia subscription.
    /// @return vault New vault controlled by the script sender.
    function run() external returns (RotaVault vault) {
        return deploy(block.chainid == NetworkConfig.SEPOLIA ? vm.envUint("VRF_SUBSCRIPTION_ID") : 0);
    }

    /// @dev Explicit input keeps fork and unit tests independent of the process environment.
    /// @param subId Native-funded subscription on Sepolia. Ignored on Anvil.
    /// @return vault Vault with its wheel configured.
    function deploy(uint256 subId) public returns (RotaVault vault) {
        return _deploy(subId, msg.sender);
    }

    function _deploy(uint256 subId, address sender) internal returns (RotaVault vault) {
        bool local = block.chainid == NetworkConfig.ANVIL;
        if (!local && block.chainid != NetworkConfig.SEPOLIA) revert UnsupportedChain(block.chainid);

        IVRFCoordinatorV2Plus coordinator = IVRFCoordinatorV2Plus(SEPOLIA_COORDINATOR);
        if (!local) {
            (, uint96 nativeBalance,, address owner,) = coordinator.getSubscription(subId);
            if (owner != sender) revert NotSubscriptionOwner();
            if (nativeBalance < NetworkConfig.INITIAL_SUBSCRIPTION_BALANCE) revert UnfundedSubscription();
        }

        vm.startBroadcast(sender);
        vault = new RotaVault(sender);
        if (local) {
            vault.enableLocalWheel(address(new MockRandomness(vault)));
        } else {
            address consumer = address(vault.enableSepoliaWheel(subId).provider());
            coordinator.addConsumer(subId, consumer);
        }
        vm.stopBroadcast();
    }
}
