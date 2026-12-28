// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {NetworkConfig} from "./NetworkConfig.sol";
import {VRFConsumerBaseV2Plus} from "@chainlink/contracts/src/v0.8/vrf/dev/VRFConsumerBaseV2Plus.sol";
import {VRFV2PlusClient} from "@chainlink/contracts/src/v0.8/vrf/dev/libraries/VRFV2PlusClient.sol";
import {IRandomness, RotaWheel} from "./RotaWheel.sol";

address constant SEPOLIA_COORDINATOR = 0x9DdfaCa8183c41ad55329BdeeD9F6A8d53168B1B;

/// @dev Sepolia coordinator getters. Only the leading ABI fields are needed.
interface ICoordinatorSettings {
    function s_config() external view returns (uint16 minimumConfirmations, uint32 maxGasLimit);
    function s_provingKeys(bytes32 lane) external view returns (bool registered, uint64 maxGasPrice);
}

interface IWheelRegistry {
    function admin() external view returns (address);
    function recordResponse(uint256 id) external returns (bool);
    function confirmProbe() external;
    function isOracleHealthy() external view returns (bool);
    function ORACLE_DELAY() external view returns (uint256);
    function wheel() external view returns (RotaWheel);
}

/// @title Rota Aleae Chainlink VRF consumer for Ethereum Sepolia
/// @notice Sepolia ETH-funded VRF v2.5 adapter deployed by the Sepolia vault.
contract SepoliaVRF is VRFConsumerBaseV2Plus, IRandomness {
    bytes32 public keyHash = 0x787d74caea10b2b357790d5b5247c2f63d1d91572a9846f780606e4d953677ae;
    uint96 public minSubscriptionBalance = NetworkConfig.INITIAL_SUBSCRIPTION_BALANCE;
    uint16 public constant MIN_CONFIRMATIONS = 3;

    enum State {
        Unknown,
        Waiting,
        Ready
    }

    /// @dev Both result slots are initialized at request time to avoid new storage in the callback.
    struct Request {
        uint256 spinId;
        uint256 word;
        State state;
    }

    IWheelRegistry public immutable vault;
    uint256 public immutable subscriptionId;
    /// @notice Coordinator request ID to spin and delivery state. Cleared on success.
    mapping(uint256 requestId => Request) private pendingRequests;

    uint256 public probeId;
    uint256 public probeDeadline;
    bool private recoveryProbe;
    error OnlyAdmin();
    error OnlyVault();
    error ProbePending();
    event BillingConfigured(bytes32 indexed lane, uint96 minimum);
    event ProbeRequested(uint256 indexed requestId);
    event ProbeAnswered(uint256 indexed requestId, bool timely);
    event ExpiredResponse(uint256 indexed requestId, uint256 indexed spinId);

    error InvalidConfiguration();
    error InsufficientSubscriptionBalance(uint96 balance);
    error OnlyWheel();
    error NotReady();
    error DuplicateRequest(uint256 requestId);

    /// @notice Links a coordinator request to a game spin for off-chain tracking.
    event Requested(uint256 indexed requestId, uint256 indexed spinId);
    /// @notice The word is stored and delivery can be retried by any account.
    event DeliveryDeferred(uint256 indexed requestId);
    event Delivered(uint256 indexed requestId, uint256 indexed spinId);

    /// @param subId Sepolia subscription that pays the coordinator in native test ETH.
    constructor(uint256 subId) VRFConsumerBaseV2Plus(SEPOLIA_COORDINATOR) {
        if (block.chainid != NetworkConfig.SEPOLIA || subId == 0 || SEPOLIA_COORDINATOR.code.length == 0) {
            revert InvalidConfiguration();
        }
        vault = IWheelRegistry(msg.sender);
        subscriptionId = subId;
    }

    /// @notice Configure future requests only. A lane must be registered with the current coordinator.
    function configureBilling(bytes32 lane, uint96 minimum) external {
        if (msg.sender != vault.admin()) revert OnlyAdmin();
        if (minimum == 0) revert InvalidConfiguration();
        _checkLane(lane);
        keyHash = lane;
        minSubscriptionBalance = minimum;
        emit BillingConfigured(lane, minimum);
    }

    function _checkLane(bytes32 lane) private view {
        (bool registered,) = ICoordinatorSettings(address(s_vrfCoordinator)).s_provingKeys(lane);
        if (!registered) revert InvalidConfiguration();
    }

    function _requestLimits() private view returns (uint16 confirmations, uint32 limit) {
        (confirmations, limit) = ICoordinatorSettings(address(s_vrfCoordinator)).s_config();
        if (limit == 0) revert InvalidConfiguration();
        if (confirmations < MIN_CONFIRMATIONS) confirmations = MIN_CONFIRMATIONS;
    }

    /// @notice VRF requires a numeric limit. Follow the network maximum for each new request.
    function callbackGasLimit() public view returns (uint32 limit) {
        (, limit) = _requestLimits();
    }

    function requests(uint256 id) external view returns (uint256 spinId, uint256 word, bool ready) {
        Request storage entry = pendingRequests[id];
        ready = entry.state == State.Ready;
        return (entry.spinId, ready ? entry.word : 0, ready);
    }

    /// @notice Current native subscription balance in wei. Coordinator read failures propagate.
    function subscriptionBalance() public view returns (uint96) {
        // Native billing only uses the second field of the subscription tuple.
        // forge-lint: disable-next-line(unused-return)
        (, uint96 nativeBalance,,,) = s_vrfCoordinator.getSubscription(subscriptionId);
        return nativeBalance;
    }

    /// @notice Request one random word for the registered wheel.
    /// @param spinId Wheel ID to credit when the result arrives.
    /// @dev Spin IDs start at one. Zero marks an unknown or completed request.
    function request(uint256 spinId) external override {
        if (msg.sender != address(vault.wheel())) revert OnlyWheel();
        uint256 requestId = _requestWord();
        pendingRequests[requestId] = Request(spinId, 1, State.Waiting);
        emit Requested(requestId, spinId);
    }

    function probe() external returns (uint256) {
        if (msg.sender != address(vault)) revert OnlyVault();
        if (block.timestamp < probeDeadline) revert ProbePending();
        recoveryProbe = !vault.isOracleHealthy();
        probeId = _requestWord();
        probeDeadline = block.timestamp + vault.ORACLE_DELAY();
        emit ProbeRequested(probeId);
        return probeId;
    }

    function _requestWord() private returns (uint256 requestId) {
        uint96 balance = subscriptionBalance();
        if (balance < minSubscriptionBalance) revert InsufficientSubscriptionBalance(balance);
        bytes32 lane = keyHash;
        _checkLane(lane);
        (uint16 confirmations, uint32 limit) = _requestLimits();
        requestId = s_vrfCoordinator.requestRandomWords(
            VRFV2PlusClient.RandomWordsRequest({
                keyHash: lane,
                subId: subscriptionId,
                requestConfirmations: confirmations,
                callbackGasLimit: limit,
                numWords: 1,
                extraArgs: VRFV2PlusClient._argsToBytes(VRFV2PlusClient.ExtraArgsV1({nativePayment: true}))
            })
        );
        if (requestId == 0 || requestId == probeId || pendingRequests[requestId].spinId != 0) {
            revert DuplicateRequest(requestId);
        }
    }

    /// @dev The base contract authenticates the coordinator. Keep the first word even if settlement fails.
    function fulfillRandomWords(uint256 requestId, uint256[] calldata words) internal override {
        if (words.length != 1) return;
        if (requestId != 0 && requestId == probeId) {
            bool timely = block.timestamp < probeDeadline;
            delete probeId;
            delete probeDeadline;
            if (timely && recoveryProbe && !vault.isOracleHealthy()) vault.confirmProbe();
            emit ProbeAnswered(requestId, timely);
            return;
        }
        Request storage pending = pendingRequests[requestId];
        if (pending.state != State.Waiting) return;
        if (!vault.recordResponse(pending.spinId)) {
            emit ExpiredResponse(requestId, pending.spinId);
            delete pendingRequests[requestId];
            return;
        }
        pending.word = words[0];
        pending.state = State.Ready;

        // Keep a share for the catch path even if settlement exhausts its entire budget.
        // A later independent deliver() can use the caller's full transaction budget.
        try this.deliver{gas: gasleft() * 4 / 5}(requestId) {}
        catch {
            emit DeliveryDeferred(requestId);
        }
    }

    /// @notice Anyone can retry a recorded outcome without requesting new randomness.
    /// @param requestId Coordinator request ID from Requested. A missing callback cannot be retried here.
    function deliver(uint256 requestId) external {
        Request memory result = pendingRequests[requestId];
        if (result.state != State.Ready) revert NotReady();
        delete pendingRequests[requestId];
        vault.wheel().fulfill(result.spinId, result.word);
        emit Delivered(requestId, result.spinId);
    }
}
