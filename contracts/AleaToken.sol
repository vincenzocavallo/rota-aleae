// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title ALEA game credits
/// @notice Each transferable ALEA pays for one spin. ALEA cannot be redeemed for ETH.
/// @dev Players approve the wheel and call spin(). Sending tokens directly to the
///      vault, wheel or token contract can leave them permanently inaccessible.
contract AleaToken is ERC20 {
    /// @notice The deploying vault is the only address allowed to mint or burn credits.
    address public immutable vault;

    /// @notice The caller is not the deploying vault.
    error OnlyVault();

    constructor() ERC20("Rota Aleae", "ALEA") {
        vault = msg.sender;
    }

    /// @return Zero decimal places because tickets are indivisible.
    function decimals() public pure override returns (uint8) {
        return 0;
    }

    /// @notice Issue whole credits for a purchase processed by the vault.
    /// @param player Recipient of the credits.
    /// @param credits Number of ALEA calculated by the vault.
    function mint(address player, uint256 credits) external {
        if (msg.sender != vault) revert OnlyVault();
        _mint(player, credits);
    }

    /// @notice Burn one approved ALEA when the vault opens a spin.
    /// @dev A finite allowance decreases by one. An unlimited allowance stays unchanged.
    /// @param player Owner of the credit.
    /// @param wheel Registered wheel whose allowance the vault uses for this spin.
    function burnForSpin(address player, address wheel) external {
        if (msg.sender != vault) revert OnlyVault();
        _spendAllowance(player, wheel, 1);
        _burn(player, 1);
    }
}
