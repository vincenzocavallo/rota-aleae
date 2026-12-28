// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {OracleGuard} from "./OracleGuard.sol";
import {NetworkConfig} from "./NetworkConfig.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {AleaToken} from "./AleaToken.sol";
import {RotaWheel} from "./RotaWheel.sol";
import {SepoliaVRF} from "./SepoliaVRF.sol";

/// @title Rota Aleae ticket sales and prize accounting
/// @notice Custodies test ETH. Outstanding winnings may exceed the current prize pool.
contract RotaVault is ReentrancyGuard, Pausable, OracleGuard {
    SepoliaVRF private adapter;
    uint256 public refundPool;
    uint256 public reservedRefunds;
    /// @notice Unsettled spins, including deferred deliveries, until settlement or refund.
    uint256 public openSpins;
    event Withdrawn(address indexed admin, uint256 amount);

    error RefundUnavailable();
    error InsufficientRefundPool();
    event RefundPoolFilled(uint256 amount);
    event Refunded(uint256 indexed id, address indexed player, uint256 amount);
    event OracleHealthReset(uint256 indexed throughSpin);

    /// @notice Wei per whole ALEA. The price includes the admin fee.
    uint256 public constant TOKEN_PRICE = 0.1 ether;
    /// @notice Fixed fee in wei for each purchased ALEA.
    uint256 public constant ADMIN_FEE = 0.01 ether;

    /// @notice Permanent fee recipient and operator for funding and one-time setup.
    address public immutable admin;
    /// @notice Transferable tickets issued by this vault.
    AleaToken public immutable token;
    // ETH held for payouts and fees is separate from the outstanding prize ledger.
    /// @notice ETH available for claims in wei. Pending spins reserve no liquidity.
    uint256 public availablePool;
    /// @notice Uncollected fees in wei, excluded from the prize pool.
    uint256 public adminFees;

    /// @notice Sum of unpaid awards in wei, including any unfunded portion.
    uint256 public totalClaimable;
    /// @notice Outstanding winnings per player in wei.
    mapping(address => uint256) public claimableBalance;

    /// @notice The single registered wheel, or the zero address before setup.
    RotaWheel public wheel;
    /// @notice Player awaiting settlement by spin ID. Zero means no open spin.
    mapping(uint256 => address) public pendingPlayer;

    error InvalidAdmin();
    error Unauthorized();
    error BelowMinimum();
    error NothingToClaim();
    error PaymentFailed();
    error InvalidSepoliaSetup();
    error InvalidLocalSetup();
    error EmptyPool();
    error InvalidPrize();
    error UnknownRequest();

    /// @dev The amount includes the refunded remainder. Credits count whole tickets.
    event Deposited(address indexed player, uint256 amount, uint256 credits, uint256 remainder);
    event Filled(uint256 amount);
    event Claimed(address indexed player, uint256 amount);
    event FeesClaimed(uint256 amount);

    event WheelEnabled(address indexed wheel, address indexed source);
    /// @dev A zero prize is a final result. No ETH is transferred by settlement.
    event PrizeCredited(uint256 indexed id, address indexed player, uint256 prize);

    /// @param admin_ Nonzero permanent administrator. The vault deploys its own token.
    constructor(address admin_) {
        if (admin_ == address(0)) revert InvalidAdmin();
        admin = admin_;
        token = new AleaToken();
    }

    modifier onlyAdmin() {
        if (msg.sender != admin) revert Unauthorized();
        _;
    }

    modifier onlyWheel() {
        if (msg.sender != address(wheel)) revert Unauthorized();
        _;
    }

    /// @notice Suspend purchases and new spins while keeping settlement and payments available.
    function stop() external onlyAdmin {
        _pause();
    }

    /// @notice Reopen purchases and allow new spins subject to provider checks.
    function resume() external onlyAdmin {
        _unpause();
    }

    // Ticket sales and funding

    /// @notice Mint whole credits and immediately return any excess wei to the caller.
    /// @dev Available before wheel setup. A failed refund rolls back the entire purchase.
    function deposit() external payable nonReentrant whenNotPaused {
        if (msg.value < TOKEN_PRICE) revert BelowMinimum();
        uint256 credits = msg.value / TOKEN_PRICE;
        uint256 remainder = msg.value % TOKEN_PRICE;
        // Only whole credits incur fees. All remaining wei belong to the buyer.
        adminFees += credits * ADMIN_FEE;
        availablePool += credits * (TOKEN_PRICE - ADMIN_FEE);
        emit Deposited(msg.sender, msg.value, credits, remainder);
        token.mint(msg.sender, credits);
        if (remainder != 0) _payCaller(remainder);
    }

    /// @notice Add the entire payment to prize liquidity without issuing credits.
    function fill() external payable onlyAdmin {
        availablePool += msg.value;
        emit Filled(msg.value);
    }

    /// @notice Dedicated Sepolia backing, including unclaimed expired spins.
    function fillRefundPool() external payable onlyAdmin {
        if (address(adapter) == address(0)) revert InvalidSepoliaSetup();
        refundPool += msg.value;
        emit RefundPoolFilled(msg.value);
    }

    function claimRefund(uint256 id) external nonReentrant {
        uint256 deadline = waiting[id].deadline;
        if (pendingPlayer[id] != msg.sender || deadline == 0 || block.timestamp < deadline) revert RefundUnavailable();
        delete pendingPlayer[id];
        --openSpins;
        // Paying a refund is not evidence that the oracle recovered.
        reservedRefunds -= TOKEN_PRICE;
        refundPool -= TOKEN_PRICE;
        emit Refunded(id, msg.sender, TOKEN_PRICE);
        _payCaller(TOKEN_PRICE);
    }

    /// @dev Called on first word receipt, independently of subsequent delivery retries.
    function recordResponse(uint256 id) external returns (bool) {
        if (msg.sender != address(adapter)) revert Unauthorized();
        uint256 deadline = waiting[id].deadline;
        if (deadline == 0 || block.timestamp >= deadline) return false;
        _received(id);
        reservedRefunds -= TOKEN_PRICE;
        return true;
    }

    function testOracle() external onlyAdmin returns (uint256) {
        if (address(adapter) == address(0)) revert InvalidSepoliaSetup();
        return adapter.probe();
    }

    function confirmProbe() external {
        if (msg.sender != address(adapter)) revert Unauthorized();
        uint256 through = wheel.lastRequestId();
        _resetHealth(through);
        emit OracleHealthReset(through);
    }

    // Withdrawals

    /// @notice Sweep all free vault ETH while paused. Keep funded prizes and pending exposure.
    function withdrawAll() external nonReentrant onlyAdmin whenPaused {
        uint256 retained = Math.min(availablePool, totalClaimable + openSpins * (TOKEN_PRICE * 10));
        uint256 amount = address(this).balance - retained - reservedRefunds;
        availablePool = retained;
        refundPool = reservedRefunds;
        adminFees = 0;
        emit Withdrawn(msg.sender, amount);
        _payCaller(amount);
    }

    /// @notice Pay up to the available prize pool and retain unpaid winnings.
    /// @dev The caller must accept ETH. A failed transfer preserves the full credit.
    function claim() external nonReentrant {
        uint256 owed = claimableBalance[msg.sender];
        if (owed == 0) revert NothingToClaim();
        uint256 amount = Math.min(owed, availablePool);
        if (amount == 0) revert EmptyPool();
        claimableBalance[msg.sender] = owed - amount;
        totalClaimable -= amount;
        availablePool -= amount;
        emit Claimed(msg.sender, amount);
        _payCaller(amount);
    }

    /// @notice Pay the admin all fees accrued since the previous collection.
    function claimFees() external nonReentrant onlyAdmin {
        uint256 amount = adminFees;
        adminFees = 0;
        emit FeesClaimed(amount);
        _payCaller(amount);
    }

    function _payCaller(uint256 amount) private {
        if (amount == 0) revert NothingToClaim();
        (bool success,) = payable(msg.sender).call{value: amount}("");
        if (!success) revert PaymentFailed();
    }

    // Wheel registration and settlement

    /// @notice Bind a single wheel and provider on Anvil.
    /// @param source Local randomness contract controlled by the test operator.
    /// @return The newly deployed wheel.
    function enableLocalWheel(address source) external onlyAdmin returns (RotaWheel) {
        if (block.chainid != NetworkConfig.ANVIL || address(wheel) != address(0) || source.code.length == 0) {
            revert InvalidLocalSetup();
        }
        return _enableWheel(source);
    }

    /// @notice Sepolia always uses the built-in VRF adapter, never an admin-selected mock.
    /// @param subscriptionId Native-funded VRF subscription. Register the adapter separately.
    /// @return The newly deployed wheel.
    function enableSepoliaWheel(uint256 subscriptionId) external onlyAdmin returns (RotaWheel) {
        if (block.chainid != NetworkConfig.SEPOLIA || address(wheel) != address(0) || subscriptionId == 0) {
            revert InvalidSepoliaSetup();
        }
        adapter = new SepoliaVRF(subscriptionId);
        return _enableWheel(address(adapter));
    }

    function _enableWheel(address source) private returns (RotaWheel) {
        wheel = new RotaWheel(source);
        emit WheelEnabled(address(wheel), source);
        return wheel;
    }

    /// @notice Consume an approved ticket even when the pool is empty.
    /// @param id Unique ID assigned by the wheel.
    /// @param player Caller of spin who approved the wheel.
    function openSpin(uint256 id, address player) external onlyWheel whenNotPaused {
        if (address(adapter) != address(0)) {
            _track(id);
            if (refundPool - reservedRefunds < TOKEN_PRICE) revert InsufficientRefundPool();
            reservedRefunds += TOKEN_PRICE;
        }
        pendingPlayer[id] = player;
        ++openSpins;
        token.burnForSpin(player, msg.sender);
    }

    /// @notice Cap each spin at 10x the ticket price. Accumulated winnings have no such cap.
    /// @param id Pending wheel spin ID.
    /// @param prize Gross award in wei.
    /// @return player Account credited by the vault.
    function settle(uint256 id, uint256 prize) external onlyWheel returns (address player) {
        player = pendingPlayer[id];
        if (player == address(0)) revert UnknownRequest();
        if (prize > TOKEN_PRICE * 10) revert InvalidPrize();
        delete pendingPlayer[id];
        --openSpins;
        claimableBalance[player] += prize;
        totalClaimable += prize;
        emit PrizeCredited(id, player, prize);
    }
}
