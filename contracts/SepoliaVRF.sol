// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {NetworkConfig} from "./NetworkConfig.sol";
import {VRFConsumerBaseV2Plus} from "@chainlink/contracts/src/v0.8/vrf/dev/VRFConsumerBaseV2Plus.sol";
import {VRFV2PlusClient} from "@chainlink/contracts/src/v0.8/vrf/dev/libraries/VRFV2PlusClient.sol";
import {IRandomness, RotaWheel} from "./RotaWheel.sol";

address constant SEPOLIA_COORDINATOR = 0x9DdfaCa8183c41ad55329BdeeD9F6A8d53168B1B;

interface IWheelRegistry {
    function wheel() external view returns (RotaWheel);
}

/// @title Rota Aleae Chainlink VRF consumer for Ethereum Sepolia
/// @notice Sepolia ETH-funded VRF v2.5 adapter deployed by the Sepolia vault.
contract SepoliaVRF is VRFConsumerBaseV2Plus, IRandomness {
    bytes32 public constant KEY_HASH = 0x787d74caea10b2b357790d5b5247c2f63d1d91572a9846f780606e4d953677ae;
    uint32 public constant CALLBACK_GAS = 300_000;
    uint16 public constant CONFIRMATIONS = 3;

    /// @dev Zero is a valid word. Only ready distinguishes a stored result from a pending one.
    struct Request {
        uint256 spinId;
        uint256 word;
        bool ready;
    }

    IWheelRegistry public immutable vault;
    uint256 public immutable subscriptionId;
    /// @notice Coordinator request ID to spin and delivery state. Cleared on success.
    mapping(uint256 requestId => Request) public requests;

    error InvalidConfiguration();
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

    /// @notice Request one random word for the registered wheel.
    /// @param spinId Wheel ID to credit when the result arrives.
    /// @dev Spin IDs start at one. Zero marks an unknown or completed request.
    function request(uint256 spinId) external override {
        if (msg.sender != address(vault.wheel())) revert OnlyWheel();
        uint256 requestId = s_vrfCoordinator.requestRandomWords(
            VRFV2PlusClient.RandomWordsRequest({
                keyHash: KEY_HASH,
                subId: subscriptionId,
                requestConfirmations: CONFIRMATIONS,
                callbackGasLimit: CALLBACK_GAS,
                numWords: 1,
                extraArgs: VRFV2PlusClient._argsToBytes(VRFV2PlusClient.ExtraArgsV1({nativePayment: true}))
            })
        );
        if (requests[requestId].spinId != 0) revert DuplicateRequest(requestId);
        requests[requestId].spinId = spinId;
        emit Requested(requestId, spinId);
    }

    /// @dev The base contract authenticates the coordinator. Keep the first word even if settlement fails.
    function fulfillRandomWords(uint256 requestId, uint256[] calldata words) internal override {
        Request storage pending = requests[requestId];
        if (pending.spinId == 0 || pending.ready || words.length != 1) return;
        pending.word = words[0];
        pending.ready = true;

        // Isolate game execution and leave gas for recording deferred delivery.
        try this.deliver{gas: 180_000}(requestId) {}
        catch {
            emit DeliveryDeferred(requestId);
        }
    }

    /// @notice Anyone can retry a recorded outcome without requesting new randomness.
    /// @param requestId Coordinator request ID from Requested. A missing callback cannot be retried here.
    function deliver(uint256 requestId) external {
        Request memory result = requests[requestId];
        if (!result.ready) revert NotReady();
        delete requests[requestId];
        vault.wheel().fulfill(result.spinId, result.word);
        emit Delivered(requestId, result.spinId);
    }
}
