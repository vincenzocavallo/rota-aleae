// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {NetworkConfig} from "../../contracts/NetworkConfig.sol";
import {Test} from "forge-std/Test.sol";
import {DemoVault} from "../../contracts/mocks/DemoVault.sol";
import {MockRandomness} from "../../contracts/mocks/MockRandomness.sol";
import {RotaWheel} from "../../contracts/RotaWheel.sol";
import {RotaVault} from "../../contracts/RotaVault.sol";

contract DemoVaultTest is Test {
    function testDemoSectors() public {
        DemoVault vault = new DemoVault(address(this));
        MockRandomness mock = new MockRandomness(vault);
        RotaWheel wheel = vault.enableLocalWheel(address(mock));
        vault.deposit{value: 0.4 ether}();
        vault.token().approve(address(wheel), 4);
        mock.fulfill(wheel.spin(), 499);
        mock.fulfill(wheel.spin(), 750);
        mock.fulfill(wheel.spin(), 995);
        mock.fulfill(wheel.spin(), 999);
        assertEq(vault.totalClaimable(), 1.7 ether);
    }

    receive() external payable {}

    function testClaimBetweenSingleSpinsAfterBulkPurchase() public {
        DemoVault vault = new DemoVault(address(this));
        MockRandomness mock = new MockRandomness(vault);
        RotaWheel wheel = vault.enableLocalWheel(address(mock));
        vault.deposit{value: 1 ether}();
        assertEq(vault.token().balanceOf(address(this)), 10);
        vault.token().approve(address(wheel), 10);
        mock.fulfill(wheel.spin(), 750);
        uint256 beforeClaim = address(this).balance;
        vault.claim();
        assertEq(address(this).balance, beforeClaim + 0.2 ether);
        assertEq(vault.token().balanceOf(address(this)), 9);
        assertEq(vault.token().allowance(address(this), address(wheel)), 9);
        mock.fulfill(wheel.spin(), 0);
        assertEq(vault.token().balanceOf(address(this)), 8);
        assertEq(vault.token().allowance(address(this), address(wheel)), 8);
    }

    function testOnlyOperatorCanResolvePendingDemoSpin() public {
        DemoVault vault = new DemoVault(address(this));
        MockRandomness mock = new MockRandomness(vault);
        RotaWheel wheel = vault.enableLocalWheel(address(mock));
        vault.deposit{value: 0.1 ether}();
        vault.token().approve(address(wheel), 1);
        uint256 id = wheel.spin();

        vm.expectRevert(MockRandomness.Unauthorized.selector);
        vm.prank(makeAddr("other"));
        mock.fulfill(id, 999);
        assertEq(vault.pendingPlayer(id), address(this));
        assertEq(vault.totalClaimable(), 0);

        mock.fulfill(id, 0);
        assertEq(vault.pendingPlayer(id), address(0));
        vm.expectRevert(RotaVault.UnknownRequest.selector);
        mock.fulfill(id, 999);
        assertEq(vault.totalClaimable(), 0);
    }

    function testDemoRejectsSepolia() public {
        vm.chainId(NetworkConfig.SEPOLIA);
        vm.expectRevert(RotaVault.InvalidLocalSetup.selector);
        new DemoVault(address(this));
    }
}
