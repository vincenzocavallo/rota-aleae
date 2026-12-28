// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {OracleGuard} from "../../contracts/OracleGuard.sol";
import {NetworkConfig} from "../../contracts/NetworkConfig.sol";
import {DeployRotaVault} from "../../scripts/DeployRotaVault.s.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Test} from "forge-std/Test.sol";
import {VRFV2PlusClient} from "@chainlink/contracts/src/v0.8/vrf/dev/libraries/VRFV2PlusClient.sol";
import {RotaVault} from "../../contracts/RotaVault.sol";
import {MockRandomness} from "../../contracts/mocks/MockRandomness.sol";
import {RotaWheel} from "../../contracts/RotaWheel.sol";
import {SepoliaVRF} from "../../contracts/SepoliaVRF.sol";

/// @dev Exercise the actual consumer ABI without a funded subscription.
contract CoordinatorStub {
    uint256 private sequence;
    uint32 public maximum;
    uint16 public minimumConfirmations;
    uint16 public lastConfirmations;
    bytes32 public retiredLane;

    function setMinimumConfirmations(uint16 value) external {
        minimumConfirmations = value;
    }

    function retire(bytes32 lane) external {
        retiredLane = lane;
    }
    mapping(uint256 => uint32) public budgets;

    function setMaximum(uint32 limit) external {
        maximum = limit;
    }

    function s_config() external view returns (uint16, uint32) {
        return (minimumConfirmations, maximum);
    }

    function s_provingKeys(bytes32 lane) external view returns (bool, uint64) {
        return (lane != 0 && lane != retiredLane, 500 gwei);
    }

    bool public offline;
    uint96 private nativeBalance;

    address public registered;
    address private immutable subscriptionOwner = msg.sender;

    function setBalance(uint96 amount) external {
        nativeBalance = amount;
    }

    function getSubscription(uint256 id) external view returns (uint96, uint96, uint64, address, address[] memory) {
        require(id == 42);
        return (1 ether, nativeBalance, 0, subscriptionOwner, new address[](0));
    }

    function addConsumer(uint256 id, address consumer) external {
        require(id == 42);
        registered = consumer;
    }

    function disable() external {
        offline = true;
    }

    function requestRandomWords(VRFV2PlusClient.RandomWordsRequest calldata req) external returns (uint256) {
        require(!offline);
        require(req.subId == 42 && req.numWords == 1 && req.requestConfirmations >= minimumConfirmations);
        lastConfirmations = req.requestConfirmations;
        require(req.callbackGasLimit == maximum);
        require(req.keyHash == SepoliaVRF(msg.sender).keyHash());
        require(keccak256(req.extraArgs) == keccak256(abi.encodeWithSignature("VRF ExtraArgsV1", true)));
        uint256 id = 100 + ++sequence;
        budgets[id] = req.callbackGasLimit;
        return id;
    }

    function respond(SepoliaVRF consumer, uint256 id, uint256 word) external {
        uint256[] memory words = new uint256[](1);
        words[0] = word;
        consumer.rawFulfillRandomWords{gas: budgets[id] == 0 ? maximum : budgets[id]}(id, words);
    }
}

