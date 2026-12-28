// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @dev Vault operations available to the registered wheel.
interface IPrizeVault {
    function openSpin(uint256 id, address player) external;
    function settle(uint256 id, uint256 prize) external returns (address player);
}

/// @dev A provider accepts a wheel spin ID and calls fulfill separately.
interface IRandomness {
    function request(uint256 id) external;
}

/// @title Rota Aleae asynchronous prize wheel
/// @notice Connects ticket purchases to asynchronous outcomes without holding ETH.
contract RotaWheel {
    IPrizeVault public immutable vault;
    IRandomness public immutable provider;
    /// @notice Last wheel spin ID. VRF uses a separate request ID.
    uint256 public lastRequestId;

    error OnlyProvider();
    event SpinRequested(uint256 indexed id, address indexed player);
    event SpinSettled(uint256 indexed id, address indexed player, uint256 sector, uint256 prize);

    /// @param source Provider authorized to deliver outcomes for the deploying vault.
    constructor(address source) {
        vault = IPrizeVault(msg.sender);
        provider = IRandomness(source);
    }

    /// @notice Fixed gross jackpot, independent of available liquidity.
    function previewMaxPrize() public pure returns (uint256) {
        return 1 ether;
    }

    /// @notice Map a provider word to a fixed prize and its clockwise sector, starting at zero.
    /// @dev The 11 sectors have equal widths but different weights. Uniform slots give 88% gross RTP.
    /// @param word Random word supplied by the provider.
    /// @return sector Zero-based display sector.
    /// @return prize Gross award in wei, including zero.
    function outcome(uint256 word) public pure returns (uint256 sector, uint256 prize) {
        uint256 slot = word % 1000;
        if (slot < 570) return (2 * (slot % 5), 0); // 0, 2, 4, 6, 8
        if (slot < 995) return (1 + 4 * (slot % 3), 0.2 ether); // 1, 5, 9
        if (slot < 999) return (3 + 4 * (slot % 2), 0.5 ether); // 3, 7
        return (10, previewMaxPrize());
    }

    /// @notice Burn one approved ALEA and request an outcome in the same transaction.
    /// @return id Sequential spin ID starting at one. A rejected request rolls back the burn.
    function spin() external returns (uint256 id) {
        id = ++lastRequestId;
        vault.openSpin(id, msg.sender);
        emit SpinRequested(id, msg.sender);
        provider.request(id);
    }

    /// @notice Only the registered provider may settle a pending spin.
    /// @param id Wheel spin ID to close.
    /// @param word Original word for this spin. Settlement credits the player without paying ETH.
    function fulfill(uint256 id, uint256 word) external {
        if (msg.sender != address(provider)) revert OnlyProvider();
        (uint256 sector, uint256 prize) = outcome(word);
        address player = vault.settle(id, prize);
        emit SpinSettled(id, player, sector, prize);
    }
}
