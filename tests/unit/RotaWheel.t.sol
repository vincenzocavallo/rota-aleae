// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;
import {NetworkConfig} from "../../contracts/NetworkConfig.sol";
import {Test} from "forge-std/Test.sol";
import {RotaVault} from "../../contracts/RotaVault.sol";
import {RotaWheel} from "../../contracts/RotaWheel.sol";
import {AleaToken} from "../../contracts/AleaToken.sol";
import {MockRandomness} from "../../contracts/mocks/MockRandomness.sol";

contract RotaWheelTest is Test {
    RotaVault vault;
    RotaWheel wheel;
    AleaToken token;
    MockRandomness mock;

    function setUp() public {
        vault = new RotaVault(address(this)); // Admin funds the pool
        token = vault.token();
        mock = new MockRandomness(vault);
        wheel = vault.enableLocalWheel(address(mock)); // Local chain only
    }

    function buy(uint256 i) internal returns (address player) {
        player = address(uint160(1000 + i)); // Distinct buyers
        vm.deal(player, 0.13 ether);
        vm.startPrank(player);
        vault.deposit{value: 0.13 ether}(); // Refund change immediately
        token.approve(address(wheel), 1); // Authorize one burn
        vm.stopPrank();
    }

    function testAccumulatedPrizesCanBeClaimedAboveSingleSpinCap() public {
        vault.deposit{value: 2 ether}();
        token.approve(address(wheel), 20);
        for (uint256 i; i < 20; ++i) mock.fulfill(wheel.spin(), 999);
        assertEq(vault.claimableBalance(address(this)), 20 ether);

        vault.fill{value: 6.2 ether}(); // Ticket sales already contributed 1.8 ETH.
        uint256 beforeClaim = address(this).balance;
        vault.claim();
        assertEq(address(this).balance, beforeClaim + 8 ether);
        assertEq(vault.claimableBalance(address(this)), 12 ether);
        assertEq(vault.totalClaimable(), 12 ether);

        vault.fill{value: 12 ether}();
        beforeClaim = address(this).balance;
        vault.claim();
        assertEq(address(this).balance, beforeClaim + 12 ether);
        assertEq(vault.totalClaimable(), 0);
        assertEq(vault.adminFees(), 0.2 ether);
    }

    function testFiveJackpotsPaidInClaimOrder() public {
        vault.fill{value: 3 ether}();
        address[5] memory players;
        for (uint256 i; i < 5; ++i) {
            players[i] = buy(i);
            vm.prank(players[i]);
            assertEq(wheel.spin(), i + 1);
        }
        for (uint256 id = 5; id > 0; --id) mock.fulfill(id, 999);
        assertEq(vault.totalClaimable(), 5 ether);
        assertEq(vault.availablePool(), 3.45 ether);
        for (uint256 i = 4; i > 0; --i) {
            vm.prank(players[i]);
            vault.claim();
            assertEq(players[i].balance, i == 1 ? 0.48 ether : 1.03 ether);
        }
        assertEq(vault.claimableBalance(players[1]), 0.55 ether);
        assertEq(vault.availablePool(), 0);
        assertEq(address(vault).balance, 0.05 ether); // Admin fees remain separate
        vm.expectRevert(RotaVault.EmptyPool.selector);
        vm.prank(players[0]);
        vault.claim();
        assertEq(vault.totalClaimable(), 1.55 ether);
        vault.fill{value: 1.55 ether}();
        for (uint256 i; i < 2; ++i) {
            vm.prank(players[i]);
            vault.claim();
            assertEq(players[i].balance, 1.03 ether);
        }
        assertEq(vault.totalClaimable(), 0);
        assertEq(vault.availablePool(), 0);
    }

    function testTwoSpinsOneClaimAndDuplicateRejection() public {
        vault.fill{value: 1 ether}();
        vault.deposit{value: 0.2 ether}();
        token.approve(address(wheel), 2);
        uint256 id = wheel.spin();
        vm.expectRevert(RotaWheel.OnlyProvider.selector);
        wheel.fulfill(id, 999);
        mock.fulfill(id, 750); // 0.2 ETH
        mock.fulfill(wheel.spin(), 995); // 0.5 ETH
        vm.expectRevert(RotaVault.UnknownRequest.selector);
        mock.fulfill(id, 999);
        assertEq(vault.claimableBalance(address(this)), 0.7 ether);
        uint256 beforeBalance = address(this).balance;
        vault.claim();
        assertEq(address(this).balance, beforeBalance + 0.7 ether);
        assertEq(vault.availablePool(), 0.48 ether);
        vm.expectRevert(RotaVault.NothingToClaim.selector);
        vault.claim();
    }

    function testSpinWithEmptyPoolAndOutstandingDebt() public {
        vault.deposit{value: 0.2 ether}();
        token.approve(address(wheel), 2);
        mock.fulfill(wheel.spin(), 999);
        vault.claim();
        assertEq(vault.availablePool(), 0);
        assertEq(vault.totalClaimable(), 0.82 ether);
        mock.fulfill(wheel.spin(), 1999);
        assertEq(vault.claimableBalance(address(this)), 1.82 ether);
        assertEq(token.totalSupply(), 0);
    }

    function testMissingApprovalRollsBackRequest() public {
        vault.deposit{value: 0.1 ether}();
        vm.expectRevert();
        wheel.spin();
        assertEq(wheel.lastRequestId(), 0);
        assertEq(token.totalSupply(), 1);
    }

    function testPrizeDistribution() public view {
        uint256[11] memory prizes = [uint256(0), 2, 0, 5, 0, 2, 0, 5, 0, 2, 10];
        uint256[11] memory counts;
        uint256 total;
        for (uint256 i; i < 1000; ++i) {
            (uint256 sector, uint256 prize) = wheel.outcome(i);
            assertEq(prize, prizes[sector] * 0.1 ether);
            ++counts[sector];
            total += prize;
        }
        uint256[11] memory expected = [uint256(114), 142, 114, 2, 114, 142, 114, 2, 114, 141, 1];
        for (uint256 i; i < 11; ++i) assertEq(counts[i], expected[i]);
        assertEq(total, 88 ether);
        uint256 contributions = 1000 * (vault.TOKEN_PRICE() - vault.ADMIN_FEE());
        assertEq(contributions - total, 2 ether);
    }

    function testPrizeBoundaries() public view {
        uint256[8] memory slots = [uint256(0), 569, 570, 994, 995, 998, 999, 1000];
        uint256[8] memory sectors = [uint256(0), 8, 1, 5, 7, 3, 10, 0];
        for (uint256 i; i < slots.length; ++i) {
            (uint256 sector,) = wheel.outcome(slots[i]);
            assertEq(sector, sectors[i]);
            (uint256 repeated,) = wheel.outcome(slots[i] + 1000);
            assertEq(repeated, sector);
        }
    }

    function testOverCapSettlementPreservesPendingPlayer() public {
        vault.deposit{value: 0.1 ether}();
        token.approve(address(wheel), 1);
        uint256 id = wheel.spin();
        vm.expectRevert(RotaVault.InvalidPrize.selector);
        vm.prank(address(wheel));
        vault.settle(id, 1 ether + 1);
        assertEq(vault.pendingPlayer(id), address(this));
        mock.fulfill(id, 999);
        assertEq(vault.totalClaimable(), 1 ether);
    }

    function testLocalOnlyAndRestrictedCalls() public {
        RotaVault other = new RotaVault(address(this));
        vm.chainId(NetworkConfig.SEPOLIA);
        vm.expectRevert(RotaVault.InvalidLocalSetup.selector);
        other.enableLocalWheel(address(mock));
        vm.expectRevert(RotaVault.Unauthorized.selector);
        vault.openSpin(1, address(this));
        vm.expectRevert(RotaVault.Unauthorized.selector);
        vault.settle(1, 100);
        vm.expectRevert(MockRandomness.Unauthorized.selector);
        mock.request(1);
    }

    function testFuzzPending(uint256 seed) public {
        vault.deposit{value: 2 ether}(); // Twenty credits
        token.approve(address(wheel), 20);
        for (uint256 id = 1; id <= 20; ++id) wheel.spin();
        uint256 owed;
        for (uint256 id = 1; id <= 20; ++id) {
            uint256 word = uint256(keccak256(abi.encode(seed, id)));
            (, uint256 prize) = wheel.outcome(word);
            owed += prize;
            mock.fulfill(id, word);
            assertEq(vault.totalClaimable(), owed);
            assertEq(vault.pendingPlayer(id), address(0));
        }
        if (owed > 0) vault.claim();
        uint256 paid = owed < 1.8 ether ? owed : 1.8 ether;
        assertEq(vault.totalClaimable(), owed - paid);
        assertEq(vault.availablePool(), 1.8 ether - paid);
        assertEq(address(vault).balance, vault.availablePool() + vault.adminFees());
    }

    bool private rejectPayment;
    bool private nestedBlocked;

    receive() external payable {
        if (rejectPayment) revert();
        try vault.claim() {}
        catch (bytes memory reason) {
            nestedBlocked = bytes4(reason) == bytes4(keccak256("ReentrancyGuardReentrantCall()"));
        }
    }

    function testClaimRollbackAndReentry() public {
        vault.deposit{value: 0.1 ether}();
        token.approve(address(wheel), 1);
        uint256 prize = wheel.previewMaxPrize();
        mock.fulfill(wheel.spin(), 999);

        rejectPayment = true;
        vm.expectRevert(RotaVault.PaymentFailed.selector);
        vault.claim();
        assertEq(vault.claimableBalance(address(this)), prize);
        assertEq(vault.totalClaimable(), prize);
        rejectPayment = false;
        vault.claim();
        assertEq(vault.totalClaimable(), 0.91 ether);
        vault.fill{value: 0.91 ether}();
        vault.claim();
        assertTrue(nestedBlocked);
        assertEq(vault.totalClaimable(), 0);
    }
}