contract SepoliaVRFTest is Test {
    CoordinatorStub constant COORDINATOR = CoordinatorStub(0x9DdfaCa8183c41ad55329BdeeD9F6A8d53168B1B);
    RotaVault vault;
    RotaWheel wheel;
    SepoliaVRF consumer;

    function setUp() public {
        vm.chainId(NetworkConfig.SEPOLIA);
        vm.etch(address(COORDINATOR), address(new CoordinatorStub()).code);
        COORDINATOR.setMaximum(2_500_000);
        COORDINATOR.setBalance(1 ether);
        vault = new RotaVault(address(this));
        wheel = vault.enableSepoliaWheel(42);
        vault.fillRefundPool{value: 0.2 ether}();
        consumer = SepoliaVRF(address(wheel.provider()));
        vault.deposit{value: 0.2 ether}();
        vault.token().approve(address(wheel), 2);
    }

    function _prepareBatch() private {
        vault.fillRefundPool{value: 0.4 ether}();
        vault.deposit{value: 0.4 ether}();
        vault.token().approve(address(wheel), 6);
    }

    function testMinimumConfirmationsFollowCoordinatorWithoutDroppingBelowThree() public {
        COORDINATOR.setMinimumConfirmations(1);
        wheel.spin();
        assertEq(COORDINATOR.lastConfirmations(), 3);
        COORDINATOR.setMinimumConfirmations(7);
        wheel.spin();
        assertEq(COORDINATOR.lastConfirmations(), 7);
        vault.testOracle();
        assertEq(COORDINATOR.lastConfirmations(), 7);
    }

    function testRetiredLaneRestoresTicketUntilAdminUpdatesIt() public {
        COORDINATOR.retire(consumer.keyHash());
        vm.expectRevert(SepoliaVRF.InvalidConfiguration.selector);
        wheel.spin();
        _assertTicketsIntact();
        assertEq(vault.openSpins(), 0);
        assertEq(vault.reservedRefunds(), 0);
        vm.expectRevert(SepoliaVRF.InvalidConfiguration.selector);
        vault.testOracle();
        consumer.configureBilling(bytes32(uint256(456)), consumer.minSubscriptionBalance());
        assertEq(wheel.spin(), 1);
    }

    function testReducedBudgetJackpotIsDeliveredOrRecoverable() public {
        COORDINATOR.setMaximum(300_000);
        vault.fill{value: 1 ether}();
        wheel.spin();
        vm.cool(address(vault));
        vm.cool(address(wheel));
        vm.cool(address(consumer));
        COORDINATOR.respond(consumer, 101, 999);
        (uint256 spinId, uint256 word, bool ready) = consumer.requests(101);
        if (ready) {
            assertEq(spinId, 1);
            assertEq(word, 999);
            assertEq(vault.reservedRefunds(), 0);
            vm.prank(address(987));
            consumer.deliver(101);
        }
        assertEq(vault.openSpins(), 0);
        assertEq(vault.claimableBalance(address(this)), 1 ether);
        uint256 beforeBalance = address(this).balance;
        vault.claim();
        assertEq(address(this).balance, beforeBalance + 1 ether);
        assertEq(vault.totalClaimable(), 0);
        vm.expectRevert(SepoliaVRF.NotReady.selector);
        consumer.deliver(101);
    }

    function testRequestUsesLiveMaximumAndRetainsIssuedBudget() public {
        assertEq(consumer.callbackGasLimit(), 2_500_000);
        wheel.spin();
        COORDINATOR.setMaximum(1_750_000);
        wheel.spin();
        assertEq(COORDINATOR.budgets(101), 2_500_000);
        assertEq(COORDINATOR.budgets(102), 1_750_000);
        assertEq(COORDINATOR.budgets(vault.testOracle()), 1_750_000);
        COORDINATOR.respond(consumer, 102, 999);
        COORDINATOR.respond(consumer, 101, 51);
        assertEq(vault.openSpins(), 0);
        assertEq(vault.totalClaimable(), 1 ether);
    }

    function testInvalidCoordinatorLimitRollsBackReservation() public {
        COORDINATOR.setMaximum(0);
        vm.expectRevert(SepoliaVRF.InvalidConfiguration.selector);
        wheel.spin();
        _assertTicketsIntact();
        assertEq(vault.openSpins(), 0);
        assertEq(vault.reservedRefunds(), 0);
    }

    function testBillingCanOnlyUseRegisteredLaneAndAdmin() public {
        bytes32 lane = bytes32(uint256(123));
        vm.expectRevert(SepoliaVRF.OnlyAdmin.selector);
        vm.prank(address(111));
        consumer.configureBilling(lane, 1 ether);
        vm.expectRevert(SepoliaVRF.InvalidConfiguration.selector);
        consumer.configureBilling(bytes32(0), 1 ether);
        vm.expectRevert(SepoliaVRF.InvalidConfiguration.selector);
        consumer.configureBilling(lane, 0);
        consumer.configureBilling(lane, 2 ether);
        assertEq(consumer.keyHash(), lane);
        vm.expectRevert(abi.encodeWithSelector(SepoliaVRF.InsufficientSubscriptionBalance.selector, 1 ether));
        wheel.spin();
        _assertTicketsIntact();
        consumer.configureBilling(lane, 0.1 ether);
        wheel.spin();
    }

    function testDeliveryExhaustsGasButWordRemainsRecoverable() public {
        wheel.spin();
        bytes memory code = address(wheel).code;
        // INVALID consumes the entire subcall budget, unlike an immediate revert.
        vm.etch(address(wheel), hex"fe");
        COORDINATOR.respond(consumer, 101, 999);
        vm.etch(address(wheel), code);
        (uint256 spinId, uint256 word, bool ready) = consumer.requests(101);
        assertTrue(ready);
        assertEq(spinId, 1);
        assertEq(word, 999);
        assertEq(vault.openSpins(), 1);
        assertEq(vault.reservedRefunds(), 0);
        vault.stop();
        vault.withdrawAll();
        assertEq(vault.availablePool(), 0.18 ether);
        consumer.deliver(101);
        assertEq(vault.openSpins(), 0);
        assertEq(vault.totalClaimable(), 1 ether);
    }

    function testWithdrawAllRequiresPausedAdminAndIncludesSurplus() public {
        vault.fill{value: 2 ether}();
        vm.deal(address(vault), address(vault).balance + 1 ether);
        vm.expectRevert(Pausable.ExpectedPause.selector);
        vault.withdrawAll();
        vault.stop();
        vm.prank(address(111));
        vm.expectRevert(RotaVault.Unauthorized.selector);
        vault.withdrawAll();
        uint256 before = address(this).balance;
        vault.withdrawAll();
        assertEq(address(this).balance - before, 3.4 ether);
        assertEq(address(vault).balance, 0);
        assertEq(vault.availablePool(), 0);
        assertEq(vault.refundPool(), 0);
        assertEq(vault.adminFees(), 0);
        assertEq(vault.token().totalSupply(), 2);
        vm.expectRevert(RotaVault.NothingToClaim.selector);
        vault.withdrawAll();
    }

    function testWithdrawRespectsPrizesOpenSpinsAndExpiredRefunds() public {
        vault.fill{value: 2 ether}();
        wheel.spin();
        wheel.spin();
        COORDINATOR.respond(consumer, 101, 570);
        vault.stop();
        vault.withdrawAll();
        assertEq(vault.availablePool(), 1.2 ether);
        assertEq(vault.refundPool(), 0.1 ether);
        assertEq(vault.reservedRefunds(), 0.1 ether);
        vault.claim();
        vm.warp(vault.refundDeadline(2));
        vault.claimRefund(2);
        assertEq(vault.openSpins(), 0);
        vault.withdrawAll();
        assertEq(address(vault).balance, 0);
    }

    function testRejectedAdminTransferRollsBackAllLedgers() public {
        RejectRefund admin = new RejectRefund();
        RotaVault other = new RotaVault(address(admin));
        other.deposit{value: 0.1 ether}();
        vm.deal(address(admin), 1 ether);
        vm.startPrank(address(admin));
        other.enableSepoliaWheel(42);
        other.fillRefundPool{value: 1 ether}();
        other.stop();
        vm.expectRevert(RotaVault.PaymentFailed.selector);
        other.withdrawAll();
        vm.stopPrank();
        assertEq(other.availablePool(), 0.09 ether);
        assertEq(other.adminFees(), 0.01 ether);
        assertEq(other.refundPool(), 1 ether);
        assertEq(address(other).balance, 1.1 ether);
    }

    function testRefundDeadlineAndLateJackpots() public {
        wheel.spin();
        wheel.spin();
        uint256 deadline = vault.refundDeadline(1);
        assertEq(deadline, block.timestamp + 24 hours);
        vault.stop();
        vm.warp(deadline - 1);
        vm.expectRevert(RotaVault.RefundUnavailable.selector);
        vault.claimRefund(1);
        vm.warp(deadline);
        COORDINATOR.respond(consumer, 101, 999);
        vm.expectRevert(RotaVault.RefundUnavailable.selector);
        vm.prank(address(123));
        vault.claimRefund(1);
        uint256 before = address(this).balance;
        vault.claimRefund(2);
        vm.warp(deadline + 180 days);
        COORDINATOR.respond(consumer, 102, 999);
        vault.claimRefund(1);
        assertEq(address(this).balance, before + 0.2 ether);
        vm.expectRevert(RotaVault.RefundUnavailable.selector);
        vault.claimRefund(2);
        assertEq(vault.totalClaimable(), 0);
        assertEq(vault.refundPool(), 0);
        assertEq(vault.reservedRefunds(), 0);
        assertEq(vault.availablePool(), 0.18 ether);
        assertEq(vault.adminFees(), 0.02 ether);
        assertEq(address(vault).balance, 0.2 ether);
    }

    function testRejectedRefundKeepsReserve() public {
        address player = address(new RejectRefund());
        vault.token().transfer(player, 1);
        vm.startPrank(player);
        vault.token().approve(address(wheel), 1);
        wheel.spin();
        vm.warp(vault.refundDeadline(1));
        vm.expectRevert(RotaVault.PaymentFailed.selector);
        vault.claimRefund(1);
        vm.stopPrank();
        assertEq(vault.pendingPlayer(1), player);
        assertEq(vault.reservedRefunds(), 0.1 ether);
        assertEq(vault.refundPool(), 0.2 ether);
    }

    function testDeferredTimelyWordSurvivesDeadline() public {
        wheel.spin();
        uint256 deadline = vault.refundDeadline(1);
        vm.warp(deadline - 1);
        vm.mockCallRevert(address(wheel), abi.encodeCall(wheel.fulfill, (1, 999)), "offline");
        COORDINATOR.respond(consumer, 101, 999);
        vm.clearMockedCalls();
        assertEq(vault.reservedRefunds(), 0);
        vm.warp(deadline);
        vm.expectRevert(RotaVault.RefundUnavailable.selector);
        vault.claimRefund(1);
        consumer.deliver(101);
        assertEq(vault.totalClaimable(), 1 ether);
    }

    function testReserveExhaustionAndRelease() public {
        vault.deposit{value: 0.1 ether}();
        vault.token().approve(address(wheel), 3);
        wheel.spin();
        wheel.spin();
        vm.expectRevert(RotaVault.InsufficientRefundPool.selector);
        wheel.spin();
        assertEq(vault.token().allowance(address(this), address(wheel)), 1);
        COORDINATOR.respond(consumer, 102, 0);
        assertEq(wheel.spin(), 3);
        assertEq(vault.reservedRefunds(), 0.2 ether);
    }

    function testThirdOldestAndOutOfOrderRecovery() public {
        _prepareBatch();
        wheel.spin();
        wheel.spin();
        vm.warp(vm.getBlockTimestamp() + 1 minutes);
        wheel.spin();
        wheel.spin();
        uint256 cutoff = vm.getBlockTimestamp() + 10 minutes;
        vm.warp(cutoff - 1);
        assertTrue(vault.isOracleHealthy());
        vm.warp(cutoff);
        vm.expectRevert(OracleGuard.OracleDelayed.selector);
        wheel.spin();
        COORDINATOR.respond(consumer, 102, 999);
        assertFalse(vault.isOracleHealthy());
        COORDINATOR.respond(consumer, 101, 999);
        assertTrue(vault.isOracleHealthy());
        assertEq(wheel.spin(), 5);
        assertEq(vault.totalClaimable(), 2 ether);
    }

    function testProbeAfterOutagePreservesRefundsAndPause() public {
        _prepareBatch();
        for (uint256 i; i < 3; ++i) wheel.spin();
        vm.warp(vault.refundDeadline(1));
        vault.claimRefund(1);
        COORDINATOR.respond(consumer, 102, 999);
        assertFalse(vault.isOracleHealthy());
        vault.stop();
        uint256 stale = vault.testOracle();
        vm.expectRevert(SepoliaVRF.ProbePending.selector);
        vault.testOracle();
        vm.warp(vm.getBlockTimestamp() + 10 minutes);
        COORDINATOR.respond(consumer, stale, 999);
        assertFalse(vault.isOracleHealthy());
        uint256 fresh = vault.testOracle();
        COORDINATOR.respond(consumer, fresh, 999);
        assertTrue(vault.isOracleHealthy());
        assertTrue(vault.paused());
        assertEq(vault.totalClaimable(), 0);
        assertEq(wheel.lastRequestId(), 3);
        assertEq(vault.token().balanceOf(address(this)), 3);
        vault.claimRefund(2);
        vault.claimRefund(3);
        vault.resume();
        assertEq(wheel.spin(), 4);
    }

    function testOldCallbacksCannotUnlinkNewRequestsAfterProbe() public {
        _prepareBatch();
        for (uint256 i; i < 3; ++i) wheel.spin();
        vm.warp(vm.getBlockTimestamp() + 10 minutes);
        uint256 probe = vault.testOracle();
        COORDINATOR.respond(consumer, probe, 0);
        for (uint256 i; i < 3; ++i) wheel.spin();
        COORDINATOR.respond(consumer, 101, 999);
        COORDINATOR.respond(consumer, 103, 999);
        assertEq(vault.totalClaimable(), 2 ether);
        vm.warp(vm.getBlockTimestamp() + 10 minutes);
        assertFalse(vault.isOracleHealthy());
        COORDINATOR.respond(consumer, 106, 0);
        assertTrue(vault.isOracleHealthy());
    }

    function testFuzzOutageAccounting(uint256 seed) public {
        _prepareBatch();
        for (uint256 i; i < 6; ++i) wheel.spin();
        uint256 outstanding = 6;
        uint256 paid;
        for (uint256 i; i < 6; ++i) {
            uint256 index = (seed % 6 + i) % 6;
            if ((seed >> index) & 1 == 1) {
                COORDINATOR.respond(consumer, 101 + index, 999);
                --outstanding;
            }
            assertEq(vault.reservedRefunds(), outstanding * 0.1 ether);
        }
        vm.warp(vm.getBlockTimestamp() + 24 hours);
        assertEq(vault.isOracleHealthy(), outstanding < 3);
        for (uint256 i; i < 6; ++i) {
            if (vault.pendingPlayer(i + 1) == address(0)) continue;
            if ((seed >> (i + 8)) & 1 == 1) COORDINATOR.respond(consumer, 101 + i, 999);
            vault.claimRefund(i + 1);
            COORDINATOR.respond(consumer, 101 + i, 999);
            ++paid;
            assertEq(vault.reservedRefunds(), (outstanding - paid) * 0.1 ether);
            assertEq(vault.refundPool(), (6 - paid) * 0.1 ether);
            assertEq(address(vault).balance, vault.refundPool() + vault.adminFees() + vault.availablePool());
        }
        assertEq(paid, outstanding);
        assertEq(vault.totalClaimable(), (6 - paid) * 1 ether);
    }

    function testProbePermissionsAndFunding() public {
        vm.startPrank(address(123));
        vm.expectRevert(RotaVault.Unauthorized.selector);
        vault.testOracle();
        vm.expectRevert(RotaVault.Unauthorized.selector);
        vault.fillRefundPool();
        vm.expectRevert(RotaVault.Unauthorized.selector);
        vault.recordResponse(1);
        vm.expectRevert(RotaVault.Unauthorized.selector);
        vault.confirmProbe();
        vm.expectRevert(SepoliaVRF.OnlyVault.selector);
        consumer.probe();
        vm.stopPrank();
        COORDINATOR.setBalance(0);
        vm.expectRevert(abi.encodeWithSelector(SepoliaVRF.InsufficientSubscriptionBalance.selector, 0));
        vault.testOracle();
    }

    function testDeploymentRegistersAdapter() public {
        DeployRotaVault script = new DeployRotaVault();
        RotaVault deployed = script.deploy(42);
        assertEq(deployed.admin(), address(this));
        assertEq(COORDINATOR.registered(), address(deployed.wheel().provider()));
    }

    function testDeploymentRejectsWrongSubscriptionOwner() public {
        DeployRotaVault script = new DeployRotaVault();
        vm.expectRevert(DeployRotaVault.NotSubscriptionOwner.selector);
        vm.prank(makeAddr("other"));
        script.deploy(42);
    }

    function testDeploymentRejectsOtherChains() public {
        DeployRotaVault script = new DeployRotaVault();
        vm.chainId(12345);
        vm.expectRevert(abi.encodeWithSelector(DeployRotaVault.UnsupportedChain.selector, 12345));
        script.deploy(42);
    }

    function testLocalDeploymentUsesMock() public {
        vm.chainId(NetworkConfig.ANVIL);
        RotaVault local = new DeployRotaVault().run();
        assertEq(local.admin(), address(this));
        assertEq(address(local.wheel().vault()), address(local));
        assertEq(MockRandomness(address(local.wheel().provider())).operator(), address(this));
    }

    function testLinkOnlySubscriptionRejected() public {
        COORDINATOR.setBalance(0);
        DeployRotaVault script = new DeployRotaVault();
        vm.expectRevert(DeployRotaVault.UnfundedSubscription.selector);
        script.deploy(42);
    }

    receive() external payable {}

    function testPausePermissionsAndResume() public {
        address player = makeAddr("player");
        assertFalse(vault.paused());
        vm.expectRevert(RotaVault.Unauthorized.selector);
        vm.prank(player);
        vault.stop();
        vault.stop();
        vm.expectRevert(RotaVault.Unauthorized.selector);
        vm.prank(player);
        vault.resume();
        assertTrue(vault.paused());
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.deposit{value: 0.1 ether}();
        vm.expectRevert(Pausable.EnforcedPause.selector);
        wheel.spin();
        _assertTicketsIntact();
        vault.token().transfer(player, 1);
        assertEq(vault.token().balanceOf(player), 1);
        vault.resume();
        assertFalse(vault.paused());
        vault.deposit{value: 0.1 ether}();
        assertEq(wheel.spin(), 1);
    }

    function testPausedSettlementAndPayments() public {
        wheel.spin();
        vault.stop();
        COORDINATOR.setBalance(0);
        COORDINATOR.respond(consumer, 101, 570);
        assertEq(vault.claimableBalance(address(this)), 0.2 ether);
        vault.fill{value: 0.02 ether}();
        vault.claimFees();
        vault.claim();
        assertEq(vault.adminFees(), 0);
        assertEq(vault.totalClaimable(), 0);
        assertEq(vault.availablePool(), 0);
    }

    function _assertTicketsIntact() internal view {
        assertEq(vault.token().balanceOf(address(this)), 2);
        assertEq(vault.token().allowance(address(this), address(wheel)), 2);
        assertEq(wheel.lastRequestId(), 0);
        assertEq(vault.pendingPlayer(1), address(0));
    }

    function testSubscriptionThresholdAndRefill() public {
        uint96 minimum = consumer.minSubscriptionBalance();
        assertEq(minimum, 0.31 ether);
        COORDINATOR.setBalance(0);
        vm.expectRevert(abi.encodeWithSelector(SepoliaVRF.InsufficientSubscriptionBalance.selector, 0));
        wheel.spin();
        _assertTicketsIntact();
        COORDINATOR.setBalance(minimum - 1);
        DeployRotaVault script = new DeployRotaVault();
        vm.expectRevert(DeployRotaVault.UnfundedSubscription.selector);
        script.deploy(42);
        vm.expectRevert(abi.encodeWithSelector(SepoliaVRF.InsufficientSubscriptionBalance.selector, minimum - 1));
        wheel.spin();
        _assertTicketsIntact();
        COORDINATOR.setBalance(minimum);
        assertEq(consumer.subscriptionBalance(), minimum);
        assertEq(wheel.spin(), 1);
        COORDINATOR.setBalance(minimum + 1);
        assertEq(wheel.spin(), 2);
        script.deploy(42);
    }

    function testBalanceReadFailureRestoresTicket() public {
        vm.mockCallRevert(address(COORDINATOR), abi.encodeCall(COORDINATOR.getSubscription, (42)), "offline");
        vm.expectRevert(bytes("offline"));
        wheel.spin();
        _assertTicketsIntact();
    }

    function testPauseAndFundingAreIndependent() public {
        COORDINATOR.setBalance(0);
        vault.stop();
        COORDINATOR.setBalance(1 ether);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        wheel.spin();
        COORDINATOR.setBalance(0);
        vault.resume();
        vm.expectRevert(abi.encodeWithSelector(SepoliaVRF.InsufficientSubscriptionBalance.selector, 0));
        wheel.spin();
        _assertTicketsIntact();
    }

    function testReverseOrderAndReplay() public {
        wheel.spin();
        wheel.spin();
        COORDINATOR.respond(consumer, 102, 999);
        assertEq(vault.pendingPlayer(1), address(this));
        assertEq(vault.pendingPlayer(2), address(0));
        COORDINATOR.respond(consumer, 102, 999);
        COORDINATOR.respond(consumer, 101, 0);
        COORDINATOR.respond(consumer, 300, 999);
        assertEq(vault.totalClaimable(), 1 ether);
        assertEq(vault.pendingPlayer(1), address(0));
    }

    function testOutOfOrderResultsPayTheCorrectPlayers() public {
        address bob = makeAddr("bob");
        vault.token().transfer(bob, 1);
        wheel.spin();
        vm.startPrank(bob);
        vault.token().approve(address(wheel), 1);
        wheel.spin();
        vm.stopPrank();

        COORDINATOR.respond(consumer, 102, 995);
        assertEq(vault.claimableBalance(bob), 0.5 ether);
        assertEq(vault.claimableBalance(address(this)), 0);
        COORDINATOR.respond(consumer, 101, 750);
        assertEq(vault.claimableBalance(address(this)), 0.2 ether);
        assertEq(vault.totalClaimable(), 0.7 ether);
    }

    function testPendingRequestNeedsOneWordBeforeDelivery() public {
        uint256 id = wheel.spin();
        vm.expectRevert(SepoliaVRF.NotReady.selector);
        consumer.deliver(101);
        vm.prank(address(COORDINATOR));
        consumer.rawFulfillRandomWords(101, new uint256[](0));
        vm.prank(address(COORDINATOR));
        consumer.rawFulfillRandomWords(101, new uint256[](2));
        (uint256 spinId,, bool ready) = consumer.requests(101);
        assertEq(spinId, id);
        assertFalse(ready);
        assertEq(vault.pendingPlayer(id), address(this));

        COORDINATOR.respond(consumer, 101, 0);
        assertEq(vault.pendingPlayer(id), address(0));
        assertEq(vault.totalClaimable(), 0);
    }

    function testRejectedRequestRestoresTicket() public {
        COORDINATOR.disable();
        vm.expectRevert();
        wheel.spin();
        assertEq(vault.token().balanceOf(address(this)), 2);
        assertEq(vault.token().allowance(address(this), address(wheel)), 2);
        assertEq(wheel.lastRequestId(), 0);
    }

    function testDuplicateActiveRequestPreservesSpinAndTicket() public {
        uint256 first = wheel.spin();
        vm.mockCall(
            address(COORDINATOR),
            abi.encodeWithSelector(CoordinatorStub.requestRandomWords.selector),
            abi.encode(uint256(101))
        );
        vm.expectRevert(abi.encodeWithSelector(SepoliaVRF.DuplicateRequest.selector, 101));
        wheel.spin();
        vm.clearMockedCalls();

        assertEq(wheel.lastRequestId(), first);
        assertEq(vault.token().balanceOf(address(this)), 1);
        assertEq(vault.token().allowance(address(this), address(wheel)), 1);
        COORDINATOR.respond(consumer, 101, 999);
        assertEq(vault.pendingPlayer(first), address(0));
        assertEq(vault.totalClaimable(), 1 ether);
    }

    function testRetryUsesOriginalWord() public {
        wheel.spin();
        vault.stop();
        COORDINATOR.setBalance(0);
        bytes memory data = abi.encodeCall(wheel.fulfill, (1, 999));
        vm.mockCallRevert(address(wheel), data, "unavailable");
        COORDINATOR.respond(consumer, 101, 999);
        vm.clearMockedCalls();
        COORDINATOR.respond(consumer, 101, 0);
        vm.prank(address(12));
        consumer.deliver(101);
        assertEq(vault.totalClaimable(), 1 ether);
        vm.expectRevert(SepoliaVRF.NotReady.selector);
        consumer.deliver(101);
    }

    function testInvalidConsumerConfiguration() public {
        vm.expectRevert(SepoliaVRF.InvalidConfiguration.selector);
        new SepoliaVRF(0);
    }

    function testPermissionsAndNetwork() public {
        assertEq(consumer.owner(), address(vault));
        vm.expectRevert(SepoliaVRF.OnlyWheel.selector);
        consumer.request(1);
        vm.expectRevert();
        consumer.rawFulfillRandomWords(101, new uint256[](1));
        vm.expectRevert(RotaVault.InvalidSepoliaSetup.selector);
        vault.enableSepoliaWheel(42);
        RotaVault other = new RotaVault(address(this));
        vm.expectRevert(RotaVault.InvalidSepoliaSetup.selector);
        other.enableSepoliaWheel(0);
        vm.chainId(NetworkConfig.ANVIL);
        vm.expectRevert(RotaVault.InvalidSepoliaSetup.selector);
        other.enableSepoliaWheel(42);
    }
}

contract RejectRefund {}
