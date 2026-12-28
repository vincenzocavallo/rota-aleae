// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;
import {NetworkConfig} from "../../contracts/NetworkConfig.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/dev/interfaces/IVRFCoordinatorV2Plus.sol";
import {SEPOLIA_COORDINATOR} from "../../contracts/SepoliaVRF.sol";
import {DeployRotaVault} from "../../scripts/DeployRotaVault.s.sol";
import {Test} from "forge-std/Test.sol";
import {RotaVault} from "../../contracts/RotaVault.sol";

contract RotaVaultForkTest is Test {
    /// @dev The deployment and deposit run on a local fork.
    function testSepoliaForkDeposit() public {
        string memory rpc = vm.envOr("SEPOLIA_RPC_URL", string("")); // Read the optional RPC URL
        if (bytes(rpc).length == 0) {
            vm.skip(true); // Mark this test as skipped
            return; // Exit before creating a fork
        }
        vm.createSelectFork(rpc); // Select a local Sepolia fork
        assertEq(block.chainid, NetworkConfig.SEPOLIA, "RPC is not Sepolia"); // Verify the network
        // Register a consumer on the fork only. No off-chain oracle runs here.
        IVRFCoordinatorV2Plus coordinator = IVRFCoordinatorV2Plus(SEPOLIA_COORDINATOR);
        uint256 subId = coordinator.createSubscription();
        vm.deal(address(this), 1 ether);
        coordinator.fundSubscriptionWithNative{value: 1 ether}(subId);
        RotaVault vault = new DeployRotaVault().deploy(subId);
        assertEq(vault.admin(), address(this));
        address consumer = address(vault.wheel().provider());
        (,,,, address[] memory consumers) = coordinator.getSubscription(subId);
        assertEq(consumers[0], consumer);
        vm.deal(address(this), 1 ether);
        vault.fillRefundPool{value: 0.2 ether}();
        // A deterministic deployment address can already hold ETH on the fork.
        uint256 initialBalance = address(vault).balance;
        address user = makeAddr("fork user"); // Create a simulated user
        vm.deal(user, 0.1 ether); // Fund the user locally
        vm.prank(user); // Call as the user
        vault.deposit{value: 0.1 ether}(); // Deposit 0.1 ETH
        assertEq(vault.token().balanceOf(user), 1); // Check for 1 ALEA
        assertEq(address(vault).balance, initialBalance + 0.1 ether);
        assertEq(vault.availablePool(), 0.09 ether);
        assertEq(vault.adminFees(), 0.01 ether);

        // Only the fork receives funds. A live oracle callback is outside this test.
        assertFalse(coordinator.pendingRequestExists(subId));
        vm.startPrank(user);
        vault.token().approve(address(vault.wheel()), 1);
        uint256 spinId = vault.wheel().spin();
        vm.stopPrank();
        assertTrue(coordinator.pendingRequestExists(subId));
        assertEq(vault.pendingPlayer(spinId), user);
        assertEq(vault.token().balanceOf(user), 0);
        assertEq(vault.totalClaimable(), 0);
    }
}
