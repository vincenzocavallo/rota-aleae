// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @dev Ordered list of unanswered spins. Delivery order is arbitrary. All updates are constant time.
abstract contract OracleGuard {
    uint256 public constant SPIN_TIMEOUT = 24 hours;
    uint256 public constant ORACLE_DELAY = 10 minutes;

    struct Waiting {
        uint256 deadline;
        uint256 previous;
        uint256 next;
    }

    // After a refund the deadline remains as outage history. Check pendingPlayer for an open liability.
    mapping(uint256 => Waiting) internal waiting;
    uint256 private first;
    uint256 private last;
    uint256 private resetThrough;

    error OracleDelayed();

    function refundDeadline(uint256 id) external view returns (uint256) {
        return waiting[id].deadline;
    }

    /// @notice Three unanswered spins aged at least ten minutes block new requests.
    function isOracleHealthy() public view returns (bool) {
        uint256 third = waiting[waiting[first].next].next;
        return third == 0 || block.timestamp < waiting[third].deadline - SPIN_TIMEOUT + ORACLE_DELAY;
    }

    function _track(uint256 id) internal {
        if (!isOracleHealthy()) revert OracleDelayed();
        waiting[id] = Waiting(block.timestamp + SPIN_TIMEOUT, last, 0);
        if (last == 0) first = id;
        else waiting[last].next = id;
        last = id;
    }

    function _received(uint256 id) internal {
        Waiting memory entry = waiting[id];
        delete waiting[id];
        if (id <= resetThrough) return;
        if (entry.previous == 0) first = entry.next;
        else waiting[entry.previous].next = entry.next;
        if (entry.next == 0) last = entry.previous;
        else waiting[entry.next].previous = entry.previous;
    }

    /// @dev Reset the delay signal only. Outstanding spins retain their deadlines and backing.
    function _resetHealth(uint256 through) internal {
        resetThrough = through;
        first = 0;
        last = 0;
    }
}
