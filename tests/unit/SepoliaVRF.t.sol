// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {NetworkConfig} from "../../contracts/NetworkConfig.sol";
import {DeployRotaVault} from "../../scripts/DeployRotaVault.s.sol";
import {Test} from "forge-std/Test.sol";
import {VRFV2PlusClient} from "@chainlink/contracts/src/v0.8/vrf/dev/libraries/VRFV2PlusClient.sol";
import {RotaVault} from "../../contracts/RotaVault.sol";
import {MockRandomness} from "../../contracts/mocks/MockRandomness.sol";
import {RotaWheel} from "../../contracts/RotaWheel.sol";
import {SepoliaVRF} from "../../contracts/SepoliaVRF.sol";

/// @dev Exercise the actual consumer ABI without a funded subscription.
contract CoordinatorStub {
    uint256 private sequence;
    bool public offline;
    bool private linkOnly;

    address public registered;
    address private immutable subscriptionOwner = msg.sender;

    function useLinkOnly() external {
        linkOnly = true;
    }

    function getSubscription(uint256 id) external view returns (uint96, uint96, uint64, address, address[] memory) {
        if (linkOnly) return (1 ether, 0, 0, subscriptionOwner, new address[](0));
        require(id == 42);
        return (0, 1 ether, 0, subscriptionOwner, new address[](0));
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
        require(req.subId == 42 && req.numWords == 1 && req.requestConfirmations == 3);
        require(req.callbackGasLimit == 300000);
        require(req.keyHash == 0x787d74caea10b2b357790d5b5247c2f63d1d91572a9846f780606e4d953677ae);
        require(keccak256(req.extraArgs) == keccak256(abi.encodeWithSignature("VRF ExtraArgsV1", true)));
        return 100 + ++sequence;
    }

    function respond(SepoliaVRF consumer, uint256 id, uint256 word) external {
        uint256[] memory words = new uint256[](1);
        words[0] = word;
        consumer.rawFulfillRandomWords{gas: 300000}(id, words);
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
        vault = new RotaVault(address(this));
        wheel = vault.enableSepoliaWheel(42);
        consumer = SepoliaVRF(address(wheel.provider()));
        vault.deposit{value: 0.2 ether}();
        vault.token().approve(address(wheel), 2);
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
        COORDINATOR.useLinkOnly();
        DeployRotaVault script = new DeployRotaVault();
        vm.expectRevert(DeployRotaVault.UnfundedSubscription.selector);
        script.deploy(42);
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
