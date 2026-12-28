// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {AleaToken} from "../../contracts/AleaToken.sol";

contract AleaTokenTest is Test {
    AleaToken token;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address wheel = makeAddr("wheel");

    function setUp() public {
        token = new AleaToken(); // This test acts as the deploying vault.
    }

    function testMetadataAndInitialSupply() public view {
        assertEq(token.vault(), address(this));
        assertEq(token.name(), "Rota Aleae");
        assertEq(token.symbol(), "ALEA");
        assertEq(token.decimals(), 0);
        assertEq(token.totalSupply(), 0);
    }

    function testOnlyVaultCanMint() public {
        vm.expectRevert(AleaToken.OnlyVault.selector);
        vm.prank(alice);
        token.mint(alice, 1);
    }

    function testOnlyVaultCanBurnEvenWithWheelApproval() public {
        token.mint(alice, 1);
        vm.prank(alice);
        token.approve(wheel, 1);

        vm.expectRevert(AleaToken.OnlyVault.selector);
        vm.prank(wheel);
        token.burnForSpin(alice, wheel);

        assertEq(token.balanceOf(alice), 1);
        assertEq(token.allowance(alice, wheel), 1);
    }

    function testTransfer() public {
        token.mint(alice, 2);
        vm.prank(alice);
        token.transfer(bob, 1);
        assertEq(token.balanceOf(alice), 1);
        assertEq(token.balanceOf(bob), 1);
        assertEq(token.totalSupply(), 2);
    }

    function testTenCreditsOneApprovalAndTenSpins() public {
        token.mint(alice, 10);
        vm.prank(alice);
        token.approve(wheel, 10);

        for (uint256 remaining = 10; remaining > 0; --remaining) {
            token.burnForSpin(alice, wheel);
            assertEq(token.balanceOf(alice), remaining - 1);
            assertEq(token.allowance(alice, wheel), remaining - 1);
            assertEq(token.totalSupply(), remaining - 1);
        }
    }

    function testRevokedApprovalPreventsBurn() public {
        token.mint(alice, 2);
        vm.startPrank(alice);
        token.approve(wheel, 2);
        token.approve(wheel, 0);
        vm.stopPrank();

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, wheel, 0, 1));
        token.burnForSpin(alice, wheel);
        assertEq(token.balanceOf(alice), 2);
        assertEq(token.totalSupply(), 2);
    }

    function testApprovalForBobDoesNotAuthorizeWheel() public {
        token.mint(alice, 2);
        vm.prank(alice);
        token.approve(bob, 2);

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, wheel, 0, 1));
        token.burnForSpin(alice, wheel);
        assertEq(token.allowance(alice, bob), 2);
    }

    function testInsufficientBalancePreservesAllowanceAfterTransfer() public {
        token.mint(alice, 1);
        vm.startPrank(alice);
        token.approve(wheel, 1);
        token.transfer(bob, 1);
        vm.stopPrank();

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, alice, 0, 1));
        token.burnForSpin(alice, wheel);
        assertEq(token.allowance(alice, wheel), 1);
        assertEq(token.allowance(bob, wheel), 0);
        assertEq(token.balanceOf(bob), 1);
        assertEq(token.totalSupply(), 1);
    }

    function testUnlimitedApprovalSurvivesBurn() public {
        token.mint(alice, 2);
        vm.prank(alice);
        token.approve(wheel, type(uint256).max);
        token.burnForSpin(alice, wheel);
        assertEq(token.allowance(alice, wheel), type(uint256).max);
        assertEq(token.balanceOf(alice), 1);
    }

    function testFuzzSupplyAfterMintTransferAndSpin(uint128 aliceCredits, uint128 bobCredits, uint128 sent) public {
        uint256 issued = uint256(aliceCredits) + 1;
        uint256 amount = bound(sent, 1, issued);
        token.mint(alice, issued);
        token.mint(bob, bobCredits);
        vm.prank(alice);
        token.transfer(bob, amount);
        vm.prank(bob);
        token.approve(wheel, 1);
        token.burnForSpin(bob, wheel);

        assertEq(token.balanceOf(alice), issued - amount);
        assertEq(token.balanceOf(bob), bobCredits + amount - 1);
        assertEq(token.totalSupply(), issued + bobCredits - 1);
        assertEq(token.totalSupply(), token.balanceOf(alice) + token.balanceOf(bob));
    }
}
