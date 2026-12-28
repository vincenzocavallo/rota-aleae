// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;
import {NetworkConfig} from "../../contracts/NetworkConfig.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/dev/interfaces/IVRFCoordinatorV2Plus.sol";
import {Vm} from "forge-std/Vm.sol";
import {SepoliaVRF, SEPOLIA_COORDINATOR} from "../../contracts/SepoliaVRF.sol";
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
        vm.recordLogs();
        uint256 spinId = vault.wheel().spin();
        vm.stopPrank();
        assertTrue(coordinator.pendingRequestExists(subId));
        assertEq(vault.pendingPlayer(spinId), user);
        assertEq(vault.token().balanceOf(user), 0);
        assertEq(vault.totalClaimable(), 0);
        _checkCallback(vault, SepoliaVRF(consumer), user, vm.getRecordedLogs());
    }

    function _checkCallback(RotaVault vault, SepoliaVRF adapter, address user, Vm.Log[] memory logs) private {
        uint256 requestId;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(adapter) && logs[i].topics[0] == keccak256("Requested(uint256,uint256)")) {
                requestId = uint256(logs[i].topics[1]);
            }
        }
        assertNotEq(requestId, 0);
        adapter.configureBilling(adapter.keyHash(), adapter.minSubscriptionBalance());
        uint32 budget = adapter.callbackGasLimit();
        // Exercise the consumer ABI without claiming a real oracle fulfillment.
        uint256 snapshot = vm.snapshotState();
        _respond(
            vault,
            adapter,
            requestId,
            budget,
            57192615546113428970363874116189638240790922490860078593988497375436895518051
        );
        assertEq(vault.totalClaimable(), 0);
        assertTrue(vm.revertToStateAndDelete(snapshot));
        vm.deal(address(this), 1 ether);
        vault.fill{value: 1 ether}();
        uint256[3] memory slots = [uint256(570), 995, 999];
        uint256[3] memory awards = [uint256(0.2 ether), 0.5 ether, 1 ether];
        for (uint256 i; i < slots.length; ++i) {
            snapshot = vm.snapshotState();
            _respond(vault, adapter, requestId, budget, slots[i]);
            assertEq(vault.claimableBalance(user), awards[i]);
            uint256 beforeBalance = user.balance;
            vm.prank(user);
            vault.claim();
            assertEq(user.balance, beforeBalance + awards[i]);
            assertEq(vault.availablePool(), 1.09 ether - awards[i]);
            assertEq(vault.totalClaimable(), 0);
            assertEq(vault.adminFees(), 0.01 ether);
            assertEq(vault.refundPool(), 0.2 ether);
            assertTrue(vm.revertToStateAndDelete(snapshot));
        }
    }

    function _respond(RotaVault vault, SepoliaVRF adapter, uint256 requestId, uint32 budget, uint256 word) private {
        uint256[] memory words = new uint256[](1);
        words[0] = word;
        vm.cool(address(vault.wheel()));
        vm.cool(address(vault));
        vm.cool(address(adapter));
        vm.prank(SEPOLIA_COORDINATOR);
        adapter.rawFulfillRandomWords{gas: budget}(requestId, words);
        assertEq(vault.openSpins(), 0);
        assertEq(vault.reservedRefunds(), 0);
        assertEq(vault.pendingPlayer(1), address(0));
    }
}
