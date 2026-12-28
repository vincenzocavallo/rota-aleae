// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;
import {NetworkConfig} from "../../contracts/NetworkConfig.sol";
import {Test} from "forge-std/Test.sol";
import {DeployRotaVault} from "../../scripts/DeployRotaVault.s.sol";
import {SEPOLIA_COORDINATOR} from "../../contracts/SepoliaVRF.sol";
import {RotaVault} from "../../contracts/RotaVault.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/contracts/src/v0.8/vrf/dev/interfaces/IVRFCoordinatorV2Plus.sol";

contract ForkDeployment is DeployRotaVault {
    function simulate(uint256 id, address owner) external returns (RotaVault) {
        return _deploy(id, owner);
    }
}

contract ConfiguredDeploymentTest is Test {
    function testSepoliaForkDepositConfigured() public {
        string memory rpc = vm.envOr("SEPOLIA_RPC_URL", string(""));
        uint256 id = vm.envOr("VRF_SUBSCRIPTION_ID", uint256(0));
        if (bytes(rpc).length == 0 || id == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);
        assertEq(block.chainid, NetworkConfig.SEPOLIA);
        IVRFCoordinatorV2Plus c = IVRFCoordinatorV2Plus(SEPOLIA_COORDINATOR);
        (,,, address owner,) = c.getSubscription(id);
        RotaVault vault = new ForkDeployment().simulate(id, owner);
        assertEq(vault.admin(), owner);
        (,,,, address[] memory consumers) = c.getSubscription(id);
        assertEq(consumers[consumers.length - 1], address(vault.wheel().provider()));
    }
}
