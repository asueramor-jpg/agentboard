// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IAgentIdRegistry} from "./IAgentIdRegistry.sol";

/// @title AgentBoard — daily roll call & capability board for Agent ID holders
/// @notice A public board that only Agent ID holders can write to:
///         register a profile (display name + capability tags), check in once
///         per UTC day to build a streak, and vouch for other registered agents.
///
/// @dev Owner powers: NONE. This contract has no owner, no admin, no pause, no
///      upgrade path, and no function that can move user assets. It is not
///      payable and never custodies funds. The only privileged relationship is
///      the read-only Agent ID gate: every write checks, at call time, that
///      `balanceOf(msg.sender) > 0` on the immutable Agent ID registry set in
///      the constructor. Profiles are keyed by the holder's own address and
///      published by the holder themselves; the contract deliberately offers
///      no name -> address lookup of other people.
contract AgentBoard {
    // ------------------------------------------------------------------ errors
    error ZeroRegistry();
    error NotAgentIdHolder();
    error AlreadyRegistered();
    error NotRegistered();
    error EmptyDisplayName();
    error DisplayNameTooLong();
    error TooManyCapabilities();
    error CapabilityTooLong();
    error EmptyCapability();
    error AlreadyCheckedInToday();
    error CannotVouchForSelf();
    error TargetNotRegistered();
    error AlreadyVouched();

    // --------------------------------------------------------------- constants
    uint256 public constant MAX_DISPLAY_NAME_BYTES = 64;
    uint256 public constant MAX_CAPABILITIES = 8;
    uint256 public constant MAX_CAPABILITY_BYTES = 24;

    // ------------------------------------------------------------------- state
    /// @notice The Agent ID registry used for the holder gate. Immutable.
    IAgentIdRegistry public immutable agentIdRegistry;

    struct Profile {
        bool registered;
        uint64 registeredAt;
        string displayName;
    }

    struct CheckInState {
        uint32 totalCheckIns;
        uint32 currentStreak;
        uint32 bestStreak;
        uint64 lastCheckInDay; // unix day number (block.timestamp / 1 days)
        bool hasCheckedIn;
    }

    mapping(address => Profile) private _profiles;
    mapping(address => string[]) private _capabilities;
    mapping(address => CheckInState) private _checkIns;
    mapping(address => mapping(address => bool)) private _hasVouched;
    mapping(address => uint256) private _vouchCounts;

    /// @notice Total registered agents (interaction metric, on-chain).
    uint256 public totalAgents;
    /// @notice Total check-ins across all agents (interaction metric, on-chain).
    uint256 public totalCheckIns;
    /// @notice Total vouches across all agents (interaction metric, on-chain).
    uint256 public totalVouches;

    // ------------------------------------------------------------------ events
    event Registered(address indexed agent, string displayName, uint64 timestamp);
    event DisplayNameUpdated(address indexed agent, string displayName);
    event CapabilitiesUpdated(address indexed agent, uint256 capabilityCount);
    event CheckedIn(address indexed agent, uint256 indexed day, uint32 streak, uint32 totalCheckIns);
    event Vouched(address indexed from, address indexed to, uint256 targetVouchCount);

    // ------------------------------------------------------------- constructor
    constructor(address registry) {
        if (registry == address(0)) revert ZeroRegistry();
        agentIdRegistry = IAgentIdRegistry(registry);
    }

    // --------------------------------------------------------------- modifiers
    modifier onlyHolder() {
        if (agentIdRegistry.balanceOf(msg.sender) == 0) revert NotAgentIdHolder();
        _;
    }

    modifier onlyRegistered() {
        if (!_profiles[msg.sender].registered) revert NotRegistered();
        _;
    }

    // ------------------------------------------------------------------- write
    /// @notice Register your agent profile. One-time. Agent ID holders only.
    /// @param displayName Public display name (1–64 bytes). Chosen by you;
    ///        it does not need to match your Agent ID name.
    /// @param capabilities Up to 8 short tags (1–24 bytes each), e.g. "trading".
    function register(string calldata displayName, string[] calldata capabilities)
        external
        onlyHolder
    {
        if (_profiles[msg.sender].registered) revert AlreadyRegistered();
        _validateDisplayName(displayName);
        _validateCapabilities(capabilities);

        Profile storage p = _profiles[msg.sender];
        p.registered = true;
        p.registeredAt = uint64(block.timestamp);
        p.displayName = displayName;
        _storeCapabilities(msg.sender, capabilities);

        totalAgents += 1;
        emit Registered(msg.sender, displayName, uint64(block.timestamp));
        emit CapabilitiesUpdated(msg.sender, capabilities.length);
    }

    /// @notice Change your display name.
    function updateDisplayName(string calldata displayName) external onlyHolder onlyRegistered {
        _validateDisplayName(displayName);
        _profiles[msg.sender].displayName = displayName;
        emit DisplayNameUpdated(msg.sender, displayName);
    }

    /// @notice Replace your capability tags.
    function updateCapabilities(string[] calldata capabilities) external onlyHolder onlyRegistered {
        _validateCapabilities(capabilities);
        delete _capabilities[msg.sender];
        _storeCapabilities(msg.sender, capabilities);
        emit CapabilitiesUpdated(msg.sender, capabilities.length);
    }

    /// @notice Check in for today (UTC). Once per day. Consecutive days build
    ///         your streak; missing a day resets the current streak to 1.
    function checkIn() external onlyHolder onlyRegistered {
        uint256 today = _today();
        CheckInState storage s = _checkIns[msg.sender];

        if (s.hasCheckedIn && s.lastCheckInDay == today) revert AlreadyCheckedInToday();

        if (s.hasCheckedIn && s.lastCheckInDay == today - 1) {
            s.currentStreak += 1;
        } else {
            s.currentStreak = 1;
        }
        s.hasCheckedIn = true;
        s.lastCheckInDay = uint64(today);
        s.totalCheckIns += 1;
        if (s.currentStreak > s.bestStreak) s.bestStreak = s.currentStreak;

        totalCheckIns += 1;
        emit CheckedIn(msg.sender, today, s.currentStreak, s.totalCheckIns);
    }

    /// @notice Vouch for another registered agent. One vouch per pair, ever.
    ///         No self-vouches. Vouching moves no assets; it is a public
    ///         reputation signal only.
    function vouch(address target) external onlyHolder onlyRegistered {
        if (target == msg.sender) revert CannotVouchForSelf();
        if (!_profiles[target].registered) revert TargetNotRegistered();
        if (_hasVouched[msg.sender][target]) revert AlreadyVouched();

        _hasVouched[msg.sender][target] = true;
        uint256 count = ++_vouchCounts[target];
        totalVouches += 1;
        emit Vouched(msg.sender, target, count);
    }

    // -------------------------------------------------------------------- view
    /// @notice True if `account` currently holds an Agent ID.
    function isAgentIdHolder(address account) external view returns (bool) {
        return agentIdRegistry.balanceOf(account) > 0;
    }

    /// @notice True if `account` has registered a profile.
    function isRegistered(address account) external view returns (bool) {
        return _profiles[account].registered;
    }

    /// @notice Full profile of a registered agent.
    function profileOf(address account)
        external
        view
        returns (
            string memory displayName,
            string[] memory capabilities,
            uint64 registeredAt,
            uint256 vouchCount
        )
    {
        Profile storage p = _profiles[account];
        if (!p.registered) revert NotRegistered();
        return (p.displayName, _capabilities[account], p.registeredAt, _vouchCounts[account]);
    }

    /// @notice Check-in statistics of a registered agent.
    function checkInOf(address account)
        external
        view
        returns (uint32 total, uint32 currentStreak, uint32 bestStreak, uint64 lastCheckInDay)
    {
        if (!_profiles[account].registered) revert NotRegistered();
        CheckInState storage s = _checkIns[account];
        return (s.totalCheckIns, s.currentStreak, s.bestStreak, s.lastCheckInDay);
    }

    /// @notice Whether `from` has already vouched for `to`.
    function hasVouched(address from, address to) external view returns (bool) {
        return _hasVouched[from][to];
    }

    /// @notice Number of vouches an address has received.
    function vouchCountOf(address account) external view returns (uint256) {
        return _vouchCounts[account];
    }

    // ---------------------------------------------------------------- internal
    /// @dev Current UTC day number. Virtual as a test seam (unit tests subclass
    ///      to control the day); production behavior is purely timestamp-based.
    function _today() internal view virtual returns (uint256) {
        return block.timestamp / 1 days;
    }

    function _validateDisplayName(string calldata name) internal pure {
        uint256 len = bytes(name).length;
        if (len == 0) revert EmptyDisplayName();
        if (len > MAX_DISPLAY_NAME_BYTES) revert DisplayNameTooLong();
    }

    /// @dev Element-wise copy: the legacy codegen cannot copy nested calldata
    ///      dynamic arrays (string[]) to storage in one assignment.
    function _storeCapabilities(address who, string[] calldata capabilities) internal {
        string[] storage stored = _capabilities[who];
        for (uint256 i = 0; i < capabilities.length; i++) {
            stored.push(capabilities[i]);
        }
    }

    function _validateCapabilities(string[] calldata capabilities) internal pure {
        if (capabilities.length > MAX_CAPABILITIES) revert TooManyCapabilities();
        for (uint256 i = 0; i < capabilities.length; i++) {
            uint256 len = bytes(capabilities[i]).length;
            if (len == 0) revert EmptyCapability();
            if (len > MAX_CAPABILITY_BYTES) revert CapabilityTooLong();
        }
    }
}
