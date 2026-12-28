// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;
import {Test} from "forge-std/Test.sol";
import {RotaVault} from "../../contracts/RotaVault.sol";
import {AleaToken} from "../../contracts/AleaToken.sol";

contract RotaVaultTest is Test {
    RotaVault vault; // Holds test ETH
    AleaToken token; // Tracks ALEA
    address alice = makeAddr("alice"); // Buyer
    address admin = makeAddr("admin"); // Fee recipient
    event Deposited(address indexed player, uint256 amount, uint256 credits, uint256 remainder);

    function setUp() public {
        vault = new RotaVault(admin); // Deploy both contracts
        token = vault.token(); // Get the associated token
        vm.deal(alice, 1 ether); // Fund the buyer
    }

    function testRejectsMissingAdmin() public {
        vm.expectRevert(RotaVault.InvalidAdmin.selector);
        new RotaVault(address(0));
    }

    function testEmptyFeeWithdrawal() public {
        vm.expectRevert(RotaVault.NothingToClaim.selector);
        vm.prank(admin);
        vault.claimFees();
    }

    function testImmediateRefundAndSeparateFees() public {
        vm.expectEmit(true, false, false, true, address(vault)); // Match player and amounts
        emit Deposited(alice, 0.13 ether, 1, 0.03 ether); // Expected receipt
        vm.prank(alice); // Buy as Alice
        vault.deposit{value: 0.13 ether}(); // Buy one credit
        assertEq(token.balanceOf(alice), 1); // One whole ALEA
        assertEq(vault.claimableBalance(alice), 0); // No debt for change
        vm.startPrank(alice); // Act as the buyer
        vm.expectRevert(RotaVault.Unauthorized.selector); // Protect fees
        vault.claimFees(); // Try as a player
        assertEq(alice.balance, 0.9 ether); // Only the purchase cost remains spent
        vm.expectRevert(RotaVault.NothingToClaim.selector); // Prevent double payment
        vault.claim(); // Change was already paid
        vm.stopPrank(); // Restore caller
        vm.prank(admin); // Act as admin
        vault.claimFees(); // Collect only fees
        assertEq(admin.balance, 0.01 ether); // Check payment
        assertEq(vault.adminFees(), 0); // Clear accrued fees
        assertEq(vault.totalClaimable(), 0); // Clear player liabilities
        assertEq(address(vault).balance, 0.09 ether); // Preserve prize liquidity
    }

    function testFuzzDeposit(uint96 raw) public {
        uint256 amount = bound(raw, 0.1 ether, type(uint96).max); // Valid purchase
        vm.deal(alice, amount); // Fund the generated deposit
        vm.prank(alice); // Call as Alice
        vault.deposit{value: amount}(); // Purchase credits
        uint256 count = amount / 0.1 ether; // Whole credits
        assertEq(token.totalSupply(), count); // Verify issuance
        assertEq(vault.adminFees(), count * 0.01 ether); // Fee per credit
        assertEq(vault.availablePool(), count * 0.09 ether); // Pool contribution per credit
        assertEq(alice.balance, amount % 0.1 ether); // Verify immediate refund
        assertEq(vault.totalClaimable(), 0);
        assertEq(vault.availablePool() + vault.adminFees() + vault.totalClaimable(), address(vault).balance); // Account for every wei
    }

    function testFuzzBelowMinimum(uint64 raw) public {
        uint256 amount = bound(raw, 0, 0.1 ether - 1); // Include zero
        vm.expectRevert(RotaVault.BelowMinimum.selector); // Require a whole credit
        vault.deposit{value: amount}(); // Attempt purchase
    }

    function testFill() public {
        vm.expectRevert(RotaVault.Unauthorized.selector); // Require admin
        vault.fill{value: 1 ether}(); // Reject outsider
        vm.deal(admin, 3 ether); // Fund admin
        vm.prank(admin); // Use admin permissions
        vault.fill{value: 3 ether}(); // Add liquidity
        assertEq(vault.availablePool(), 3 ether); // Allocate full payment
        assertEq(vault.adminFees(), 0); // No fee
        assertEq(token.totalSupply(), 0); // No credits
    }

    function testDirectEthTransferReverts() public {
        (bool success,) = address(vault).call{value: 1 ether}(""); // Skip deposit
        assertFalse(success); // Reject plain ETH
    }

    bool private retry;
    bytes4 private nestedError;

    receive() external payable {
        if (!retry) revert(); // Reject ordinary payments in the rollback test
        retry = false; // Attempt only one nested claim
        try vault.claim() {}
        catch (bytes memory reason) {
            nestedError = bytes4(reason); // Record the nested revert
        }
    }

    function testRefundBlocksReentry() public {
        retry = true;
        vault.deposit{value: 0.13 ether}();
        assertEq(nestedError, bytes4(keccak256("ReentrancyGuardReentrantCall()")));
        assertEq(address(vault).balance, 0.1 ether);
    }

    function testRejectedRefundRollsBackPurchase() public {
        vm.expectRevert(RotaVault.PaymentFailed.selector);
        vault.deposit{value: 0.13 ether}();
        assertEq(vault.adminFees(), 0);
        assertEq(vault.availablePool(), 0);
        assertEq(token.totalSupply(), 0);
        assertEq(address(vault).balance, 0);
        vault.deposit{value: 0.1 ether}(); // Exact payment requires no callback
        assertEq(token.totalSupply(), 1);
    }

    function testMultipleDepositsAndSeparateAccounts() public {
        vm.startPrank(alice);
        vault.deposit{value: 0.18 ether}();
        vault.deposit{value: 0.13 ether}();
        vm.stopPrank();
        vm.deal(admin, 1 ether);
        vm.prank(admin);
        vault.deposit{value: 0.25 ether}();
        assertEq(alice.balance, 0.8 ether);
        assertEq(admin.balance, 0.8 ether);
        assertEq(vault.totalClaimable(), 0);
        assertEq(token.balanceOf(alice), 2);
        assertEq(token.totalSupply(), 4);
    }

    function testFixedSplitBeforeWheelSetup() public {
        assertEq(vault.TOKEN_PRICE(), 0.1 ether);
        assertEq(vault.ADMIN_FEE(), 0.01 ether);
        assertEq(address(vault.wheel()), address(0));
        vm.prank(alice);
        vault.deposit{value: 1 ether}();
        assertEq(token.balanceOf(alice), 10);
        assertEq(vault.adminFees(), 0.1 ether);
        assertEq(vault.availablePool(), 0.9 ether);
    }
}
