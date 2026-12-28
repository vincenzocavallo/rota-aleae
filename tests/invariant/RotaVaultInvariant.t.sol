// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;
import {Test} from "forge-std/Test.sol";
import {RotaVault} from "../../contracts/RotaVault.sol";

import {MockRandomness} from "../../contracts/mocks/MockRandomness.sol";
import {RotaWheel} from "../../contracts/RotaWheel.sol";
import {AleaToken} from "../../contracts/AleaToken.sol";

/// @dev Generate valid actions and maintain an independent ledger for ten buyers.
contract VaultActions is Test {
    RotaVault public immutable vault;
    address private immutable admin = makeAddr("admin");
    address[10] public buyers;
    RotaWheel private immutable wheel;
    AleaToken private immutable token;
    MockRandomness private immutable mock;
    uint256[] private pending;
    mapping(uint256 => address) private playerFor;
    mapping(address => uint256) public owed;
    mapping(address => uint256) private credits;
    uint256 public spins;
    uint256 public paid;
    uint256 public awarded;
    uint256 public sold;
    uint256 public fees;
    uint256 public contributions;
    uint256 public funding;
    uint256 public surplus;

    constructor() {
        vault = new RotaVault(admin); // Use the real token and vault
        token = vault.token();
        mock = new MockRandomness(vault);
        vm.prank(admin);
        wheel = vault.enableLocalWheel(address(mock));
        for (uint256 i; i < buyers.length; ++i) {
            buyers[i] = makeAddr(vm.toString(i)); // Separate wallets
        }
    }

    function buy(uint256 index, uint256 raw) external {
        address buyer = buyers[index % buyers.length]; // Select a wallet
        uint256 amount = bound(raw, 0.1 ether, 10 ether); // Include fractional change
        vm.deal(buyer, amount); // Supply local test ETH
        vm.prank(buyer);
        vault.deposit{value: amount}();
        uint256 count = amount / 0.1 ether; // Expected whole credits
        sold += count;
        credits[buyer] += count;
        fees += count * 0.01 ether;
        contributions += count * 0.09 ether;
        assertEq(buyer.balance, amount % 0.1 ether); // Refund every unspent wei
    }

    function spin(uint256 seed) external {
        for (uint256 i; i < buyers.length; ++i) {
            address player = buyers[(seed % buyers.length + i) % buyers.length];
            if (credits[player] == 0) continue;
            vm.startPrank(player);
            token.approve(address(wheel), 1);
            uint256 id = wheel.spin();
            vm.stopPrank();
            assertEq(id, ++spins);
            --credits[player];
            assertEq(token.balanceOf(player), credits[player]);
            assertEq(vault.pendingPlayer(id), player);
            playerFor[id] = player;
            pending.push(id);
            return;
        }
    }

    function pendingCount() external view returns (uint256) {
        return pending.length;
    }

    function resolve(uint256 seed, uint256 word) external {
        if (pending.length == 0) return;
        uint256 index = seed % pending.length;
        uint256 id = pending[index];
        pending[index] = pending[pending.length - 1];
        pending.pop();
        address player = playerFor[id];
        uint256 slot = word % 1000;
        uint256 prize = slot < 570 ? 0 : slot < 995 ? 0.2 ether : slot < 999 ? 0.5 ether : 1 ether;
        mock.fulfill(id, word);
        owed[player] += prize;
        awarded += prize;
        assertEq(vault.pendingPlayer(id), address(0));
    }

    function claim(uint256 seed) external {
        uint256 pool = funding + contributions - paid;
        for (uint256 i; i < buyers.length; ++i) {
            address player = buyers[(seed % buyers.length + i) % buyers.length];
            if (owed[player] == 0) continue;
            uint256 amount = owed[player] < pool ? owed[player] : pool;
            uint256 beforeBalance = player.balance;
            if (pool == 0) vm.expectRevert(RotaVault.EmptyPool.selector);
            vm.prank(player);
            vault.claim();
            assertEq(player.balance, beforeBalance + amount);
            owed[player] -= amount;
            paid += amount;
            return;
        }
    }

    function collectFees() external {
        if (fees == 0) return; // Skip empty fees
        uint256 beforeBalance = admin.balance;
        vm.prank(admin);
        vault.claimFees();
        assertEq(admin.balance, beforeBalance + fees); // Pay only accrued fees
        fees = 0;
    }

    /// @notice Add the entire payment to prize liquidity without issuing credits.
    function fill(uint96 amount) external {
        vm.deal(admin, amount);
        vm.prank(admin);
        vault.fill{value: amount}();
        funding += amount; // Entire payment funds prizes
    }

    function unsolicitedEth(uint96 amount) external {
        vm.deal(address(vault), address(vault).balance + amount); // Simulate forced ETH
        surplus += amount; // Keep it outside the prize pool
    }
}

contract RotaVaultInvariantTest is Test {
    VaultActions private actions;
    RotaVault private vault;

    function setUp() public {
        actions = new VaultActions();
        vault = actions.vault();
        targetContract(address(actions)); // Only generate modeled actions
    }

    function invariant_ledgerMatchesVault() public view {
        uint256 outstanding;
        for (uint256 i; i < 10; ++i) {
            address player = actions.buyers(i);
            assertEq(vault.claimableBalance(player), actions.owed(player));
            outstanding += actions.owed(player);
        }
        assertEq(vault.openSpins(), actions.pendingCount());
        assertEq(vault.totalClaimable(), outstanding);
        assertEq(outstanding, actions.awarded() - actions.paid());
        assertEq(vault.token().totalSupply(), actions.sold() - actions.spins());
        assertEq(vault.adminFees(), actions.fees());
        uint256 pool = actions.funding() + actions.contributions() - actions.paid();
        assertEq(vault.availablePool(), pool);
        assertEq(address(vault).balance, pool + actions.fees() + actions.surplus());
    }
}
