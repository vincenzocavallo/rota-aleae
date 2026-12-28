// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {RotaVault} from "../RotaVault.sol";

/// @title Manual randomness provider for local tests
/// @notice Results are chosen by the deploying operator and are not verifiable randomness.
/// @dev A local operator selects the word explicitly for repeatable tests.
contract MockRandomness {
    address public immutable operator = msg.sender;
    RotaVault public immutable vault;

    error Unauthorized();
    event Requested(uint256 indexed id);

    /// @param target Local vault whose registered wheel accepts results.
    constructor(RotaVault target) {
        vault = target;
    }

    /// @notice Record the registered wheel's request without selecting an outcome.
    function request(uint256 id) external {
        if (msg.sender != address(vault.wheel())) revert Unauthorized();
        emit Requested(id);
    }

    /// @notice Deliver an operator-selected word for a pending local spin.
    /// @notice Only the deploying operator can supply the word. The wheel validates the spin.
    function fulfill(uint256 id, uint256 word) external {
        if (msg.sender != operator) revert Unauthorized();
        vault.wheel().fulfill(id, word);
    }
}
